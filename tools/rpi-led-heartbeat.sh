#!/usr/bin/env bash
# ==============================================================================
# Raspberry Pi Onboard LED Heartbeat & Trigger Manager
# Supports Raspberry Pi 2B/3B/4/5 (both modern ACT/PWR + /boot/firmware/config.txt
# and legacy led0/led1 + /boot/config.txt).
# ==============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
NC='\033[0m'

ACTION="enable"
TARGET_LED="act"
TRIGGER="heartbeat"
PERSIST="true"
INSTALL_SERVICE="false"
DRY_RUN="false"
SERVICE_PATH="/etc/systemd/system/rpi-led-heartbeat.service"

log_info()    { printf '%b[INFO]%b  %s\n' "${CYAN}" "${NC}" "$*"; }
log_warn()    { printf '%b[WARN]%b  %s\n' "${YELLOW}" "${NC}" "$*" >&2; }
log_error()   { printf '%b[ERROR]%b %s\n' "${RED}" "${NC}" "$*" >&2; }
log_success() { printf '%b[OK]%b    %s\n' "${GREEN}" "${NC}" "$*"; }

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Configure Raspberry Pi onboard ACT/PWR LEDs to Linux kernel heartbeat (or other triggers),
both live via /sys/class/leds and persistently via config.txt.

Actions:
  --enable                 Apply trigger to LED (default: ACT -> heartbeat)
  --install-service        Also install & enable rpi-led-heartbeat.service (systemd auto-start on boot)
  --remove-service         Disable and remove rpi-led-heartbeat.service
  --restore                Restore default LED behavior (ACT -> mmc0, PWR -> default-on)
  --stealth                Turn OFF both ACT and PWR LEDs (trigger=none, dark/off-grid mode)
  --status                 Show current live LED triggers, config.txt dtparam, and systemd unit (no sudo)

Options:
  --led <act|pwr|both>     Target LED for --enable: act (green), pwr (red), or both (default: act)
  --trigger <NAME>         Kernel LED trigger: heartbeat, mmc0, default-on, none, cpu, timer (default: heartbeat)
  --temp-only              Apply live via sysfs only (do not edit config.txt)
  --dry-run                Print planned changes without modifying the system
  -h, --help               Show this help message

Examples:
  sudo $0 --enable --install-service             # Green ACT heartbeat live + config.txt + systemd boot service
  sudo $0 --led both --install-service           # BOTH red (PWR) + green (ACT) heartbeat live + boot service
  sudo $0 --led pwr --trigger default-on         # Keep red PWR LED solid on
  sudo $0 --stealth --install-service            # Turn off both LEDs automatically on every boot
  sudo $0 --restore --remove-service             # Restore defaults and remove systemd service
  $0 --status                                    # Check current LED & service status without sudo
EOF
}

resolve_led_dir() {
    local led="$1"
    case "${led}" in
        act)
            if [[ -d /sys/class/leds/ACT ]]; then
                printf '%s' "/sys/class/leds/ACT"
            elif [[ -d /sys/class/leds/led0 ]]; then
                printf '%s' "/sys/class/leds/led0"
            fi
            ;;
        pwr)
            if [[ -d /sys/class/leds/PWR ]]; then
                printf '%s' "/sys/class/leds/PWR"
            elif [[ -d /sys/class/leds/led1 ]]; then
                printf '%s' "/sys/class/leds/led1"
            fi
            ;;
    esac
}

resolve_config_txt() {
    if [[ -f /boot/firmware/config.txt ]]; then
        printf '%s' "/boot/firmware/config.txt"
    elif [[ -f /boot/config.txt ]]; then
        printf '%s' "/boot/config.txt"
    fi
}

get_active_trigger() {
    local led_dir="$1"
    if [[ -r "${led_dir}/trigger" ]]; then
        grep -oE '\[[^]]+\]' "${led_dir}/trigger" | tr -d '[]' || echo "unknown"
    else
        echo "unavailable"
    fi
}

require_root_if_needed() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        return 0
    fi
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        log_error "Modifying LEDs or config.txt requires root privileges (run with sudo)."
        exit 1
    fi
}

