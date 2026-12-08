#!/usr/bin/env bash
# ==============================================================================
# Raspberry Pi AirPlay Receiver (UxPlay Screen Mirroring + Shairport-Sync Audio)
# Works natively via APT on Debian 12/13 (arm64 & armhf — no snap required!)
# and includes a --build-from-source fallback for older 32-bit armhf systems.
# ==============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
NC='\033[0m'

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    SUDO=(sudo)
else
    SUDO=()
fi

TARGET_USER="${SUDO_USER:-${USER:-$(id -un)}}"
TARGET_UID="$(id -u "${TARGET_USER}" 2>/dev/null || id -u)"
HOST_SHORT="$(hostname -s 2>/dev/null || hostname)"

ACTION="install-all"
AIRPLAY_NAME="${HOST_SHORT}"
UXPLAY_BASE_PORT="7100"
BUILD_SOURCE="false"
INSTALL_SERVICE="false"
DRY_RUN="false"

GST_PKGS=(
    avahi-daemon
    avahi-utils
    gstreamer1.0-plugins-base
    gstreamer1.0-plugins-good
    gstreamer1.0-plugins-bad
    gstreamer1.0-plugins-ugly
    gstreamer1.0-libav
    gstreamer1.0-alsa
    gstreamer1.0-gl
    gstreamer1.0-x
)

BUILD_DEPS=(
    git
    cmake
    build-essential
    pkg-config
    libplist-dev
    libssl-dev
    libavahi-compat-libdnssd-dev
    libgstreamer1.0-dev
    libgstreamer-plugins-base1.0-dev
)

log_info()    { printf '%b[INFO]%b  %s\n' "${CYAN}" "${NC}" "$*"; }
log_warn()    { printf '%b[WARN]%b  %s\n' "${YELLOW}" "${NC}" "$*" >&2; }
log_error()   { printf '%b[ERROR]%b %s\n' "${RED}" "${NC}" "$*" >&2; }
log_success() { printf '%b[OK]%b    %s\n' "${GREEN}" "${NC}" "$*"; }

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Install and configure AirPlay on Raspberry Pi (arm64 & armhf, no snap required):
  - UxPlay:         AirPlay Screen Mirroring + Audio (iPhone/iPad/Mac -> HDMI display)
  - Shairport-Sync: Dedicated AirPlay Audio receiver (Hi-Fi music streaming)

Actions:
  --install-all          Install UxPlay + Shairport-Sync + GStreamer + Avahi (default)
  --install-uxplay       Install UxPlay + GStreamer + Avahi only
  --install-shairport    Install Shairport-Sync + Avahi only
  --build-from-source    Compile latest FDH2/UxPlay from source (ideal for older armhf distros)
  --status               Check UxPlay, Shairport-Sync, Avahi & mDNS AirPlay status (no sudo)

Options:
  --name <NAME>          Base AirPlay receiver name (default: ${HOST_SHORT})
  --uxplay-port <PORT>   Base port for UxPlay (-p) to avoid Shairport-Sync collision (default: ${UXPLAY_BASE_PORT})
  --install-service      Install & enable systemd boot service for UxPlay + Shairport-Sync
  --dry-run              Print planned commands without modifying the system
  -h, --help             Show this help message

Examples:
  sudo $0 --install-all --install-service
  sudo $0 --install-uxplay --name "LivingRoom-RPi" --install-service
  sudo $0 --build-from-source                    # Compile UxPlay on 32-bit armhf without snap
  $0 --status
EOF
}

run_cmd() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] %s\n' "$*"
        return 0
    fi
    "$@"
}

cleanup_legacy_apt_repos() {
    if [[ -f /etc/apt/sources.list.d/kubernetes.list ]] && grep -q 'apt\.kubernetes\.io' /etc/apt/sources.list.d/kubernetes.list; then
        log_warn "Removing deprecated apt.kubernetes.io repo list before APT update..."
        run_cmd "${SUDO[@]}" rm -f /etc/apt/sources.list.d/kubernetes.list
    fi
    if [[ -f /etc/apt/sources.list.d/docker.list ]] && grep -q 'download\.docker\.com/linux/ubuntu' /etc/apt/sources.list.d/docker.list; then
        if grep -qi '^ID=debian' /etc/os-release 2>/dev/null; then
            log_warn "Removing mismatched Ubuntu docker.list on Debian before APT update..."
            run_cmd "${SUDO[@]}" rm -f /etc/apt/sources.list.d/docker.list
        fi
    fi
}

