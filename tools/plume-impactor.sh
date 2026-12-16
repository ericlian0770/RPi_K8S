#!/usr/bin/env bash
# ==============================================================================
# PlumeImpactor (dev.khcrysalis.PlumeImpactor) Flatpak / Flathub Installer &
# Runner for Linux (Debian / Ubuntu / Fedora / Arch / openSUSE)
#
# Follows the official Flathub Linux setup guide:
#   https://flathub.org/en/setup
#   flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
#   flatpak install flathub dev.khcrysalis.PlumeImpactor
#   flatpak run dev.khcrysalis.PlumeImpactor
# ==============================================================================

set -euo pipefail

APP_ID="dev.khcrysalis.PlumeImpactor"
FLATHUB_REMOTE="flathub"
FLATHUB_REPO_URL="https://dl.flathub.org/repo/flathub.flatpakrepo"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
NC='\033[0m'

ACTION="status"
FLATPAK_SCOPE="system"
INSTALL_USBMUXD="true"
DRY_RUN="false"
RUN_ARGS=()

log_info()    { printf '%b[INFO]%b  %s\n' "${CYAN}" "${NC}" "$*"; }
log_warn()    { printf '%b[WARN]%b  %s\n' "${YELLOW}" "${NC}" "$*" >&2; }
log_error()   { printf '%b[ERROR]%b %s\n' "${RED}" "${NC}" "$*" >&2; }
log_success() { printf '%b[OK]%b    %s\n' "${GREEN}" "${NC}" "$*"; }

usage() {
    cat <<EOF
Usage: $0 [ACTION] [OPTIONS] [-- APP_ARGS...]

Install, update, inspect, or run PlumeImpactor (${APP_ID})
from Flathub on Linux (iOS app sideloading tool).

Actions:
  --status         Check Flatpak, Flathub remote, PlumeImpactor & usbmuxd status (default, no sudo)
  --install        Install Flatpak (and usbmuxd), add Flathub remote, and install ${APP_ID}
  --run            Launch ${APP_ID} via 'flatpak run' (pass extra args after '--')
  --update         Update ${APP_ID} from Flathub
  --uninstall      Uninstall ${APP_ID}
  -h, --help       Show this help message

Options:
  --user           Install/manage Flatpak remote and app in user scope instead of system-wide
  --skip-usbmuxd   Skip installing/enabling usbmuxd (iOS USB daemon) during --install
  --dry-run        Print commands without modifying the system

Examples:
  $0 --status
  sudo $0 --install
  $0 --install --user
  $0 --run
  $0 --install --dry-run
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --status)        ACTION="status"; shift ;;
            --install)       ACTION="install"; shift ;;
            --run)           ACTION="run"; shift ;;
            --update)        ACTION="update"; shift ;;
            --uninstall)     ACTION="uninstall"; shift ;;
            --user)          FLATPAK_SCOPE="user"; shift ;;
            --skip-usbmuxd)  INSTALL_USBMUXD="false"; shift ;;
            --dry-run)       DRY_RUN="true"; shift ;;
            -h|--help)       usage; exit 0 ;;
            --)              shift; RUN_ARGS+=("$@"); break ;;
            *)               log_error "Unknown option: $1"; usage; exit 1 ;;
        esac
    done
}

run_cmd() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '%b[DRY-RUN]%b %s\n' "${YELLOW}" "${NC}" "$*"
        return 0
    fi
    "$@"
}

require_root_for_pkg() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        return 0
    fi
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        log_error "Root privileges are required to install system packages or system-wide Flatpaks (re-run with sudo, or pass --user if flatpak is already installed)."
        exit 1
    fi
}

flatpak_scope_flag() {
    if [[ "${FLATPAK_SCOPE}" == "user" ]]; then
        printf '%s' "--user"
    else
        printf '%s' "--system"
    fi
}

install_host_packages() {
    local need_flatpak="false"
    local need_usbmuxd="false"

    if ! command -v flatpak >/dev/null 2>&1; then
        need_flatpak="true"
    fi
    if [[ "${INSTALL_USBMUXD}" == "true" ]] && ! command -v usbmuxd >/dev/null 2>&1; then
        need_usbmuxd="true"
    fi

    if [[ "${need_flatpak}" == "false" && "${need_usbmuxd}" == "false" ]]; then
        local deps_label="flatpak"
        if [[ "${INSTALL_USBMUXD}" == "true" ]]; then
            deps_label="flatpak, usbmuxd"
        fi
        log_success "Host dependencies (${deps_label}) are already installed."
        return 0
    fi

    require_root_for_pkg

    local pkgs=()
    [[ "${need_flatpak}" == "true" ]] && pkgs+=(flatpak)
    [[ "${need_usbmuxd}" == "true" ]] && pkgs+=(usbmuxd)

    log_info "Installing host packages: ${pkgs[*]}"
    if command -v apt-get >/dev/null 2>&1; then
        export DEBIAN_FRONTEND=noninteractive
        run_cmd apt-get update
        run_cmd apt-get -o DPkg::Lock::Timeout=120 install -y "${pkgs[@]}"
    elif command -v dnf >/dev/null 2>&1; then
        run_cmd dnf install -y "${pkgs[@]}"
    elif command -v pacman >/dev/null 2>&1; then
        run_cmd pacman -Sy --noconfirm --needed "${pkgs[@]}"
    elif command -v zypper >/dev/null 2>&1; then
        run_cmd zypper --non-interactive install "${pkgs[@]}"
    else
        log_error "Unsupported package manager. Install flatpak manually per https://flathub.org/en/setup and re-run."
        exit 1
    fi

    if [[ "${INSTALL_USBMUXD}" == "true" ]] && command -v systemctl >/dev/null 2>&1; then
        if systemctl list-unit-files usbmuxd.service >/dev/null 2>&1; then
            run_cmd systemctl enable --now usbmuxd.service || true
        fi
    fi
}

