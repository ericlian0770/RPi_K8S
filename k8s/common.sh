#!/usr/bin/env bash
# Shared helper functions for RPi_K8S Kubernetes setup scripts.
# Sourced by k8s/rpi-kubeadm.sh, k8s/debian-kubeadm.sh, k8s/rhel-kubeadm.sh, and k8s/install-k3s.sh.

set -euo pipefail

DEFAULT_K8S_VERSION="v1.37"
DEFAULT_POD_CIDR="10.244.0.0/16"
FLANNEL_MANIFEST_URL="https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml"

log_info() {
    printf '[INFO]  %s\n' "$*"
}

log_warn() {
    printf '[WARN]  %s\n' "$*" >&2
}

log_error() {
    printf '[ERROR] %s\n' "$*" >&2
}

log_success() {
    printf '[OK]    %s\n' "$*"
}

require_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        log_error "This script must be run as root (use sudo)."
        exit 1
    fi
}

get_target_user() {
    if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        printf '%s' "${SUDO_USER}"
    else
        printf '%s' "root"
    fi
}

get_user_home() {
    local user="$1"
    local home_dir
    home_dir="$(getent passwd "${user}" | cut -d: -f6 || true)"
    if [[ -z "${home_dir}" ]]; then
        home_dir="${HOME:-/root}"
    fi
    printf '%s' "${home_dir}"
}

set_node_hostname() {
    local new_hostname="$1"
    if [[ -z "${new_hostname}" ]]; then
        return 0
    fi
    log_info "Setting hostname to '${new_hostname}'..."
    hostnamectl set-hostname "${new_hostname}"
    if ! grep -Eq "^127\.0\.1\.1[[:space:]].*\b${new_hostname}\b" /etc/hosts; then
        printf '127.0.1.1 %s\n' "${new_hostname}" >> /etc/hosts
    fi
}

disable_swap() {
    log_info "Disabling swap..."
    swapoff -a || true

    if [[ -f /etc/fstab ]]; then
        if [[ ! -f /etc/fstab.k8s.bak ]]; then
            cp /etc/fstab /etc/fstab.k8s.bak
        fi
        sed -ri '/^[^#].*[[:space:]]swap[[:space:]]/s/^/# /' /etc/fstab
    fi

    # Raspberry Pi OS Trixie+ (rpi-swap / zram0)
    if [[ -f /etc/rpi/swap.conf || -d /etc/rpi/swap.conf.d ]]; then
        log_info "Disabling rpi-swap (zram/swapfile) via /etc/rpi/swap.conf.d/99-k8s-disable-swap.conf..."
        mkdir -p /etc/rpi/swap.conf.d
        cat <<'EOF' > /etc/rpi/swap.conf.d/99-k8s-disable-swap.conf
[Main]
Mechanism=none
EOF
    fi

    if systemctl is-active --quiet dev-zram0.swap 2>/dev/null; then
        systemctl stop dev-zram0.swap || true
    fi

    if systemctl list-unit-files 2>/dev/null | grep -q '^dphys-swapfile\.service'; then
        systemctl stop dphys-swapfile.service || true
        systemctl disable dphys-swapfile.service || true
    fi

    if systemctl list-unit-files 2>/dev/null | grep -q '^rpi-swap\.service'; then
        systemctl stop rpi-swap.service || true
        systemctl disable rpi-swap.service || true
    fi
}

configure_kernel_for_k8s() {
    log_info "Configuring kernel modules and sysctl parameters for Kubernetes..."
    cat <<'EOF' > /etc/modules-load.d/k8s.conf
overlay
br_netfilter
EOF

    modprobe overlay
    modprobe br_netfilter

    cat <<'EOF' > /etc/sysctl.d/k8s.conf
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF

    sysctl --system >/dev/null
    log_success "Kernel networking configured."
}

configure_containerd_systemd_cgroup() {
    log_info "Configuring containerd with SystemdCgroup = true and CNI bin_dir = /opt/cni/bin..."
    mkdir -p /etc/containerd /opt/cni/bin

    if [[ -f /etc/containerd/config.toml && ! -f /etc/containerd/config.toml.bak ]]; then
        cp /etc/containerd/config.toml /etc/containerd/config.toml.bak
    fi

    containerd config default > /etc/containerd/config.toml
    sed -i 's/SystemdCgroup = false/SystemdCgroup = true/g' /etc/containerd/config.toml
    # Debian's distro containerd defaults to /usr/lib/cni, whereas Flannel/kubernetes-cni install into /opt/cni/bin.
    sed -i 's|bin_dir = "/usr/lib/cni"|bin_dir = "/opt/cni/bin"|g' /etc/containerd/config.toml

    systemctl daemon-reload
    systemctl enable --now containerd
    systemctl restart containerd
    log_success "containerd is configured and running."
}

