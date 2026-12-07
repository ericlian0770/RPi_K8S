#!/usr/bin/env bash
# Lightweight K3s installer for Raspberry Pi (4/5) and Linux servers.
# Supports single-node, multi-node (server + agent), and HA embedded-etcd setups.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=k8s/common.sh
source "${SCRIPT_DIR}/common.sh"

ROLE="server"
SERVER_URL=""
NODE_TOKEN=""
CLUSTER_INIT="false"
DISABLE_TRAEFIK="false"
K3S_VERSION=""
NODE_HOSTNAME=""
UNINSTALL="false"

usage() {
    cat <<EOF
Usage: sudo $0 [OPTIONS]

Install or uninstall K3s on Raspberry Pi OS, Ubuntu, Debian, or Rocky/AlmaLinux.

Options:
  --role <server|agent>        Install as control-plane server or worker agent (default: server)
  --server-url <URL>           Control-plane URL for agent nodes (e.g. https://192.168.1.10:6443)
  --token <TOKEN>              Cluster join token (from /var/lib/rancher/k3s/server/node-token)
  --cluster-init               Initialize embedded etcd for HA multi-server clusters
  --disable-traefik            Disable bundled Traefik ingress controller
  --k3s-version <VERSION>      Pin a specific K3s version (e.g. v1.35.3+k3s1)
  --hostname <name>            Optional hostname to set before install
  --uninstall                  Uninstall K3s server or agent on this host
  -h, --help                   Show this help message

Examples:
  # Install primary server on Raspberry Pi
  sudo $0 --role server --hostname rpi-k3s-1

  # Join a Raspberry Pi worker node
  sudo $0 --role agent --hostname rpi-k3s-2 --server-url https://192.168.1.10:6443 --token <TOKEN>
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --role) ROLE="$2"; shift 2 ;;
            --server-url) SERVER_URL="$2"; shift 2 ;;
            --token) NODE_TOKEN="$2"; shift 2 ;;
            --cluster-init) CLUSTER_INIT="true"; shift ;;
            --disable-traefik) DISABLE_TRAEFIK="true"; shift ;;
            --k3s-version) K3S_VERSION="$2"; shift 2 ;;
            --hostname) NODE_HOSTNAME="$2"; shift 2 ;;
            --uninstall) UNINSTALL="true"; shift ;;
            -h|--help) usage; exit 0 ;;
            *) log_error "Unknown option: $1"; usage; exit 1 ;;
        esac
    done

    case "${ROLE}" in
        server|agent) ;;
        *) log_error "Invalid --role '${ROLE}'. Use server or agent."; exit 1 ;;
    esac
}

uninstall_k3s() {
    if [[ -x /usr/local/bin/k3s-uninstall.sh ]]; then
        log_info "Running /usr/local/bin/k3s-uninstall.sh..."
        /usr/local/bin/k3s-uninstall.sh
        log_success "K3s server uninstalled."
    elif [[ -x /usr/local/bin/k3s-agent-uninstall.sh ]]; then
        log_info "Running /usr/local/bin/k3s-agent-uninstall.sh..."
        /usr/local/bin/k3s-agent-uninstall.sh
        log_success "K3s agent uninstalled."
    else
        log_warn "No K3s uninstall script found on this host."
    fi
}

main() {
    parse_args "$@"
    require_root

    if [[ "${UNINSTALL}" == "true" ]]; then
        uninstall_k3s
        exit 0
    fi

    if ! command -v curl >/dev/null 2>&1; then
        log_error "'curl' is required to install K3s. Install curl and re-run."
        exit 1
    fi

    set_node_hostname "${NODE_HOSTNAME}"
    configure_rpi_cgroups

    if [[ "${RPI_REBOOT_REQUIRED}" == "true" ]]; then
        log_warn "Raspberry Pi memory cgroups were enabled or are not yet active."
        log_warn "Please REBOOT now ('sudo reboot') and re-run this script."
        exit 0
    fi

    if [[ -n "${K3S_VERSION}" ]]; then
        export INSTALL_K3S_VERSION="${K3S_VERSION}"
    fi

    if [[ "${ROLE}" == "server" ]]; then
        local exec_args=("server" "--write-kubeconfig-mode" "644")
        if [[ "${CLUSTER_INIT}" == "true" ]]; then
            exec_args+=("--cluster-init")
        fi
        if [[ "${DISABLE_TRAEFIK}" == "true" ]]; then
            exec_args+=("--disable" "traefik")
        fi

        log_info "Installing K3s server..."
        curl -sfL https://get.k3s.io | sh -s - "${exec_args[@]}"

        setup_kubeconfig_for_user /etc/rancher/k3s/k3s.yaml

        log_success "K3s server installed!"
        if [[ -r /var/lib/rancher/k3s/server/node-token ]]; then
            printf '\nNode join token (/var/lib/rancher/k3s/server/node-token):\n  %s\n\n' \
                "$(cat /var/lib/rancher/k3s/server/node-token)"
        fi
    else
        if [[ -z "${SERVER_URL}" || -z "${NODE_TOKEN}" ]]; then
            log_error "Agent installation requires both --server-url and --token."
            exit 1
        fi

        log_info "Installing K3s agent and joining ${SERVER_URL}..."
        K3S_URL="${SERVER_URL}" K3S_TOKEN="${NODE_TOKEN}" \
            curl -sfL https://get.k3s.io | sh -s - agent

        log_success "K3s agent installed and joined!"
    fi
}

main "$@"
