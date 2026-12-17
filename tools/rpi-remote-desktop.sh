#!/usr/bin/env bash
# ==============================================================================
# Raspberry Pi / Debian / Ubuntu Remote Desktop (RDP + VNC) Manager
# Verified on: Raspberry Pi OS Debian 13 (Trixie, labwc Wayland + lightdm)
#
# Features:
#   - VNC (port 5900): Enables native wayvnc via raspi-config on Raspberry Pi OS
#     (or wayvnc/tigervnc service on Debian/Ubuntu)
#   - RDP (port 3389): Installs xrdp + xorgxrdp, adds xrdp to ssl-cert, clears
#     DRMDevice in /etc/X11/xrdp/xorg.conf to avoid black-screen DRM conflicts,
#     and creates a clean ~/.xsession unsetting DBUS_SESSION_BUS_ADDRESS and
#     XDG_RUNTIME_DIR so RDP coexists with an auto-logged-in Wayland desktop
#   - Firewall: Opens 3389/tcp and 5900/tcp automatically if UFW is active
# ==============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
NC='\033[0m'

ACTION="status"
TARGET_USER="${SUDO_USER:-$(id -un)}"
DESKTOP_CMD="auto"
DRY_RUN="false"

log_info()    { printf '%b[INFO]%b  %s\n' "${CYAN}" "${NC}" "$*"; }
log_warn()    { printf '%b[WARN]%b  %s\n' "${YELLOW}" "${NC}" "$*" >&2; }
log_error()   { printf '%b[ERROR]%b %s\n' "${RED}" "${NC}" "$*" >&2; }
log_success() { printf '%b[OK]%b    %s\n' "${GREEN}" "${NC}" "$*"; }

usage() {
    cat <<EOF
Usage: $0 [ACTION] [OPTIONS]

Enable, configure, disable, or inspect VNC (5900) and RDP (3389) remote desktop
access on Raspberry Pi OS (Bookworm/Trixie Wayland & X11) and Debian/Ubuntu.

Actions:
  --status                 Show active desktop session, VNC/RDP services, and listening ports (no sudo)
  --enable-all             Enable and configure BOTH VNC (5900) and RDP (3389)
  --enable-vnc             Enable VNC server only (wayvnc via raspi-config on RPi OS)
  --enable-rdp             Install and configure xrdp + xorgxrdp with Pi OS Wayland/DRM fixes
  --disable-all            Disable and stop VNC and xrdp services

Options:
  --user <USERNAME>        Target user for ~/.xsession (default: SUDO_USER or current user)
  --desktop <MODE>         X11 session for RDP: auto, rpd-x, xfce, lxde (default: auto)
  --dry-run                Print planned actions without modifying the system
  -h, --help               Show this help message

Examples:
  $0 --status                              # Check VNC/RDP services & ports (no sudo)
  sudo $0 --enable-all                     # Enable both VNC (5900) and RDP (3389)
  sudo $0 --enable-rdp --desktop xfce      # Install xrdp using XFCE4 session
  sudo $0 --disable-all                    # Stop and disable VNC & RDP services
  $0 --enable-all --dry-run                # Preview changes without modifying the system
EOF
}

run_cmd() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '%b[DRY-RUN]%b %s\n' "${YELLOW}" "${NC}" "$*"
        return 0
    fi
    "$@"
}

require_root_if_needed() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        return 0
    fi
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        log_error "This action requires root privileges (run with sudo)."
        exit 1
    fi
}

resolve_user_home() {
    local u="$1"
    local h=""
    h="$(getent passwd "${u}" 2>/dev/null | cut -d: -f6 || true)"
    if [[ -n "${h}" ]]; then
        printf '%s' "${h}"
    else
        printf '%s' "${HOME}"
    fi
}