# Ensures Raspberry Pi boot cmdline enables memory cgroups.
# Sets RPI_REBOOT_REQUIRED=true if cgroups were modified or memory cgroup is not yet active.
configure_rpi_cgroups() {
    RPI_REBOOT_REQUIRED="false"
    local cmdline_file=""

    if [[ -f /boot/firmware/cmdline.txt ]]; then
        cmdline_file="/boot/firmware/cmdline.txt"
    elif [[ -f /boot/cmdline.txt ]]; then
        cmdline_file="/boot/cmdline.txt"
    else
        return 0
    fi

    local modified="false"
    if [[ ! -f "${cmdline_file}.k8s.bak" ]]; then
        cp "${cmdline_file}" "${cmdline_file}.k8s.bak"
    fi

    local current_cmdline
    current_cmdline="$(tr -d '\r\n' < "${cmdline_file}")"

    for param in cgroup_memory=1 cgroup_enable=memory; do
        if [[ " ${current_cmdline} " != *" ${param} "* ]]; then
            current_cmdline="${current_cmdline} ${param}"
            modified="true"
        fi
    done

    if [[ "${modified}" == "true" ]]; then
        printf '%s\n' "${current_cmdline}" > "${cmdline_file}"
        log_warn "Updated ${cmdline_file} with memory cgroup parameters."
        RPI_REBOOT_REQUIRED="true"
    else
        log_info "Raspberry Pi cgroup parameters already present in ${cmdline_file}."
    fi

    if [[ -r /proc/cgroups ]]; then
        if ! awk '$1 == "memory" && $4 == "1" { found=1 } END { exit !found }' /proc/cgroups; then
            RPI_REBOOT_REQUIRED="true"
        fi
    fi
}

setup_kubeconfig_for_user() {
    local source_conf="${1:-/etc/kubernetes/admin.conf}"
    if [[ ! -f "${source_conf}" ]]; then
        log_warn "Kubeconfig source '${source_conf}' not found; skipping kubeconfig copy."
        return 0
    fi

    local target_user target_home
    target_user="$(get_target_user)"
    target_home="$(get_user_home "${target_user}")"

    mkdir -p "${target_home}/.kube"
    cp "${source_conf}" "${target_home}/.kube/config"
    chown "$(id -u "${target_user}"):$(id -g "${target_user}")" "${target_home}/.kube/config"
    chmod 600 "${target_home}/.kube/config"
    log_success "Configured kubeconfig at ${target_home}/.kube/config for user '${target_user}'."

    if [[ "${target_user}" != "root" ]]; then
        mkdir -p /root/.kube
        cp "${source_conf}" /root/.kube/config
        chmod 600 /root/.kube/config
    fi
}

install_cni_plugin() {
    local cni="$1"
    case "${cni}" in
        flannel)
            log_info "Applying Flannel CNI manifest (${FLANNEL_MANIFEST_URL})..."
            KUBECONFIG=/etc/kubernetes/admin.conf kubectl apply -f "${FLANNEL_MANIFEST_URL}"
            log_success "Flannel CNI applied."
            ;;
        none)
            log_info "Skipping CNI installation (--cni none). Install your preferred CNI before scheduling workloads."
            ;;
        *)
            log_error "Unsupported CNI option: '${cni}'. Valid values: flannel, none."
            exit 1
            ;;
    esac
}

init_kubeadm_control_plane() {
    local pod_cidr="$1"
    local cni="$2"
    local advertise_addr="${3:-}"
    local allow_scheduling="${4:-false}"

    if [[ -f /etc/kubernetes/admin.conf ]]; then
        log_warn "/etc/kubernetes/admin.conf already exists; cluster appears to be initialized."
        log_warn "Run 'sudo kubeadm reset' first if you want to re-initialize from scratch."
        setup_kubeconfig_for_user /etc/kubernetes/admin.conf
        return 0
    fi

    local init_args=(--pod-network-cidr="${pod_cidr}")
    if [[ -n "${advertise_addr}" ]]; then
        init_args+=(--apiserver-advertise-address="${advertise_addr}")
    fi

    log_info "Initializing Kubernetes control plane with: kubeadm init ${init_args[*]}"
    kubeadm init "${init_args[@]}"

    setup_kubeconfig_for_user /etc/kubernetes/admin.conf
    install_cni_plugin "${cni}"

    if [[ "${allow_scheduling}" == "true" ]]; then
        log_info "Removing control-plane NoSchedule taint so pods can run on this node..."
        KUBECONFIG=/etc/kubernetes/admin.conf kubectl taint nodes --all node-role.kubernetes.io/control-plane- || true
    fi

    log_success "Control plane initialized!"
    printf '\nTo join worker nodes, run the following command on each worker:\n\n'
    kubeadm token create --print-join-command
    printf '\n'
}

join_kubeadm_worker() {
    local join_cmd="$1"
    if [[ -z "${join_cmd}" ]]; then
        log_info "Node is ready to join a cluster."
        log_info "Run the 'kubeadm join ...' command printed by your control-plane node."
        return 0
    fi

    if [[ "${join_cmd}" != kubeadm\ join* ]]; then
        log_error "--join value must start with 'kubeadm join'."
        exit 1
    fi

    log_info "Joining cluster as a worker node..."
    # shellcheck disable=SC2086
    ${join_cmd}
    log_success "Worker node joined the cluster."
}