do_install() {
    install_host_packages

    if [[ "${FLATPAK_SCOPE}" == "system" ]]; then
        require_root_for_pkg
    fi

    local scope_flag
    scope_flag="$(flatpak_scope_flag)"

    log_info "Adding Flathub repository (${FLATPAK_SCOPE} scope)..."
    run_cmd flatpak remote-add "${scope_flag}" --if-not-exists "${FLATHUB_REMOTE}" "${FLATHUB_REPO_URL}"

    log_info "Installing ${APP_ID} from ${FLATHUB_REMOTE}..."
    run_cmd flatpak install "${scope_flag}" -y --noninteractive "${FLATHUB_REMOTE}" "${APP_ID}"

    log_success "${APP_ID} installed."
    log_info "Run with: flatpak run ${APP_ID}"
    log_info "Note: Log out/in or reboot if the desktop menu entry does not appear immediately."
}

do_run() {
    if ! command -v flatpak >/dev/null 2>&1; then
        log_error "flatpak is not installed. Run: sudo $0 --install"
        exit 1
    fi
    if [[ "${DRY_RUN}" == "true" ]]; then
        run_cmd flatpak run "${APP_ID}" "${RUN_ARGS[@]}"
        return 0
    fi
    if ! flatpak info "${APP_ID}" >/dev/null 2>&1; then
        log_error "${APP_ID} is not installed. Run: sudo $0 --install"
        exit 1
    fi
    exec flatpak run "${APP_ID}" "${RUN_ARGS[@]}"
}

do_update() {
    if ! command -v flatpak >/dev/null 2>&1; then
        log_error "flatpak is not installed."
        exit 1
    fi
    if [[ "${FLATPAK_SCOPE}" == "system" ]]; then
        require_root_for_pkg
    fi
    local scope_flag
    scope_flag="$(flatpak_scope_flag)"
    log_info "Updating ${APP_ID} (${FLATPAK_SCOPE} scope)..."
    run_cmd flatpak update "${scope_flag}" -y --noninteractive "${APP_ID}"
    log_success "Update complete."
}

do_uninstall() {
    if ! command -v flatpak >/dev/null 2>&1; then
        log_warn "flatpak is not installed; nothing to uninstall."
        return 0
    fi
    if [[ "${FLATPAK_SCOPE}" == "system" ]]; then
        require_root_for_pkg
    fi
    local scope_flag
    scope_flag="$(flatpak_scope_flag)"
    log_info "Uninstalling ${APP_ID} (${FLATPAK_SCOPE} scope)..."
    run_cmd flatpak uninstall "${scope_flag}" -y --noninteractive "${APP_ID}"
    log_success "${APP_ID} uninstalled."
}

show_status() {
    log_info "PlumeImpactor (${APP_ID}) status:"
    if command -v flatpak >/dev/null 2>&1; then
        log_success "flatpak: $(flatpak --version)"
        if flatpak remotes --columns=name,options 2>/dev/null | grep -q "^${FLATHUB_REMOTE}[[:space:]]"; then
            log_success "Flathub remote is configured:"
            flatpak remotes --columns=name,options 2>/dev/null | sed 's/^/        /'
        else
            log_warn "Flathub remote is NOT configured yet."
        fi
        if flatpak info "${APP_ID}" >/dev/null 2>&1; then
            local ver origin
            ver="$(flatpak info --show-version "${APP_ID}" 2>/dev/null || echo unknown)"
            origin="$(flatpak info --show-origin "${APP_ID}" 2>/dev/null || echo unknown)"
            log_success "${APP_ID} is installed (version: ${ver}, origin: ${origin})."
            log_info "Launch command: flatpak run ${APP_ID}"
        else
            log_warn "${APP_ID} is NOT installed. Run: sudo $0 --install"
        fi
    else
        log_warn "flatpak is NOT installed. Run: sudo $0 --install"
    fi

    if command -v usbmuxd >/dev/null 2>&1; then
        if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet usbmuxd.service 2>/dev/null; then
            log_success "usbmuxd: installed and active"
        else
            log_info "usbmuxd: installed (activates on-demand when an iOS device is connected)"
        fi
    else
        log_warn "usbmuxd is NOT installed (needed for iOS USB device detection)."
    fi

    if command -v lsusb >/dev/null 2>&1; then
        local apple_devs
        apple_devs="$(lsusb 2>/dev/null | grep -i '05ac:' || true)"
        if [[ -n "${apple_devs}" ]]; then
            log_success "Connected Apple USB device(s):"
            printf '%s\n' "${apple_devs}" | sed 's/^/        /'
        else
            log_info "No Apple USB devices (05ac:*) currently detected."
        fi
    fi
}

main() {
    parse_args "$@"
    case "${ACTION}" in
        status)    show_status ;;
        install)   do_install ;;
        run)       do_run ;;
        update)    do_update ;;
        uninstall) do_uninstall ;;
        *)         log_error "Invalid action: ${ACTION}"; exit 1 ;;
    esac
}

main "$@"
