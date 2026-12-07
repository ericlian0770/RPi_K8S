#!/usr/bin/env bash
# LTFS build dependencies and SCSI / LTO tape drive management toolkit installer
# for Debian / Ubuntu / Raspberry Pi OS (Bookworm & Trixie).

set -euo pipefail

BUILD_DEPS=(
    git
    build-essential
    automake
    autoconf
    libtool
    pkg-config
    libfuse-dev
    uuid-dev
    libxml2-dev
    libsnmp-dev
    libicu-dev
)

TAPE_TOOLS=(
    mt-st
    sg3-utils
    lsscsi
    fuse3
)

ACTION="install"
INSTALL_BUILD="true"
INSTALL_TAPE="true"
DRY_RUN="false"

log_info()    { printf '[INFO]  %s\n' "$*"; }
log_warn()    { printf '[WARN]  %s\n' "$*" >&2; }
log_error()   { printf '[ERROR] %s\n' "$*" >&2; }
log_success() { printf '[OK]    %s\n' "$*"; }

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Install LTFS compilation dependencies (including git for uthash submodules)
and Linux SCSI / tape drive management utilities (mt-st, sg3-utils, lsscsi, fuse3).

Options:
  --install           Install both build dependencies and tape tools (default)
  --deps-only         Install LTFS build dependencies only
  --tape-tools-only   Install SCSI / tape management utilities only
  --status            Inspect connected SCSI/tape devices (lsscsi -g, mt status)
  --dry-run           Print commands without modifying the system
  -h, --help          Show this help message

Examples:
  sudo $0 --install
  $0 --status
  $0 --install --dry-run
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --install)         ACTION="install"; INSTALL_BUILD="true"; INSTALL_TAPE="true"; shift ;;
            --deps-only)       ACTION="install"; INSTALL_BUILD="true"; INSTALL_TAPE="false"; shift ;;
            --tape-tools-only) ACTION="install"; INSTALL_BUILD="false"; INSTALL_TAPE="true"; shift ;;
            --status)          ACTION="status"; shift ;;
            --dry-run)         DRY_RUN="true"; shift ;;
            -h|--help)         usage; exit 0 ;;
            *)                 log_error "Unknown option: $1"; usage; exit 1 ;;
        esac
    done
}

run_cmd() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] %s\n' "$*"
        return 0
    fi
    "$@"
}

show_tape_status() {
    log_info "Checking connected SCSI and tape devices..."
    if command -v lsscsi >/dev/null 2>&1; then
        lsscsi -g || true
    else
        log_warn "'lsscsi' is not installed yet. Run 'sudo $0 --install' first."
    fi

    if [[ -e /dev/nst0 ]]; then
        if command -v mt >/dev/null 2>&1; then
            log_info "Querying /dev/nst0 status..."
            mt -f /dev/nst0 status || true
        else
            log_warn "'mt' (mt-st) is not installed yet."
        fi
    else
        log_info "No /dev/nst0 tape device currently detected."
    fi
}

install_packages() {
    local sudo_cmd=()
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        sudo_cmd=(sudo)
    fi

    local pkgs=()
    if [[ "${INSTALL_BUILD}" == "true" ]]; then
        pkgs+=("${BUILD_DEPS[@]}")
    fi
    if [[ "${INSTALL_TAPE}" == "true" ]]; then
        pkgs+=("${TAPE_TOOLS[@]}")
    fi

    log_info "Updating APT package index..."
    run_cmd "${sudo_cmd[@]}" apt-get update

    log_info "Installing ${#pkgs[@]} LTFS & tape packages..."
    run_cmd "${sudo_cmd[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}"

    log_success "LTFS build dependencies and SCSI/tape utilities installed."
    cat <<'EOF'

Useful tape drive commands:
  lsscsi -g                      # List SCSI devices and /dev/sgX nodes
  mt -f /dev/nst0 status         # Check tape drive status
  mt -f /dev/nst0 rewind         # Rewind tape
  mt -f /dev/nst0 offline        # Eject / unload tape
EOF
}

main() {
    parse_args "$@"
    case "${ACTION}" in
        install) install_packages ;;
        status)  show_tape_status ;;
    esac
}

main "$@"
