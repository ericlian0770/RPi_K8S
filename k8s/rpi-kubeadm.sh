#!/usr/bin/env bash
# Raspberry Pi OS (Debian 12 Bookworm / 13 Trixie) & Ubuntu on RPi Kubernetes (kubeadm) installer.
# Replaces legacy fastinstall_k8s_RPi.sh with containerd CRI, pkgs.k8s.io, and safe cgroup handling.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=k8s/common.sh
source "${SCRIPT_DIR}/common.sh"

ROLE="prep"
K8S_VERSION="${K8S_VERSION:-${DEFAULT_K8S_VERSION}}"
POD_CIDR="${DEFAULT_POD_CIDR}"
CNI="flannel"
ADVERTISE_ADDR=""
NODE_HOSTNAME=""
ALLOW_SCHEDULING="false"
WITH_HARDWARE_TOOLS="false"
JOIN_CMD=""

usage() {
    cat <<EOF
Usage: sudo $0 [OPTIONS]

Prepare or initialize a Raspberry Pi node for Kubernetes using containerd + kubeadm.

Options:
  --role <prep|control-plane|worker>   Node action (default: prep)
  --k8s-version <v1.XX>                Kubernetes minor branch on pkgs.k8s.io (default: ${DEFAULT_K8S_VERSION})
  --pod-cidr <CIDR>                    Pod network CIDR for control-plane init (default: ${DEFAULT_POD_CIDR})
  --cni <flannel|none>                 CNI plugin to apply on control-plane (default: flannel)
  --apiserver-advertise-address <IP>   Optional API server bind IP for kubeadm init
  --hostname <name>                    Optional hostname to assign before setup
  --allow-scheduling                   Allow workloads on control-plane node (single-node / homelab)
  --with-hardware-tools                Install optional RPi/hardware tools (i2c-tools, ipmitool, python3-venv)
  --join "<kubeadm join ...>"          Run kubeadm join automatically when --role worker
  -h, --help                           Show this help message

Examples:
  sudo $0 --hostname rpi-cp1 --role control-plane --allow-scheduling
  sudo $0 --hostname rpi-worker1 --role worker
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --role) ROLE="$2"; shift 2 ;;
            --k8s-version) K8S_VERSION="$2"; shift 2 ;;
            --pod-cidr) POD_CIDR="$2"; shift 2 ;;
            --cni) CNI="$2"; shift 2 ;;
            --apiserver-advertise-address) ADVERTISE_ADDR="$2"; shift 2 ;;
            --hostname) NODE_HOSTNAME="$2"; shift 2 ;;
            --allow-scheduling) ALLOW_SCHEDULING="true"; shift ;;
            --with-hardware-tools) WITH_HARDWARE_TOOLS="true"; shift ;;
            --join) JOIN_CMD="$2"; shift 2 ;;
            -h|--help) usage; exit 0 ;;
            *) log_error "Unknown option: $1"; usage; exit 1 ;;
        esac
    done

    case "${ROLE}" in
        prep|control-plane|worker) ;;
        *) log_error "Invalid --role '${ROLE}'. Use prep, control-plane, or worker."; exit 1 ;;
    esac
}

cleanup_legacy_apt_repos() {
    if [[ -f /etc/apt/sources.list.d/kubernetes.list ]] && grep -q 'apt\.kubernetes\.io' /etc/apt/sources.list.d/kubernetes.list; then
        log_warn "Removing deprecated apt.kubernetes.io entry before APT update..."
        rm -f /etc/apt/sources.list.d/kubernetes.list
    fi
    if [[ -f /etc/apt/sources.list.d/docker.list ]] && grep -q 'download\.docker\.com/linux/ubuntu' /etc/apt/sources.list.d/docker.list; then
        # Avoid broken Ubuntu Docker repo left over on Debian/Raspberry Pi OS
        # shellcheck source=/dev/null
        source /etc/os-release
        if [[ "${ID}" != "ubuntu" ]]; then
            log_warn "Removing mismatched Ubuntu docker.list on ${ID} before APT update..."
            rm -f /etc/apt/sources.list.d/docker.list
        fi
    fi
}

