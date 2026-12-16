#!/usr/bin/env bash
# ==============================================================================
# Realtek rtw88 PCIe Wi-Fi (RTL8821CE / RTL8822BE / RTL8822CE / RTL8723DE)
# Deep PS, LPS & PCIe ASPM / L1 PM Substates Fix for Linux
#
# Verified on: Lenovo IdeaPad 81MU (Whiskey Lake-U, BIOS FADT NO_ASPM),
#              Ubuntu 24.04.4 LTS (kernel 6.16.4), Realtek RTL8821CE [10ec:c821]
#
# Fixes recurring dmesg errors:
#   - firmware failed to ack driver for leaving Deep Power mode
#   - failed to read ASPM, ret=-5 / firmware failed to leave lps state
#   - failed to poll offset=0x5 mask=0x2 value=0x0 / mac power on failed
#   - PCIe device falling off the bus (!!! Unknown header type 7f)
# ==============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
NC='\033[0m'

ACTION="status"
DISABLE_MSI="false"
DRY_RUN="false"

MODPROBE_CONF="/etc/modprobe.d/rtw88.conf"
NM_DEFAULT_CONF="/etc/NetworkManager/conf.d/default-wifi-powersave-on.conf"
NM_OVERRIDE_CONF="/etc/NetworkManager/conf.d/zz-wifi-powersave-off.conf"
NM_DISPATCHER="/etc/NetworkManager/dispatcher.d/99-rtw88-no-powersave"
ASPM_HELPER="/usr/local/sbin/rtw88-disable-aspm.sh"
UDEV_RULE="/etc/udev/rules.d/80-rtw88-no-aspm.rules"
SYSTEMD_UNIT="/etc/systemd/system/rtw88-disable-aspm.service"
SLEEP_HOOK="/usr/lib/systemd/system-sleep/rtw88-disable-aspm"

# Realtek rtw88 PCIe Wi-Fi device IDs (vendor 0x10ec)
RTW88_PCI_IDS=("0xc821" "0xc82b" "0xb822" "0xc822" "0xd723")

log_info()    { printf '%b[INFO]%b  %s\n' "${CYAN}" "${NC}" "$*"; }
log_warn()    { printf '%b[WARN]%b  %s\n' "${YELLOW}" "${NC}" "$*" >&2; }
log_error()   { printf '%b[ERROR]%b %s\n' "${RED}" "${NC}" "$*" >&2; }
log_success() { printf '%b[OK]%b    %s\n' "${GREEN}" "${NC}" "$*"; }

usage() {
    cat <<EOF
Usage: $0 [ACTION] [OPTIONS]

Diagnose and permanently fix Realtek rtw88 PCIe Wi-Fi dropouts and dmesg errors
(RTL8821CE / RTL8822BE / RTL8822CE / RTL8723DE) caused by Deep PS, LPS,
NetworkManager Wi-Fi power saving, and BIOS-locked PCIe ASPM / L1.1/L1.2 Substates.

Actions:
  --status         Inspect rtw88 PCIe devices, ASPM/L1SS registers, module params,
                   NetworkManager powersave, and recent dmesg errors (default, no sudo)
  --install        Install persistent modprobe, NetworkManager, udev, systemd &
                   suspend/resume fixes and apply them immediately
  --apply-now      Apply runtime PCIe ASPM/L1SS and iw power_save off immediately
  --uninstall      Remove all persistent rtw88 fix files and reload services
  -h, --help       Show this help message

Options:
  --disable-msi    Also set 'disable_msi=y' on rtw88_pci (for systems with MSI IRQ drops)
  --dry-run        Print planned actions without modifying the system

Examples:
  $0 --status
  sudo $0 --install
  sudo $0 --install --disable-msi
  sudo $0 --apply-now
  $0 --install --dry-run
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --status)      ACTION="status"; shift ;;
            --install)     ACTION="install"; shift ;;
            --apply-now)   ACTION="apply"; shift ;;
            --uninstall)   ACTION="uninstall"; shift ;;
            --disable-msi) DISABLE_MSI="true"; shift ;;
            --dry-run)     DRY_RUN="true"; shift ;;
            -h|--help)     usage; exit 0 ;;
            *)             log_error "Unknown option: $1"; usage; exit 1 ;;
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

