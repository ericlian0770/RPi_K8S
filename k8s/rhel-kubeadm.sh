#!/usr/bin/env bash
# Rocky Linux / AlmaLinux / RHEL / CentOS Stream (9 & 10) Kubernetes (kubeadm) installer.
# Modern replacement for legacy EOL fastserver_k8s_Server_CentOS.sh.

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
SKIP_FIREWALL="false"
JOIN_CMD=""

usage() {
    cat <<EOF
Usage: sudo $0 [OPTIONS]

Prepare or initialize a RHEL-family server (Rocky / AlmaLinux / CentOS Stream 9+) for Kubernetes.

Options:
  --role <prep|control-plane|worker>   Node action (default: prep)
  --k8s-version <v1.XX>                Kubernetes minor branch on pkgs.k8s.io (default: ${DEFAULT_K8S_VERSION})
  --pod-cidr <CIDR>                    Pod network CIDR for control-plane init (default: ${DEFAULT_POD_CIDR})
  --cni <flannel|none>                 CNI plugin to apply on control-plane (default: flannel)
  --apiserver-advertise-address <IP>   Optional API server bind IP for kubeadm init
  --hostname <name>                    Optional hostname to assign before setup
  --allow-scheduling                   Allow workloads on control-plane node
  --skip-firewall                      Do not modify firewalld rules
  --join "<kubeadm join ...>"          Run kubeadm join automatically when --role worker
  -h, --help                           Show this help message

Examples:
  sudo $0 --role control-plane --allow-scheduling
  sudo $0 --role worker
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
            --skip-firewall) SKIP_FIREWALL="true"; shift ;;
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

configure_selinux() {
    if command -v getenforce >/dev/null 2>&1; then
        log_info "Setting SELinux to permissive mode..."
        setenforce 0 || true
    fi
    if [[ -f /etc/selinux/config ]]; then
        sed -i 's/^SELINUX=enforcing$/SELINUX=permissive/' /etc/selinux/config
    fi
}

configure_firewalld() {
    if [[ "${SKIP_FIREWALL}" == "true" ]]; then
        return 0
    fi
    if ! systemctl is-active --quiet firewalld 2>/dev/null; then
        log_info "firewalld is not active; skipping firewall rules."
        return 0
    fi

    log_info "Opening Kubernetes ports in firewalld for role '${ROLE}'..."
    if [[ "${ROLE}" == "control-plane" ]]; then
        firewall-cmd --permanent --add-port=6443/tcp
        firewall-cmd --permanent --add-port=2379-2380/tcp
        firewall-cmd --permanent --add-port=10250/tcp
        firewall-cmd --permanent --add-port=10257/tcp
        firewall-cmd --permanent --add-port=10259/tcp
    else
        firewall-cmd --permanent --add-port=10250/tcp
        firewall-cmd --permanent --add-port=10256/tcp
        firewall-cmd --permanent --add-port=30000-32767/tcp
    fi

    # Flannel VXLAN UDP port
    firewall-cmd --permanent --add-port=8472/udp
    firewall-cmd --reload
    log_success "firewalld rules applied."
}

install_base_packages() {
    log_info "Installing prerequisites via dnf..."
    dnf install -y \
        ca-certificates \
        curl \
        conntrack-tools \
        socat \
        iproute-tc \
        dnf-plugins-core
}

install_containerd_rpm() {
    log_info "Installing containerd.io from Docker RPM repository..."
    dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
    dnf install -y containerd.io
    configure_containerd_systemd_cgroup
}

install_kubernetes_rpm() {
    log_info "Configuring pkgs.k8s.io RPM repository for Kubernetes ${K8S_VERSION}..."
    cat <<EOF > /etc/yum.repos.d/kubernetes.repo
[kubernetes]
name=Kubernetes
baseurl=https://pkgs.k8s.io/core:/stable:/${K8S_VERSION}/rpm/
enabled=1
gpgcheck=1
gpgkey=https://pkgs.k8s.io/core:/stable:/${K8S_VERSION}/rpm/repodata/repomd.xml.key
exclude=kubelet kubeadm kubectl cri-tools kubernetes-cni
EOF

    dnf install -y kubelet kubeadm kubectl --disableexcludes=kubernetes
    systemctl enable --now kubelet
    log_success "Installed kubelet, kubeadm, and kubectl (${K8S_VERSION})."
}

main() {
    parse_args "$@"
    require_root

    set_node_hostname "${NODE_HOSTNAME}"
    disable_swap
    configure_selinux
    install_base_packages
    configure_kernel_for_k8s
    configure_firewalld
    install_containerd_rpm
    install_kubernetes_rpm

    case "${ROLE}" in
        control-plane)
            init_kubeadm_control_plane "${POD_CIDR}" "${CNI}" "${ADVERTISE_ADDR}" "${ALLOW_SCHEDULING}"
            ;;
        worker)
            join_kubeadm_worker "${JOIN_CMD}"
            ;;
        prep)
            log_success "RHEL-family node preparation complete! Re-run with --role control-plane or run 'kubeadm join'."
            ;;
    esac
}

main "$@"