apply_live_trigger() {
    local led="$1"
    local trig="$2"
    local led_dir
    led_dir="$(resolve_led_dir "${led}")"

    if [[ -z "${led_dir}" || ! -f "${led_dir}/trigger" ]]; then
        log_warn "LED '${led}' sysfs path not found on this board; skipping live apply."
        return 0
    fi

    if [[ "${trig}" == "heartbeat" ]] && ! grep -qw "heartbeat" "${led_dir}/trigger" 2>/dev/null; then
        log_info "Loading kernel module ledtrig_heartbeat..."
        if [[ "${DRY_RUN}" == "true" ]]; then
            printf '[DRY-RUN] modprobe ledtrig_heartbeat\n'
        else
            modprobe ledtrig_heartbeat || true
        fi
    fi

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] echo %s > %s/trigger\n' "${trig}" "${led_dir}"
        if [[ "${trig}" == "none" && -f "${led_dir}/brightness" ]]; then
            printf '[DRY-RUN] echo 0 > %s/brightness\n' "${led_dir}"
        fi
        return 0
    fi

    if ! grep -qw "${trig}" "${led_dir}/trigger" 2>/dev/null; then
        log_error "Trigger '${trig}' is not supported by ${led_dir}/trigger."
        log_info "Available triggers: $(tr -d '[]' < "${led_dir}/trigger")"
        return 1
    fi

    printf '%s\n' "${trig}" > "${led_dir}/trigger"
    if [[ "${trig}" == "none" && -w "${led_dir}/brightness" ]]; then
        printf '0\n' > "${led_dir}/brightness"
    fi
    log_success "Live ${led^^} LED (${led_dir}) set to '${trig}'."
}

persist_config_dtparam() {
    local led="$1"
    local trig="$2"
    if [[ "${PERSIST}" != "true" ]]; then
        log_info "Skipping config.txt update (--temp-only)."
        return 0
    fi

    local cfg_file
    cfg_file="$(resolve_config_txt)"
    if [[ -z "${cfg_file}" ]]; then
        log_warn "No Raspberry Pi config.txt found; skipping persistence."
        return 0
    fi

    local key="act_led_trigger"
    if [[ "${led}" == "pwr" ]]; then
        key="pwr_led_trigger"
    fi

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Set dtparam=%s=%s in %s\n' "${key}" "${trig}" "${cfg_file}"
        return 0
    fi

    if [[ ! -f "${cfg_file}.led.bak" ]]; then
        cp "${cfg_file}" "${cfg_file}.led.bak"
    fi

    if grep -Eq "^[[:space:]]*#?[[:space:]]*dtparam=${key}=" "${cfg_file}"; then
        sed -ri "s|^[[:space:]]*#?[[:space:]]*dtparam=${key}=.*|dtparam=${key}=${trig}|" "${cfg_file}"
    elif grep -Eq '^\[all\][[:space:]]*$' "${cfg_file}"; then
        printf '\n# Configured by RPi_K8S tools/rpi-led-heartbeat.sh\ndtparam=%s=%s\n' "${key}" "${trig}" >> "${cfg_file}"
    else
        printf '\n[all]\n# Configured by RPi_K8S tools/rpi-led-heartbeat.sh\ndtparam=%s=%s\n' "${key}" "${trig}" >> "${cfg_file}"
    fi
    log_success "Persisted dtparam=${key}=${trig} in ${cfg_file}."
}

install_systemd_service() {
    local act_trig="$1"
    local pwr_trig="${2:-}"

    local exec_cmd="modprobe ledtrig_heartbeat 2>/dev/null || true; "
    exec_cmd+="for d in /sys/class/leds/ACT /sys/class/leds/led0; do [ -w \"\$d/trigger\" ] && echo ${act_trig} > \"\$d/trigger\" && ([ \"${act_trig}\" != \"none\" ] || echo 0 > \"\$d/brightness\") && break; done"
    if [[ -n "${pwr_trig}" ]]; then
        exec_cmd+="; for d in /sys/class/leds/PWR /sys/class/leds/led1; do [ -w \"\$d/trigger\" ] && echo ${pwr_trig} > \"\$d/trigger\" && ([ \"${pwr_trig}\" != \"none\" ] || echo 0 > \"\$d/brightness\") && break; done"
    fi

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Write %s (ACT=%s%s) and run systemctl enable --now rpi-led-heartbeat.service\n' \
            "${SERVICE_PATH}" "${act_trig}" "${pwr_trig:+, PWR=${pwr_trig}}"
        return 0
    fi

    cat <<EOF > "${SERVICE_PATH}"
[Unit]
Description=Configure Raspberry Pi Onboard LED Heartbeat Trigger
After=multi-user.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash -c '${exec_cmd}'

[Install]
WantedBy=multi-user.target
EOF

    chmod 644 "${SERVICE_PATH}"
    systemctl daemon-reload
    systemctl enable --now rpi-led-heartbeat.service
    log_success "Enabled systemd boot service: ${SERVICE_PATH}"
}

