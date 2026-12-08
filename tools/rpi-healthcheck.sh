#!/usr/bin/env bash
# ==============================================================================
# Raspberry Pi & Linux Node Healthcheck & Readiness Diagnostic
# Non-destructive (works without sudo): checks power/throttling, memory/swap,
# disk, Kubernetes readiness, legacy APT lists, USB SDR/Modem/Tape hardware,
# and offline survival data inventory.
# ==============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
BOLD='\033[1m'
NC='\033[0m'

WARNINGS=0

ok()   { printf "${GREEN}[OK]${NC}    %s\n" "$*"; }
info() { printf "${CYAN}[INFO]${NC}  %s\n" "$*"; }
warn() { printf "${YELLOW}[WARN]${NC}  %s\n" "$*"; WARNINGS=$((WARNINGS + 1)); }
fail() { printf "${RED}[FAIL]${NC}  %s\n" "$*"; WARNINGS=$((WARNINGS + 1)); }

section() {
    printf "\n${CYAN}${BOLD}=== %s ===${NC}\n" "$*"
}

check_system() {
    section "1. System & Hardware"
    local pretty_os="Unknown"
    if [[ -r /etc/os-release ]]; then
        # shellcheck source=/dev/null
        source /etc/os-release
        pretty_os="${PRETTY_NAME:-${ID:-Unknown}}"
    fi
    info "Host: $(hostname) | Kernel: $(uname -r) | Arch: $(uname -m)"
    info "OS:   ${pretty_os}"

    if command -v vcgencmd >/dev/null 2>&1; then
        local temp throttled_raw hex_val dec_val
        temp="$(vcgencmd measure_temp 2>/dev/null || echo 'unknown')"
        info "RPi Temperature: ${temp}"

        throttled_raw="$(vcgencmd get_throttled 2>/dev/null || true)"
        hex_val="${throttled_raw#*=}"
        if [[ "${hex_val}" =~ ^0x[0-9a-fA-F]+$ ]]; then
            dec_val=$((hex_val))
            if [[ "${dec_val}" -eq 0 ]]; then
                ok "Power & Thermal status clean (${hex_val})"
            else
                if (( dec_val & 0x1 ));     then fail "ACTIVE under-voltage detected! Use a 5V/5A USB-C PD PSU for RPi 5."; fi
                if (( dec_val & 0x2 ));     then warn "ACTIVE ARM frequency capping."; fi
                if (( dec_val & 0x4 ));     then warn "ACTIVE thermal throttling."; fi
                if (( dec_val & 0x10000 )); then warn "Under-voltage occurred since boot (${hex_val}) — check PSU/cable before attaching USB SDR/Modem/HBA."; fi
                if (( dec_val & 0x20000 )); then warn "ARM frequency capping occurred since boot (${hex_val})."; fi
                if (( dec_val & 0x40000 )); then warn "Throttling occurred since boot (${hex_val})."; fi
                if (( dec_val & 0x80000 )); then warn "Soft temperature limit occurred since boot (${hex_val})."; fi
            fi
        fi
    elif [[ -r /sys/class/thermal/thermal_zone0/temp ]]; then
        local mc
        mc="$(cat /sys/class/thermal/thermal_zone0/temp)"
        info "CPU Temperature: $((mc / 1000)).$(((mc % 1000) / 100))'C"
    fi

    for led_path in /sys/class/leds/ACT /sys/class/leds/led0 /sys/class/leds/PWR /sys/class/leds/led1; do
        if [[ -r "${led_path}/trigger" ]]; then
            local led_name trig
            led_name="$(basename "${led_path}")"
            trig="$(grep -oE '\[[^]]+\]' "${led_path}/trigger" | tr -d '[]' || echo unknown)"
            info "LED ${led_name} trigger: [${trig}]"
        fi
    done
}

check_resources() {
    section "2. Memory, Swap & Storage"
    free -h | sed 's/^/  /'
    df -h / | sed 's/^/  /'

    local swap_kb
    swap_kb="$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"
    if [[ "${swap_kb}" -gt 0 ]]; then
        info "Active swap: $((swap_kb / 1024)) MiB (good for Survival/RF builds; must be disabled before kubeadm)."
    else
        ok "Swap is disabled (Kubernetes kubeadm compatible)."
    fi
}