apt_update_once() {
    if [[ "${APT_UPDATED:-false}" == "false" ]]; then
        cleanup_legacy_apt_repos
        run_cmd "${SUDO[@]}" apt-get update
        APT_UPDATED="true"
    fi
}

install_gstreamer_and_avahi() {
    log_info "Installing Avahi mDNS & GStreamer codecs/sinks..."
    apt_update_once
    local pkgs=("${GST_PKGS[@]}")
    if apt-cache show gstreamer1.0-pipewire >/dev/null 2>&1; then
        pkgs+=(gstreamer1.0-pipewire)
    fi
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}"
    run_cmd "${SUDO[@]}" systemctl enable --now avahi-daemon
}

build_uxplay_from_source() {
    log_info "Building UxPlay from source (https://github.com/FDH2/UxPlay.git) for $(uname -m)..."
    install_gstreamer_and_avahi
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${BUILD_DEPS[@]}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] git clone https://github.com/FDH2/UxPlay.git && cmake -B build && cmake --build build -j && sudo cmake --install build\n'
        return 0
    fi

    local work_dir
    work_dir="$(mktemp -d)"
    trap 'rm -rf "${work_dir}"' RETURN

    git clone --depth 1 https://github.com/FDH2/UxPlay.git "${work_dir}/UxPlay"
    (
        cd "${work_dir}/UxPlay"
        cmake -B build -DCMAKE_BUILD_TYPE=Release
        cmake --build build -j"$(nproc)"
        "${SUDO[@]}" cmake --install build
    )
    log_success "UxPlay compiled and installed to $(command -v uxplay || echo /usr/local/bin/uxplay)."
}

install_uxplay() {
    if [[ "${BUILD_SOURCE}" == "true" ]]; then
        build_uxplay_from_source
        return 0
    fi

    install_gstreamer_and_avahi

    local cand
    cand="$(apt-cache policy uxplay 2>/dev/null | awk '/Candidate:/ {print $2}' || true)"
    if [[ -n "${cand}" && "${cand}" != "(none)" ]]; then
        log_info "Installing UxPlay (${cand}) from APT..."
        run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y uxplay
        log_success "UxPlay installed via APT (no snap required)."
    else
        log_warn "'uxplay' is not in this distro's APT repos; falling back to building from source..."
        build_uxplay_from_source
    fi
}

install_shairport() {
    log_info "Installing Shairport-Sync (AirPlay Audio Receiver)..."
    apt_update_once
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y avahi-daemon shairport-sync
    run_cmd "${SUDO[@]}" systemctl enable --now avahi-daemon

    local conf="/etc/shairport-sync.conf"
    if [[ -f "${conf}" ]]; then
        if [[ "${DRY_RUN}" == "true" ]]; then
            printf '[DRY-RUN] Set Shairport-Sync name = "%s-Audio" in %s and enable shairport-sync\n' "${AIRPLAY_NAME}" "${conf}"
        else
            if [[ ! -f "${conf}.bak" ]]; then
                "${SUDO[@]}" cp "${conf}" "${conf}.bak"
            fi
            # Set distinct AirPlay audio receiver name so it does not collide with UxPlay's mirroring name
            if grep -Eq '^[[:space:]]*//?[[:space:]]*name[[:space:]]*=' "${conf}"; then
                "${SUDO[@]}" sed -ri "0,/^[[:space:]]*\/\/?[[:space:]]*name[[:space:]]*=.*/s||    name = \"${AIRPLAY_NAME}-Audio\";|" "${conf}"
            fi
            "${SUDO[@]}" systemctl enable --now shairport-sync
            "${SUDO[@]}" systemctl restart shairport-sync || true
            log_success "Shairport-Sync enabled as '${AIRPLAY_NAME}-Audio'."
        fi
    else
        run_cmd "${SUDO[@]}" systemctl enable --now shairport-sync
    fi
}