require_root() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        return 0
    fi
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        log_error "This action requires root privileges (run with sudo)."
        exit 1
    fi
}

is_rtw88_device_id() {
    local dev_id="$1"
    local known
    for known in "${RTW88_PCI_IDS[@]}"; do
        if [[ "${dev_id}" == "${known}" ]]; then
            return 0
        fi
    done
    return 1
}

find_rtw88_pci_devices() {
    local dev_path vendor device drv
    for dev_path in /sys/bus/pci/devices/*; do
        [[ -f "${dev_path}/vendor" && -f "${dev_path}/device" ]] || continue
        vendor="$(cat "${dev_path}/vendor" 2>/dev/null || true)"
        device="$(cat "${dev_path}/device" 2>/dev/null || true)"
        drv=""
        if [[ -L "${dev_path}/driver" ]]; then
            drv="$(basename "$(readlink -f "${dev_path}/driver")")"
        fi
        if [[ "${drv}" == rtw88* ]] || { [[ "${vendor}" == "0x10ec" ]] && is_rtw88_device_id "${device}"; }; then
            basename "${dev_path}"
        fi
    done
}

find_rtw88_net_ifaces() {
    local net_path drv
    for net_path in /sys/class/net/*; do
        [[ -L "${net_path}/device/driver" ]] || continue
        drv="$(basename "$(readlink -f "${net_path}/device/driver")")"
        if [[ "${drv}" == rtw88* ]]; then
            basename "${net_path}"
        fi
    done
}

write_file_content() {
    local dest="$1"
    local mode="$2"
    local content="$3"
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '%b[DRY-RUN]%b write %s (mode %s)\n' "${YELLOW}" "${NC}" "${dest}" "${mode}"
        return 0
    fi
    install -d "$(dirname "${dest}")"
    printf '%s' "${content}" > "${dest}"
    chmod "${mode}" "${dest}"
}

do_install() {
    require_root

    log_info "1. Writing ${MODPROBE_CONF}..."
    local pci_opts="disable_aspm=y"
    if [[ "${DISABLE_MSI}" == "true" ]]; then
        pci_opts="disable_aspm=y disable_msi=y"
    fi
    write_file_content "${MODPROBE_CONF}" 0644 \
"options rtw88_core disable_lps_deep=y
options rtw88_pci ${pci_opts}
"

    log_info "2. Disabling NetworkManager Wi-Fi power saving..."
    local nm_content
    nm_content="[connection]
wifi.powersave = 2
"
    if [[ -d /etc/NetworkManager/conf.d ]]; then
        # zz-* sorts after Ubuntu's default-wifi-powersave-on.conf ('d' < 'z')
        write_file_content "${NM_OVERRIDE_CONF}" 0644 "${nm_content}"
        if [[ -f "${NM_DEFAULT_CONF}" ]]; then
            write_file_content "${NM_DEFAULT_CONF}" 0644 "${nm_content}"
        fi
    fi

    if [[ -d /etc/NetworkManager/dispatcher.d ]]; then
        write_file_content "${NM_DISPATCHER}" 0755 \
'#!/bin/sh
iface="$1"
action="$2"
case "$action" in
  up|connectivity-change)
    if [ -e "/sys/class/net/$iface/device/driver" ]; then
      drv=$(basename "$(readlink -f "/sys/class/net/$iface/device/driver")")
      case "$drv" in
        rtw88*)
          iw dev "$iface" set power_save off 2>/dev/null || true
          ;;
      esac
    fi
    ;;
esac
'
    fi

    log_info "3. Installing PCIe ASPM / L1 PM Substates disable helper (${ASPM_HELPER})..."
    write_file_content "${ASPM_HELPER}" 0755 \
'#!/usr/bin/env bash
# Disable PCIe runtime PM, L1 PM Substates (L1.1/L1.2), and ASPM (L0s/L1)
# on Realtek rtw88 PCIe Wi-Fi adapters and their parent PCIe root port.

set -euo pipefail

disable_pci_pm() {
    local dev="$1"
    local sysdir="/sys/bus/pci/devices/${dev}"

    if [[ -w "${sysdir}/power/control" ]]; then
        echo on > "${sysdir}/power/control" 2>/dev/null || true
    fi

    local vid
    vid="$(setpci -s "${dev}" VENDOR_ID 2>/dev/null || true)"
    if [[ -z "${vid}" || "${vid}" == "ffff" ]]; then
        return 0
    fi

    # Disable L1 PM Substates (L1.1/L1.2) before clearing ASPM L1
    if setpci -s "${dev}" ECAP_L1PM+0x08.b >/dev/null 2>&1; then
        setpci -s "${dev}" ECAP_L1PM+0x08.b=0x00:0x0f 2>/dev/null || true
    fi

    # Disable ASPM L0s/L1 in PCIe Link Control
    if setpci -s "${dev}" CAP_EXP+0x10.b >/dev/null 2>&1; then
        setpci -s "${dev}" CAP_EXP+0x10.b=0x00:0x03 2>/dev/null || true
    fi
}

for dev_path in /sys/bus/pci/devices/*; do
    [[ -f "${dev_path}/vendor" && -f "${dev_path}/device" ]] || continue
    vendor="$(cat "${dev_path}/vendor" 2>/dev/null || true)"
    device="$(cat "${dev_path}/device" 2>/dev/null || true)"
    drv=""
    if [[ -L "${dev_path}/driver" ]]; then
        drv="$(basename "$(readlink -f "${dev_path}/driver")")"
    fi
    case "${vendor}:${device}" in
        0x10ec:0xc821|0x10ec:0xc82b|0x10ec:0xb822|0x10ec:0xc822|0x10ec:0xd723)
            match="true" ;;
        *)
            [[ "${drv}" == rtw88* ]] && match="true" || match="false" ;;
    esac
    if [[ "${match}" == "true" ]]; then
        ep="$(basename "${dev_path}")"
        parent_path="$(readlink -f "${dev_path}/..")"
        parent="$(basename "${parent_path}")"

        disable_pci_pm "${ep}"
        if [[ "${parent}" == 0000:* ]]; then
            disable_pci_pm "${parent}"
        fi
    fi
done
'

    log_info "4. Installing udev rule, systemd boot unit, and resume hook..."
    write_file_content "${UDEV_RULE}" 0644 \
'ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x10ec", ATTR{device}=="0xc821|0xc82b|0xb822|0xc822|0xd723", RUN+="/usr/local/sbin/rtw88-disable-aspm.sh"
'

    write_file_content "${SYSTEMD_UNIT}" 0644 \
'[Unit]
Description=Disable PCIe ASPM and L1 PM Substates for Realtek rtw88 Wi-Fi
After=systemd-udev-settle.service
Before=NetworkManager.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/rtw88-disable-aspm.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
'

    if [[ -d /usr/lib/systemd/system-sleep ]]; then
        write_file_content "${SLEEP_HOOK}" 0755 \
'#!/bin/sh
case "$1" in
  post)
    /usr/local/sbin/rtw88-disable-aspm.sh || true
    ;;
esac
'
    fi

    if command -v udevadm >/dev/null 2>&1; then
        run_cmd udevadm control --reload-rules
    fi
    if command -v systemctl >/dev/null 2>&1; then
        run_cmd systemctl daemon-reload
        run_cmd systemctl enable --now rtw88-disable-aspm.service
    fi
    if command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager 2>/dev/null; then
        run_cmd nmcli general reload
    fi

    do_apply_runtime

    log_success "Persistent rtw88 Wi-Fi fixes installed."
    if [[ "${DRY_RUN}" != "true" ]]; then
        local ep vid
        while IFS= read -r ep; do
            [[ -n "${ep}" ]] || continue
            vid="$(setpci -s "${ep}" VENDOR_ID 2>/dev/null || true)"
            if [[ "${vid}" == "ffff" ]]; then
                log_warn "PCIe device ${ep} is currently wedged off the bus (header type 7f / VENDOR_ID=ffff)."
                log_warn "Reboot (or power cycle) once so the card re-initializes with the new settings active."
            fi
        done < <(find_rtw88_pci_devices)
    fi
}

do_apply_runtime() {
    require_root
    if [[ -x "${ASPM_HELPER}" ]]; then
        log_info "Applying PCIe ASPM/L1SS disable via ${ASPM_HELPER}..."
        run_cmd "${ASPM_HELPER}"
    elif [[ "${DRY_RUN}" == "true" ]]; then
        run_cmd "${ASPM_HELPER}"
    else
        log_warn "${ASPM_HELPER} not found; run 'sudo $0 --install' first."
    fi

    if command -v iw >/dev/null 2>&1; then
        local iface
        while IFS= read -r iface; do
            [[ -n "${iface}" ]] || continue
            log_info "Disabling Wi-Fi power_save on ${iface}..."
            run_cmd iw dev "${iface}" set power_save off || true
        done < <(find_rtw88_net_ifaces)
    fi
}

do_uninstall() {
    require_root
    log_info "Removing persistent rtw88 fix files..."
    if command -v systemctl >/dev/null 2>&1; then
        run_cmd systemctl disable --now rtw88-disable-aspm.service || true
    fi
    run_cmd rm -f "${MODPROBE_CONF}" "${NM_OVERRIDE_CONF}" "${NM_DISPATCHER}" \
        "${ASPM_HELPER}" "${UDEV_RULE}" "${SYSTEMD_UNIT}" "${SLEEP_HOOK}"
    if command -v udevadm >/dev/null 2>&1; then
        run_cmd udevadm control --reload-rules || true
    fi
    if command -v systemctl >/dev/null 2>&1; then
        run_cmd systemctl daemon-reload || true
    fi
    if command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager 2>/dev/null; then
        run_cmd nmcli general reload || true
    fi
    log_success "Removed rtw88 fix files (note: ${NM_DEFAULT_CONF} was left intact if present)."
}

show_pci_pm_state() {
    local dev="$1"
    local label="$2"
    local pctrl="unknown"
    if [[ -r "/sys/bus/pci/devices/${dev}/power/control" ]]; then
        pctrl="$(cat "/sys/bus/pci/devices/${dev}/power/control" 2>/dev/null || echo unknown)"
    fi

    if command -v setpci >/dev/null 2>&1 && [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        local vid lnk l1ss
        vid="$(setpci -s "${dev}" VENDOR_ID 2>/dev/null || echo err)"
        if [[ "${vid}" == "ffff" ]]; then
            log_error "${label} ${dev}: WEDGED off PCIe bus (VENDOR_ID=ffff / header type 7f) — reboot needed!"
            return 0
        fi
        lnk="$(setpci -s "${dev}" CAP_EXP+0x10.b 2>/dev/null || echo n/a)"
        l1ss="$(setpci -s "${dev}" ECAP_L1PM+0x08.b 2>/dev/null || echo n/a)"
        log_info "${label} ${dev}: power/control=${pctrl}, CAP_EXP+0x10.b=0x${lnk} (low 2 bits=ASPM), ECAP_L1PM+0x08.b=0x${l1ss} (low 4 bits=L1SS)"
    else
        log_info "${label} ${dev}: power/control=${pctrl} (run with sudo to inspect raw ASPM/L1SS PCIe registers)"
    fi
}

show_status() {
    log_info "Realtek rtw88 PCIe Wi-Fi diagnostics:"

    local found_pci="false"
    local ep parent
    while IFS= read -r ep; do
        [[ -n "${ep}" ]] || continue
        found_pci="true"
        parent="$(basename "$(readlink -f "/sys/bus/pci/devices/${ep}/..")")"
        if command -v lspci >/dev/null 2>&1; then
            log_success "Detected PCIe device: $(lspci -nn -s "${ep}")"
        else
            log_success "Detected PCIe device: ${ep}"
        fi
        show_pci_pm_state "${ep}" "Endpoint"
        if [[ "${parent}" == 0000:* ]]; then
            show_pci_pm_state "${parent}" "RootPort"
        fi
    done < <(find_rtw88_pci_devices)

    if [[ "${found_pci}" == "false" ]]; then
        log_warn "No Realtek rtw88 PCIe Wi-Fi adapter detected on this host."
    fi

    if [[ -d /sys/module/rtw88_core/parameters || -d /sys/module/rtw88_pci/parameters ]]; then
        local p
        for p in /sys/module/rtw88_core/parameters/disable_lps_deep \
                 /sys/module/rtw88_pci/parameters/disable_aspm \
                 /sys/module/rtw88_pci/parameters/disable_msi; do
            if [[ -r "${p}" ]]; then
                log_info "Module param $(basename "$(dirname "$(dirname "${p}")")").$(basename "${p}")=$(cat "${p}")"
            fi
        done
    else
        log_info "rtw88 kernel modules are not currently loaded."
    fi

    if command -v iw >/dev/null 2>&1; then
        local iface ps_state
        while IFS= read -r iface; do
            [[ -n "${iface}" ]] || continue
            ps_state="$(iw dev "${iface}" get power_save 2>/dev/null || echo unknown)"
            log_info "Interface ${iface}: ${ps_state}"
        done < <(find_rtw88_net_ifaces)
    fi

    if command -v NetworkManager >/dev/null 2>&1; then
        local nm_ps
        nm_ps="$(NetworkManager --print-config 2>/dev/null | grep -E '^wifi\.powersave=' | tail -n 1 || true)"
        if [[ -n "${nm_ps}" ]]; then
            log_info "NetworkManager effective ${nm_ps} (2=disabled, 3=enabled)"
        fi
    fi

    if command -v systemctl >/dev/null 2>&1; then
        if systemctl list-unit-files rtw88-disable-aspm.service >/dev/null 2>&1; then
            log_info "rtw88-disable-aspm.service: $(systemctl is-enabled rtw88-disable-aspm.service 2>/dev/null || echo unknown) / $(systemctl is-active rtw88-disable-aspm.service 2>/dev/null || echo inactive)"
        else
            log_warn "rtw88-disable-aspm.service is not installed. Run: sudo $0 --install"
        fi
    fi

    if command -v dmesg >/dev/null 2>&1; then
        local err_count
        err_count="$(dmesg 2>/dev/null | grep -icE 'rtw88.*(fail|warn|error|timeout)' || true)"
        if [[ "${err_count}" -gt 0 ]]; then
            log_warn "Found ${err_count} rtw88 error/warning lines in dmesg (showing last 5):"
            dmesg -T 2>/dev/null | grep -iE 'rtw88.*(fail|warn|error|timeout)' | tail -n 5 | sed 's/^/        /' || true
        else
            log_success "No rtw88 errors or warnings in dmesg."
        fi
    fi
}

main() {
    parse_args "$@"
    case "${ACTION}" in
        status)    show_status ;;
        install)   do_install ;;
        apply)     do_apply_runtime ;;
        uninstall) do_uninstall ;;
        *)         log_error "Invalid action: ${ACTION}"; exit 1 ;;
    esac
}

main "$@"