detect_x11_desktop_cmd() {
    case "${DESKTOP_CMD}" in
        rpd-x) printf '%s' "/usr/bin/startx-rpd"; return 0 ;;
        xfce)  printf '%s' "/usr/bin/startxfce4"; return 0 ;;
        lxde)  printf '%s' "/usr/bin/startlxde-pi"; return 0 ;;
        auto)
            if [[ -x /usr/bin/startx-rpd ]]; then
                printf '%s' "/usr/bin/startx-rpd"
            elif [[ -x /usr/bin/startlxde-pi ]]; then
                printf '%s' "/usr/bin/startlxde-pi"
            elif [[ -x /usr/bin/startxfce4 ]]; then
                printf '%s' "/usr/bin/startxfce4"
            elif [[ -x /usr/bin/openbox-session ]]; then
                printf '%s' "/usr/bin/openbox-session"
            else
                printf '%s' "/etc/X11/Xsession"
            fi
            ;;
        *)
            log_error "Invalid --desktop '${DESKTOP_CMD}' (expected: auto, rpd-x, xfce, lxde)."
            exit 1
            ;;
    esac
}

open_ufw_port_if_active() {
    local port="$1"
    if ! command -v ufw >/dev/null 2>&1; then
        return 0
    fi
    if ufw status 2>/dev/null | grep -qi '^Status:[[:space:]]*active'; then
        log_info "UFW is active; allowing ${port}/tcp..."
        run_cmd ufw allow "${port}/tcp"
    fi
}

do_status() {
    printf '%b=== Remote Desktop (RDP + VNC) Status ===%b\n' "${CYAN}" "${NC}"
    printf 'Host        : %s (%s)\n' "$(hostname)" "$(uname -m)"
    if [[ -r /etc/os-release ]]; then
        printf 'OS          : %s\n' "$(grep '^PRETTY_NAME=' /etc/os-release | cut -d= -f2- | tr -d '"')"
    fi
    printf 'Target User : %s\n' "${TARGET_USER}"

    echo ""
    printf '%b--- Services ---%b\n' "${CYAN}" "${NC}"
    for svc in wayvnc vncserver-x11-serviced xrdp xrdp-sesman; do
        if systemctl list-unit-files "${svc}.service" 2>/dev/null | grep -q "${svc}.service"; then
            local state enabled
            state="$(systemctl is-active "${svc}" 2>/dev/null || echo inactive)"
            enabled="$(systemctl is-enabled "${svc}" 2>/dev/null || echo disabled)"
            printf '  %-24s active=%-10s boot=%s\n' "${svc}.service" "${state}" "${enabled}"
        fi
    done

    echo ""
    printf '%b--- Listening Ports (5900 VNC / 3389 RDP) ---%b\n' "${CYAN}" "${NC}"
    if command -v ss >/dev/null 2>&1; then
        ss -tln 2>/dev/null | grep -E ':(5900|3389)[[:space:]]' || echo "  (none listening)"
    fi

    echo ""
    printf '%b--- xrdp Config & User ~/.xsession ---%b\n' "${CYAN}" "${NC}"
    if [[ -r /etc/X11/xrdp/xorg.conf ]]; then
        grep -n 'DRMDevice' /etc/X11/xrdp/xorg.conf 2>/dev/null || true
    else
        echo "  /etc/X11/xrdp/xorg.conf not present (xrdp not installed)."
    fi
    local user_home
    user_home="$(resolve_user_home "${TARGET_USER}")"
    if [[ -f "${user_home}/.xsession" ]]; then
        printf '  %s/.xsession exists:\n' "${user_home}"
        sed 's/^/    /' "${user_home}/.xsession"
    else
        printf '  %s/.xsession not set.\n' "${user_home}"
    fi
}

enable_vnc() {
    require_root_if_needed
    log_info "Enabling VNC server (TCP port 5900)..."

    if command -v raspi-config >/dev/null 2>&1; then
        log_info "Using raspi-config nonint do_vnc 0 (enables wayvnc on Wayland or VNC on X11)..."
        run_cmd raspi-config nonint do_vnc 0
    else
        log_info "raspi-config not found; installing and enabling wayvnc..."
        run_cmd env DEBIAN_FRONTEND=noninteractive apt-get update -qq
        run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y wayvnc
        if systemctl list-unit-files wayvnc.service 2>/dev/null | grep -q 'wayvnc.service'; then
            run_cmd systemctl enable --now wayvnc
        fi
    fi

    open_ufw_port_if_active 5900
    log_success "VNC enabled on port 5900."
}