remove_systemd_service() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Disable and remove %s\n' "${SERVICE_PATH}"
        return 0
    fi
    if [[ -f "${SERVICE_PATH}" ]]; then
        systemctl disable --now rpi-led-heartbeat.service 2>/dev/null || true
        rm -f "${SERVICE_PATH}"
        systemctl daemon-reload
        log_success "Removed ${SERVICE_PATH}."
    else
        log_info "Systemd service ${SERVICE_PATH} is not installed."
    fi
}

show_status() {
    log_info "=== Raspberry Pi LED Status ==="
    for led in act pwr; do
        local led_dir
        led_dir="$(resolve_led_dir "${led}")"
        if [[ -n "${led_dir}" ]]; then
            printf '  %-4s (%s): [%s]\n' "${led^^}" "${led_dir}" "$(get_active_trigger "${led_dir}")"
        else
            printf '  %-4s: not detected on this host\n' "${led^^}"
        fi
    done

    local cfg_file
    cfg_file="$(resolve_config_txt)"
    if [[ -n "${cfg_file}" ]]; then
        printf '\nConfig (%s):\n' "${cfg_file}"
        grep -E '^[[:space:]]*dtparam=(act|pwr)_led_trigger=' "${cfg_file}" | sed 's/^/  /' || echo "  (no act/pwr_led_trigger dtparam set)"
    fi

    printf '\nSystemd service (rpi-led-heartbeat.service):\n'
    if [[ -f "${SERVICE_PATH}" ]]; then
        printf '  enabled=%s, active=%s\n' \
            "$(systemctl is-enabled rpi-led-heartbeat.service 2>/dev/null || echo unknown)" \
            "$(systemctl is-active rpi-led-heartbeat.service 2>/dev/null || echo unknown)"
    else
        echo "  not installed (run with --install-service to add boot-time systemd unit)"
    fi
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --enable)          ACTION="enable"; shift ;;
            --install-service) INSTALL_SERVICE="true"; shift ;;
            --remove-service)  ACTION="remove-service"; shift ;;
            --restore)         ACTION="restore"; shift ;;
            --stealth)         ACTION="stealth"; shift ;;
            --status)          ACTION="status"; shift ;;
            --led)             TARGET_LED="${2,,}"; shift 2 ;;
            --trigger)         TRIGGER="$2"; shift 2 ;;
            --temp-only)       PERSIST="false"; shift ;;
            --dry-run)         DRY_RUN="true"; shift ;;
            -h|--help)         usage; exit 0 ;;
            *)                 log_error "Unknown option: $1"; usage; exit 1 ;;
        esac
    done

    case "${TARGET_LED}" in
        act|pwr|both) ;;
        *) log_error "Invalid --led '${TARGET_LED}'. Use 'act', 'pwr', or 'both'."; exit 1 ;;
    esac
}

main() {
    parse_args "$@"
    case "${ACTION}" in
        status)
            show_status
            ;;
        remove-service)
            require_root_if_needed
            remove_systemd_service
            ;;
        enable)
            require_root_if_needed
            if [[ "${TARGET_LED}" == "both" ]]; then
                apply_live_trigger "act" "${TRIGGER}"
                persist_config_dtparam "act" "${TRIGGER}"
                apply_live_trigger "pwr" "${TRIGGER}"
                persist_config_dtparam "pwr" "${TRIGGER}"
                if [[ "${INSTALL_SERVICE}" == "true" ]]; then
                    install_systemd_service "${TRIGGER}" "${TRIGGER}"
                fi
            else
                apply_live_trigger "${TARGET_LED}" "${TRIGGER}"
                persist_config_dtparam "${TARGET_LED}" "${TRIGGER}"
                if [[ "${INSTALL_SERVICE}" == "true" ]]; then
                    if [[ "${TARGET_LED}" == "act" ]]; then
                        install_systemd_service "${TRIGGER}" ""
                    else
                        install_systemd_service "heartbeat" "${TRIGGER}"
                    fi
                fi
            fi
            ;;
        restore)
            require_root_if_needed
            apply_live_trigger "act" "mmc0"
            persist_config_dtparam "act" "mmc0"
            apply_live_trigger "pwr" "default-on"
            persist_config_dtparam "pwr" "default-on"
            remove_systemd_service
            ;;
        stealth)
            require_root_if_needed
            apply_live_trigger "act" "none"
            persist_config_dtparam "act" "none"
            apply_live_trigger "pwr" "none"
            persist_config_dtparam "pwr" "none"
            if [[ "${INSTALL_SERVICE}" == "true" ]]; then
                install_systemd_service "none" "none"
            fi
            ;;
    esac
}

main "$@"