check_k8s_readiness() {
    section "3. Kubernetes Readiness"
    if [[ -r /proc/cgroups ]]; then
        if awk '$1 == "memory" && $4 == "1" { found=1 } END { exit !found }' /proc/cgroups; then
            ok "Kernel memory cgroup is active."
        else
            warn "Kernel memory cgroup is NOT active (add 'cgroup_memory=1 cgroup_enable=memory' to /boot/firmware/cmdline.txt and reboot for K8s/K3s)."
        fi
    fi

    for list_file in /etc/apt/sources.list.d/kubernetes.list /etc/apt/sources.list.d/docker.list; do
        if [[ -r "${list_file}" ]]; then
            if grep -q 'apt\.kubernetes\.io' "${list_file}"; then
                fail "Deprecated apt.kubernetes.io repo found in ${list_file} — remove before apt-get update."
            fi
            if grep -q 'download\.docker\.com/linux/ubuntu' "${list_file}" && grep -qi '^ID=debian' /etc/os-release 2>/dev/null; then
                fail "Mismatched Ubuntu Docker repo found in ${list_file} on Debian — remove before apt-get update."
            fi
        fi
    done

    if [[ -r /etc/containerd/config.toml ]]; then
        if grep -q 'SystemdCgroup = true' /etc/containerd/config.toml; then
            ok "containerd has SystemdCgroup = true."
        else
            warn "containerd config does not set SystemdCgroup = true."
        fi
        if grep -q 'bin_dir = "/usr/lib/cni"' /etc/containerd/config.toml; then
            warn "containerd CNI bin_dir is /usr/lib/cni (should be /opt/cni/bin for Flannel/kubernetes-cni)."
        fi
    fi

    local bins=(containerd docker kubeadm kubelet kubectl k3s)
    for b in "${bins[@]}"; do
        if command -v "${b}" >/dev/null 2>&1; then
            info "Installed: ${b} ($(command -v "${b}"))"
        fi
    done
}

check_hardware_peripherals() {
    section "4. RF / Modem / Tape Peripherals"
    if command -v lsusb >/dev/null 2>&1; then
        local interesting
        interesting="$(lsusb | grep -iE 'hackrf|rtl|realtek|conexant|modem|serial|cp210|ch340|ftdi|u-blox|gps|scsi|lto' || true)"
        if [[ -n "${interesting}" ]]; then
            ok "Detected RF/Serial/Storage USB devices:"
            printf '%s\n' "${interesting}" | sed 's/^/  /'
        else
            info "No USB SDR, GPS, or USB modem currently attached."
        fi
    fi

    shopt -s nullglob
    local serial_nodes=(/dev/ttyACM* /dev/ttyUSB*)
    local tape_nodes=(/dev/nst*)
    shopt -u nullglob

    if [[ "${#serial_nodes[@]}" -gt 0 ]]; then
        ok "Serial/Modem nodes: ${serial_nodes[*]}"
    else
        info "No /dev/ttyACM* or /dev/ttyUSB* serial nodes present."
    fi

    if [[ "${#tape_nodes[@]}" -gt 0 ]]; then
        ok "Tape drive devices detected: ${tape_nodes[*]}"
    else
        info "No /dev/nst* tape drive detected."
    fi
}

check_offline_inventory() {
    section "5. Off-Grid Survival Inventory & Services"
    local map_dir="${HOME}/offline_maps"
    local zim_dir="${HOME}/zim_data"

    if [[ -d "${map_dir}" ]]; then
        local map_size map_count
        map_size="$(du -sh "${map_dir}" 2>/dev/null | awk '{print $1}')"
        map_count="$(find "${map_dir}" -maxdepth 1 \( -name '*.osm.pbf' -o -name '*.map' -o -name '*.bin' \) | wc -l)"
        if [[ "${map_count}" -gt 0 ]]; then
            ok "Offline maps (${map_count} map files, ${map_size}) in ${map_dir}"
        else
            info "No extracted map files in ${map_dir} yet."
        fi
        [[ -x "${map_dir}/run-cruiser.sh" ]] && ok "Cruiser Desktop launcher ready (${map_dir}/run-cruiser.sh)"
    else
        info "Offline maps directory (${map_dir}) not created yet."
    fi

    if [[ -d "${zim_dir}" ]]; then
        local zim_count zim_size
        zim_count="$(find "${zim_dir}" -maxdepth 1 -name '*.zim' | wc -l)"
        zim_size="$(du -sh "${zim_dir}" 2>/dev/null | awk '{print $1}')"
        if [[ "${zim_count}" -gt 0 ]]; then
            ok "Kiwix ZIM archives (${zim_count} files, ${zim_size}) in ${zim_dir}"
        else
            warn "No .zim archives in ${zim_dir} — run 'tools/rpi-survival-rf.sh --download-zim zh-med' to populate Kiwix."
        fi
    else
        info "Kiwix ZIM directory (${zim_dir}) not created yet."
    fi

    for svc in containerd docker k3s lighttpd ngircd mumble-server syncthing hylafax avahi-daemon uxplay shairport-sync; do
        if systemctl is-active --quiet "${svc}" 2>/dev/null; then
            ok "Service active: ${svc}"
        fi
    done

    if pgrep -x kiwix-serve >/dev/null 2>&1; then
        ok "kiwix-serve is running (Port 8080)"
    fi
}

main() {
    check_system
    check_resources
    check_k8s_readiness
    check_hardware_peripherals
    check_offline_inventory

    printf '\n'
    if [[ "${WARNINGS}" -eq 0 ]]; then
        ok "Healthcheck complete — 0 warnings."
    else
        warn "Healthcheck complete — ${WARNINGS} warning(s) noted above."
    fi
}

main "$@"