install_uxplay_service() {
    local ux_bin
    ux_bin="$(command -v uxplay 2>/dev/null || echo /usr/bin/uxplay)"
    local svc_path="/etc/systemd/system/uxplay.service"

    log_info "Installing systemd boot service ${svc_path} (User=${TARGET_USER}, Name=${AIRPLAY_NAME}-UxPlay, Port=${UXPLAY_BASE_PORT})..."

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Write %s running: %s -n "%s-UxPlay" -nh -p %s\n' "${svc_path}" "${ux_bin}" "${AIRPLAY_NAME}" "${UXPLAY_BASE_PORT}"
        printf '[DRY-RUN] systemctl daemon-reload && systemctl enable --now uxplay.service\n'
        return 0
    fi

    cat <<EOF | "${SUDO[@]}" tee "${svc_path}" >/dev/null
[Unit]
Description=UxPlay AirPlay Mirroring Receiver (${AIRPLAY_NAME}-UxPlay)
After=network-online.target avahi-daemon.service sound.target
Wants=network-online.target avahi-daemon.service

[Service]
Type=simple
User=${TARGET_USER}
Environment=XDG_RUNTIME_DIR=/run/user/${TARGET_UID}
Environment=DISPLAY=:0
Environment=WAYLAND_DISPLAY=wayland-0
ExecStart=${ux_bin} -n "${AIRPLAY_NAME}-UxPlay" -nh -p ${UXPLAY_BASE_PORT} -vs autovideosink -as autoaudiosink
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

    "${SUDO[@]}" chmod 644 "${svc_path}"
    "${SUDO[@]}" systemctl daemon-reload
    "${SUDO[@]}" systemctl enable --now uxplay.service
    log_success "Enabled uxplay.service (AirPlay name: '${AIRPLAY_NAME}-UxPlay', base port: ${UXPLAY_BASE_PORT})."
}

show_status() {
    log_info "=== Raspberry Pi AirPlay / UxPlay Status ==="
    printf '  Host/Arch:      %s (%s)\n' "${HOST_SHORT}" "$(uname -m)"
    printf '  uxplay:         %s\n' "$(command -v uxplay 2>/dev/null || echo MISSING)"
    printf '  shairport-sync: %s\n' "$(command -v shairport-sync 2>/dev/null || echo MISSING)"

    for svc in avahi-daemon uxplay shairport-sync; do
        local en act
        en="$(systemctl is-enabled "${svc}" 2>/dev/null || echo not-installed)"
        act="$(systemctl is-active "${svc}" 2>/dev/null || echo inactive)"
        printf '  %-15s enabled=%s, active=%s\n' "${svc}:" "${en}" "${act}"
    done

    if command -v avahi-browse >/dev/null 2>&1; then
        log_info "Active local mDNS AirPlay services (2s scan):"
        avahi-browse -t -p _airplay._tcp _raop._tcp 2>/dev/null | head -n 10 | sed 's/^/  /' || true
    fi
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --install-all)       ACTION="install-all"; shift ;;
            --install-uxplay)    ACTION="install-uxplay"; shift ;;
            --install-shairport) ACTION="install-shairport"; shift ;;
            --build-from-source) ACTION="install-uxplay"; BUILD_SOURCE="true"; shift ;;
            --status)            ACTION="status"; shift ;;
            --name)              AIRPLAY_NAME="$2"; shift 2 ;;
            --uxplay-port)       UXPLAY_BASE_PORT="$2"; shift 2 ;;
            --install-service)   INSTALL_SERVICE="true"; shift ;;
            --dry-run)           DRY_RUN="true"; shift ;;
            -h|--help)           usage; exit 0 ;;
            *)                   log_error "Unknown option: $1"; usage; exit 1 ;;
        esac
    done
}

main() {
    parse_args "$@"
    case "${ACTION}" in
        status)
            show_status
            ;;
        install-all)
            install_uxplay
            install_shairport
            if [[ "${INSTALL_SERVICE}" == "true" ]]; then
                install_uxplay_service
            fi
            log_info "Tip: Run UxPlay interactively on desktop with: uxplay -n \"${AIRPLAY_NAME}-UxPlay\" -nh -p ${UXPLAY_BASE_PORT}"
            ;;
        install-uxplay)
            install_uxplay
            if [[ "${INSTALL_SERVICE}" == "true" ]]; then
                install_uxplay_service
            fi
            log_info "Tip: Run UxPlay interactively on desktop with: uxplay -n \"${AIRPLAY_NAME}-UxPlay\" -nh -p ${UXPLAY_BASE_PORT}"
            ;;
        install-shairport)
            install_shairport
            ;;
    esac
}

main "$@"
