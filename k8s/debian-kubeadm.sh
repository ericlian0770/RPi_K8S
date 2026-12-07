#!/usr/bin/env bash
# Ubuntu (22.04 / 24.04 / 26.04) & Debian (12 / 13) Server Kubernetes (kubeadm) installer.
# Replaces duplicated legacy fastserver_k8s_Server.sh and fastserver_k8s_Server2.sh.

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
WITH_OPS_TOOLS="false"
JOIN_CMD=""

usage() {
    cat <<EOF
Usage: sudo $0 [OPTIONS]

Prepare or initialize an Ubuntu/Debian server for Kubernetes using containerd + kubeadm.

Options:
  --role <prep|control-plane|worker>   Node action (default: prep)
  --k8s-version <v1.XX>                Kubernetes minor branch on pkgs.k8s.io (default: ${DEFAULT_K8S_VERSION})
  --pod-cidr <CIDR>                    Pod network CIDR for control-plane init (default: ${DEFAULT_POD_CIDR})
  --cni <flannel|none>                 CNI plugin to apply on control-plane (default: flannel)
  --apiserver-advertise-address <IP>   Optional API server bind IP for kubeadm init
  --hostname <name>                    Optional hostname to assign before setup
  --allow-scheduling                   Allow workloads on control-plane node
  --with-ops-tools                     Install optional admin utilities (jq, ipvsadm, net-tools, ipmitool)
  --join "<kubeadm join ...>"          Run kubeadm join automatically when --role worker
  -h, --help                           Show this help message

Examples:
  sudo $0 --role control-plane --pod-cidr 10.244.0.0/16 --cni flannel
  sudo $0 --role worker --join "kubeadm join 192.168.1.10:6443 --token ... --discovery-token-ca-cert-hash sha256:..."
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
            --with-ops-tools) WITH_OPS_TOOLS="true"; shift ;;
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
        conntrack \
        socat

    if [[ "${WITH_OPS_TOOLS}" == "true" ]]; then
        log_info "Installing optional ops utilities..."
        apt-get install -y jq ipvsadm net-tools ipmitool
    fi
}

install_containerd_apt() {
    log_info "Installing containerd.io from Docker APT repository..."
    local os_id codename arch docker_distro
    # shellcheck source=/dev/null
    source /etc/os-release
    os_id="${ID}"
    codename="${VERSION_CODENAME}"
    arch="$(dpkg --print-architecture)"

    case "${os_id}" in
        ubuntu) docker_distro="ubuntu" ;;
        *)      docker_distro="debian" ;;
    esac

    mkdir -p -m 755 /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/${docker_distro}/gpg" \
        | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg

    echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${docker_distro} ${codename} stable" \
        > /etc/apt/sources.list.d/docker.list

    apt-get update
    apt-get install -y containerd.io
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
    disable_swap
    install_base_packages
    configure_kernel_for_k8s
    install_containerd_apt
    install_kubernetes_apt

    case "${ROLE}" in
        control-plane)
            init_kubeadm_control_plane "${POD_CIDR}" "${CNI}" "${ADVERTISE_ADDR}" "${ALLOW_SCHEDULING}"
            ;;
        worker)
            join_kubeadm_worker "${JOIN_CMD}"
            ;;
        prep)
            log_success "Ubuntu/Debian node preparation complete! Re-run with --role control-plane or run 'kubeadm join'."
            ;;
    esac
}

main "$@"