install_base_packages() {
    cleanup_legacy_apt_repos
    log_info "Updating APT cache and installing prerequisites..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y \
        apt-transport-https \
        ca-certificates \
        curl \
        gnupg \
        lsb-release \
        iptables \
        conntrack \
        socat

    if [[ "${WITH_HARDWARE_TOOLS}" == "true" ]]; then
        log_info "Installing optional Raspberry Pi / hardware utilities..."
        apt-get install -y i2c-tools ipmitool python3-pip python3-venv
    fi
}

install_containerd_debian() {
    log_info "Installing containerd..."
    # Prefer official Docker apt repo for up-to-date containerd.io; fall back to distro containerd if unavailable.
    local os_id codename arch
    # shellcheck source=/dev/null
    source /etc/os-release
    os_id="${ID}"
    codename="${VERSION_CODENAME}"
    arch="$(dpkg --print-architecture)"

    local docker_distro="debian"
    if [[ "${os_id}" == "ubuntu" ]]; then
        docker_distro="ubuntu"
    fi

    mkdir -p -m 755 /etc/apt/keyrings
    if curl -fsSL "https://download.docker.com/linux/${docker_distro}/gpg" \
        | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg; then
        chmod a+r /etc/apt/keyrings/docker.gpg
        echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${docker_distro} ${codename} stable" \
            > /etc/apt/sources.list.d/docker.list
        if apt-get update && apt-get install -y containerd.io; then
            configure_containerd_systemd_cgroup
            return 0
        fi
        log_warn "Docker repo containerd.io unavailable for ${docker_distro}/${codename}/${arch}; falling back to distro containerd."
        rm -f /etc/apt/sources.list.d/docker.list
        apt-get update
    fi

    apt-get install -y containerd
    configure_containerd_systemd_cgroup
}

install_kubernetes_apt() {
    log_info "Configuring pkgs.k8s.io repository for Kubernetes ${K8S_VERSION}..."
    mkdir -p -m 755 /etc/apt/keyrings
    curl -fsSL "https://pkgs.k8s.io/core:/stable:/${K8S_VERSION}/deb/Release.key" \
        | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
    chmod 644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg

    echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_VERSION}/deb/ /" \
        > /etc/apt/sources.list.d/kubernetes.list
    chmod 644 /etc/apt/sources.list.d/kubernetes.list

    apt-get update
    apt-get install -y kubelet kubeadm kubectl
    apt-mark hold kubelet kubeadm kubectl
    systemctl enable --now kubelet
    log_success "Installed kubelet, kubeadm, and kubectl (${K8S_VERSION})."
}

main() {
    parse_args "$@"
    require_root

    set_node_hostname "${NODE_HOSTNAME}"
    configure_rpi_cgroups
    disable_swap
    install_base_packages
    configure_kernel_for_k8s
    install_containerd_debian
    install_kubernetes_apt

    if [[ "${RPI_REBOOT_REQUIRED}" == "true" ]]; then
        log_warn "Memory cgroups were updated or are not yet active in the running kernel."
        log_warn "Please REBOOT now ('sudo reboot'), then re-run this script with:"
        if [[ "${ROLE}" == "control-plane" ]]; then
            log_warn "  sudo $0 --role control-plane --pod-cidr ${POD_CIDR} --cni ${CNI}"
        elif [[ "${ROLE}" == "worker" ]]; then
            log_warn "  sudo kubeadm join <control-plane-ip>:6443 --token <token> --discovery-token-ca-cert-hash <hash>"
        else
            log_warn "  sudo $0 --role control-plane   # or join as a worker"
        fi
        exit 0
    fi

    case "${ROLE}" in
        control-plane)
            init_kubeadm_control_plane "${POD_CIDR}" "${CNI}" "${ADVERTISE_ADDR}" "${ALLOW_SCHEDULING}"
            ;;
        worker)
            join_kubeadm_worker "${JOIN_CMD}"
            ;;
        prep)
            log_success "Raspberry Pi node preparation complete! Re-run with --role control-plane or run 'kubeadm join'."
            ;;
    esac
}

main "$@"