enable_rdp() {
    require_root_if_needed
    local user_home desktop_bin
    user_home="$(resolve_user_home "${TARGET_USER}")"
    desktop_bin="$(detect_x11_desktop_cmd)"

    log_info "Installing xrdp and xorgxrdp..."
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get update -qq
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y xrdp xorgxrdp

    log_info "Adding xrdp user to ssl-cert group..."
    run_cmd adduser xrdp ssl-cert

    # Clear DRMDevice in /etc/X11/xrdp/xorg.conf to avoid black-screen/DRM conflicts on Raspberry Pi
    if [[ -f /etc/X11/xrdp/xorg.conf ]]; then
        log_info "Clearing DRMDevice in /etc/X11/xrdp/xorg.conf (backup: /etc/X11/xrdp/xorg.conf.bak)..."
        run_cmd cp -n /etc/X11/xrdp/xorg.conf /etc/X11/xrdp/xorg.conf.bak
        run_cmd sed -i 's:/dev/dri/renderD128::g' /etc/X11/xrdp/xorg.conf
    elif [[ "${DRY_RUN}" == "true" ]]; then
        log_info "[DRY-RUN] Would back up /etc/X11/xrdp/xorg.conf and clear /dev/dri/renderD128"
    fi

    # Write clean LF ~/.xsession unsetting DBUS/XDG_RUNTIME_DIR so RDP coexists with local Wayland session
    local xsession_file="${user_home}/.xsession"
    log_info "Configuring ${xsession_file} -> ${desktop_bin}..."
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '%b[DRY-RUN]%b Write %s (unset DBUS_SESSION_BUS_ADDRESS, unset XDG_RUNTIME_DIR, exec %s)\n' \
            "${YELLOW}" "${NC}" "${xsession_file}" "${desktop_bin}"
    else
        cat > "${xsession_file}" <<EOF
#!/bin/sh
unset DBUS_SESSION_BUS_ADDRESS
unset XDG_RUNTIME_DIR
exec ${desktop_bin}
EOF
        chmod +x "${xsession_file}"
        if id "${TARGET_USER}" >/dev/null 2>&1; then
            chown "${TARGET_USER}:${TARGET_USER}" "${xsession_file}"
        fi
    fi

    log_info "Enabling and restarting xrdp & xrdp-sesman..."
    run_cmd systemctl enable --now xrdp xrdp-sesman
    run_cmd systemctl restart xrdp xrdp-sesman

    open_ufw_port_if_active 3389
    log_success "RDP enabled on port 3389 (session launcher: ${desktop_bin})."
}

disable_all() {
    require_root_if_needed
    log_info "Stopping and disabling VNC and RDP services..."

    if command -v raspi-config >/dev/null 2>&1; then
        run_cmd raspi-config nonint do_vnc 1 || true
    fi

    for svc in wayvnc vncserver-x11-serviced xrdp xrdp-sesman; do
        if systemctl list-unit-files "${svc}.service" 2>/dev/null | grep -q "${svc}.service"; then
            run_cmd systemctl disable --now "${svc}" || true
        fi
    done

    log_success "VNC and RDP services stopped and disabled."
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --status)      ACTION="status"; shift ;;
        --enable-all)  ACTION="enable-all"; shift ;;
        --enable-vnc)  ACTION="enable-vnc"; shift ;;
        --enable-rdp)  ACTION="enable-rdp"; shift ;;
        --disable-all) ACTION="disable-all"; shift ;;
        --user)        TARGET_USER="${2:-}"; shift 2 ;;
        --desktop)     DESKTOP_CMD="${2:-}"; shift 2 ;;
        --dry-run)     DRY_RUN="true"; shift ;;
        -h|--help)     usage; exit 0 ;;
        *)
            log_error "Unknown option: $1"
            usage
            exit 1
            ;;
    esac
done

case "${ACTION}" in
    status)      do_status ;;
    enable-all)  enable_vnc; enable_rdp; do_status ;;
    enable-vnc)  enable_vnc; do_status ;;
    enable-rdp)  enable_rdp; do_status ;;
    disable-all) disable_all; do_status ;;
esac
