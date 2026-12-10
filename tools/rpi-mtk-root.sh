#!/usr/bin/env bash
# ==============================================================================
# Raspberry Pi / ARM64 Linux MediaTek Android USB Root Toolkit
# Verified on: Lenovo Tab M8 (4th Gen) 2024 (TB301FU, MT8768/MT6765, Android 13)
#
# End-to-end workflow over USB from a Raspberry Pi (aarch64):
#   1. Install adb, fastboot, udev rules, mtkclient venv, and latest Magisk APK
#   2. Dump exact stock partitions via BROM/Preloader (boot, init_boot, vbmeta,
#      seccfg, nvram, nvdata, proinfo, preloader)
#   3. Auto-detect ramdisk target (boot vs init_boot) and patch natively on ARM64
#      using Magisk's official libmagiskboot.so + boot_patch.sh
#   4. Unlock bootloader (seccfg), format metadata/userdata/md_udc, flash patched
#      boot image (and optionally AVB-disabled vbmeta), and reboot
#   5. Install Magisk APK via ADB and verify root (su)
# ==============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
NC='\033[0m'

ACTION="status"
SLOT="a"
WORK_DIR="${HOME}/mtk_root"
MTK_DIR="${HOME}/mtkclient"
MAGISK_APK=""
PREINIT_DEVICE="metadata"
KEEP_VERITY="true"
KEEP_FORCEENCRYPT="true"
DISABLE_VBMETA="false"
SKIP_WIPE="false"
AUTO_YES="false"
DRY_RUN="false"
MODEMMANAGER_WAS_ACTIVE="false"

log_info()    { printf '%b[INFO]%b  %s\n' "${CYAN}" "${NC}" "$*"; }
log_warn()    { printf '%b[WARN]%b  %s\n' "${YELLOW}" "${NC}" "$*" >&2; }
log_error()   { printf '%b[ERROR]%b %s\n' "${RED}" "${NC}" "$*" >&2; }
log_success() { printf '%b[OK]%b    %s\n' "${GREEN}" "${NC}" "$*"; }

usage() {
    cat <<EOF
Usage: $0 [ACTION] [OPTIONS]

Raspberry Pi / ARM64 Linux MediaTek Android USB rooting toolkit using mtkclient
and native ARM64 Magisk offline boot-image patching.

Actions:
  --status                 Show host tools, USB devices, ADB state, and backups (no sudo)
  --install                Install adb, fastboot, mtkclient venv, udev rules, and Magisk APK
  --backup                 Dump exact stock partitions & preloader via MediaTek BROM/Preloader
  --patch                  Auto-detect boot vs init_boot ramdisk, patch with Magisk, build disabled vbmeta
  --unlock-and-flash       Unlock bootloader (seccfg), wipe userdata/metadata/md_udc, flash patched image & reset
  --flash-vbmeta-disabled  Flash AVB-disabled vbmeta_<slot> via BROM (if stock vbmeta triggers dm-verity/bootloop)
  --restore-stock          Restore original stock boot_<slot> and vbmeta_<slot> backups via BROM
  --install-magisk-app     Install Magisk APK onto booted tablet via ADB and verify su access

Options:
  --slot <a|b>             Active A/B slot suffix (default: a)
  --work-dir <DIR>         Directory for backups, Magisk APK, and patched images (default: ~/mtk_root)
  --mtk-dir <DIR>          Path to mtkclient repository (default: ~/mtkclient)
  --magisk-apk <FILE>      Use a local Magisk APK instead of downloading latest from GitHub
  --preinit-device <NAME>  Magisk PREINITDEVICE partition name (default: metadata)
  --disable-vbmeta         Also flash AVB-disabled vbmeta_<slot> during --unlock-and-flash
  --skip-wipe              Skip formatting metadata/userdata/md_udc (only if bootloader is already unlocked!)
  --yes                    Skip interactive destructive confirmation prompt
  --dry-run                Print planned commands without modifying the host or tablet
  -h, --help               Show this help message

Examples:
  $0 --status                                     # Inspect USB, ADB properties, and local backups
  sudo $0 --install                               # Install adb, fastboot, mtkclient, udev rules & Magisk APK
  $0 --backup                                     # Dump stock partitions via MediaTek BROM mode
  $0 --patch                                      # Patch dumped boot_a/init_boot_a natively on ARM64
  $0 --unlock-and-flash                           # Unlock seccfg, wipe userdata, flash Magisk boot & reboot
  $0 --unlock-and-flash --disable-vbmeta          # Same, plus disable AVB verification in vbmeta_a
  $0 --install-magisk-app                         # Install Magisk APK via ADB after Android boots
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

resolve_real_user_home() {
    if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        getent passwd "${SUDO_USER}" | cut -d: -f6
    else
        printf '%s' "${HOME}"
    fi
}

mtk_python() {
    printf '%s' "${MTK_DIR}/.venv/bin/python"
}

mtk_script() {
    printf '%s' "${MTK_DIR}/mtk.py"
}

stop_modemmanager_temporarily() {
    if ! command -v systemctl >/dev/null 2>&1; then
        return 0
    fi
    if systemctl is-active --quiet ModemManager 2>/dev/null; then
        MODEMMANAGER_WAS_ACTIVE="true"
        log_info "Stopping ModemManager temporarily so it does not interfere with MediaTek VCOM/BROM..."
        run_cmd sudo systemctl stop ModemManager
    fi
}

restore_modemmanager() {
    if [[ "${MODEMMANAGER_WAS_ACTIVE}" == "true" ]]; then
        log_info "Restoring ModemManager service..."
        run_cmd sudo systemctl start ModemManager || true
        MODEMMANAGER_WAS_ACTIVE="false"
    fi
}

trap restore_modemmanager EXIT

ensure_mtkclient_ready() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        return 0
    fi
    if [[ ! -x "$(mtk_python)" || ! -f "$(mtk_script)" ]]; then
        log_error "mtkclient not found at ${MTK_DIR}. Run: sudo $0 --install"
        exit 1
    fi
}

find_magisk_apk() {
    if [[ -n "${MAGISK_APK}" && -f "${MAGISK_APK}" ]]; then
        printf '%s' "${MAGISK_APK}"
        return 0
    fi
    local latest=""
    latest="$(find "${WORK_DIR}" -maxdepth 1 -type f -name 'Magisk*.apk' 2>/dev/null | sort -V | tail -n 1 || true)"
    printf '%s' "${latest}"
}

download_latest_magisk_apk() {
    local target_dir="$1"
    run_cmd mkdir -p "${target_dir}"

    if [[ "${DRY_RUN}" == "true" ]]; then
        log_info "[DRY-RUN] Would query GitHub API for latest topjohnwu/Magisk APK and save to ${target_dir}/"
        return 0
    fi

    log_info "Fetching latest official Magisk release metadata from GitHub..."
    local apk_url apk_name dest
    apk_url="$(curl -fsSL https://api.github.com/repos/topjohnwu/Magisk/releases/latest \
        | grep -oE 'https://github\.com/topjohnwu/Magisk/releases/download/[^"]+/Magisk[^"]+\.apk' \
        | head -n 1 || true)"

    if [[ -z "${apk_url}" ]]; then
        log_error "Failed to resolve latest Magisk APK URL from GitHub API."
        exit 1
    fi

    apk_name="$(basename "${apk_url}")"
    dest="${target_dir}/${apk_name}"
    if [[ -f "${dest}" ]]; then
        log_success "Magisk APK already present: ${dest}"
    else
        log_info "Downloading ${apk_name}..."
        curl -fSL -o "${dest}" "${apk_url}"
        log_success "Downloaded ${dest}"
    fi
}

do_status() {
    printf '%b=== MediaTek Android Root Toolkit Status ===%b\n' "${CYAN}" "${NC}"
    printf 'Host Arch   : %s\n' "$(uname -m)"
    printf 'Work Dir    : %s\n' "${WORK_DIR}"
    printf 'mtkclient   : %s\n' "${MTK_DIR}"
    printf 'Target Slot : _%s\n' "${SLOT}"

    echo ""
    printf '%b--- Host Tools ---%b\n' "${CYAN}" "${NC}"
    for bin in adb fastboot lsusb git python3 unzip curl; do
        if command -v "${bin}" >/dev/null 2>&1; then
            printf '  [OK]      %s (%s)\n' "${bin}" "$(command -v "${bin}")"
        else
            printf '  [MISSING] %s\n' "${bin}"
        fi
    done

    if [[ -x "$(mtk_python)" && -f "$(mtk_script)" ]]; then
        printf '  [OK]      mtkclient venv (%s)\n' "$(mtk_python)"
    else
        printf '  [MISSING] mtkclient venv (%s)\n' "${MTK_DIR}"
    fi

    if [[ -f /etc/udev/rules.d/52-mtk.rules ]]; then
        printf '  [OK]      /etc/udev/rules.d/52-mtk.rules\n'
    else
        printf '  [MISSING] /etc/udev/rules.d/52-mtk.rules\n'
    fi

    if command -v systemctl >/dev/null 2>&1; then
        printf '  [INFO]    ModemManager: %s\n' "$(systemctl is-active ModemManager 2>/dev/null || echo inactive)"
    fi

    local apk
    apk="$(find_magisk_apk)"
    if [[ -n "${apk}" ]]; then
        printf '  [OK]      Magisk APK: %s\n' "${apk}"
    else
        printf '  [MISSING] Magisk APK in %s\n' "${WORK_DIR}"
    fi

    echo ""
    printf '%b--- USB Devices (MediaTek / Lenovo / Android) ---%b\n' "${CYAN}" "${NC}"
    if command -v lsusb >/dev/null 2>&1; then
        lsusb | grep -iE '0e8d:|17ef:|18d1:|MediaTek|Lenovo|Android|Fastboot' || echo "  (none detected)"
    fi

    echo ""
    printf '%b--- ADB Device Inspection ---%b\n' "${CYAN}" "${NC}"
    if command -v adb >/dev/null 2>&1; then
        adb devices -l | tail -n +2 | sed '/^$/d' || true
        if adb get-state >/dev/null 2>&1; then
            printf '  Model           : %s\n' "$(adb shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
            printf '  Build ID        : %s\n' "$(adb shell getprop ro.build.display.id 2>/dev/null | tr -d '\r')"
            printf '  Android / Patch : %s (%s)\n' \
                "$(adb shell getprop ro.build.version.release 2>/dev/null | tr -d '\r')" \
                "$(adb shell getprop ro.build.version.security_patch 2>/dev/null | tr -d '\r')"
            printf '  Hardware / SoC  : %s / %s\n' \
                "$(adb shell getprop ro.hardware 2>/dev/null | tr -d '\r')" \
                "$(adb shell getprop ro.board.platform 2>/dev/null | tr -d '\r')"
            printf '  Active Slot     : %s\n' "$(adb shell getprop ro.boot.slot_suffix 2>/dev/null | tr -d '\r')"
            printf '  Verified Boot   : %s (device_state=%s, flash.locked=%s)\n' \
                "$(adb shell getprop ro.boot.verifiedbootstate 2>/dev/null | tr -d '\r')" \
                "$(adb shell getprop ro.boot.vbmeta.device_state 2>/dev/null | tr -d '\r')" \
                "$(adb shell getprop ro.boot.flash.locked 2>/dev/null | tr -d '\r')"
            printf '  OEM Unlock Flag : %s\n' "$(adb shell getprop sys.oem_unlock_allowed 2>/dev/null | tr -d '\r')"
        fi
    else
        echo "  adb not installed."
    fi

    echo ""
    printf '%b--- Backups & Patched Images (%s) ---%b\n' "${CYAN}" "${WORK_DIR}" "${NC}"
    if [[ -d "${WORK_DIR}/backup" ]]; then
        ls -lh "${WORK_DIR}/backup"
    else
        echo "  No backup directory yet."
    fi
    if [[ -d "${WORK_DIR}/patch_work" ]]; then
        ls -lh "${WORK_DIR}/patch_work"/new-boot.img "${WORK_DIR}/patch_work"/vbmeta_*_disabled.img 2>/dev/null || true
    fi
}

do_install() {
    require_root_if_needed

    local real_user="${SUDO_USER:-$(id -un)}"
    local real_home
    real_home="$(resolve_real_user_home)"
    if [[ "${WORK_DIR}" == "${HOME}/mtk_root" && "${real_home}" != "${HOME}" ]]; then
        WORK_DIR="${real_home}/mtk_root"
    fi
    if [[ "${MTK_DIR}" == "${HOME}/mtkclient" && "${real_home}" != "${HOME}" ]]; then
        MTK_DIR="${real_home}/mtkclient"
    fi

    log_info "Installing APT packages (adb, fastboot, python3-venv, libusb, build tools)..."
    run_cmd apt-get update -qq
    run_cmd apt-get install -y adb fastboot python3-venv python3-dev libusb-1.0-0-dev usbutils git unzip curl

    if [[ ! -d "${MTK_DIR}/.git" ]]; then
        log_info "Cloning bkerler/mtkclient into ${MTK_DIR}..."
        run_cmd git clone --depth 1 https://github.com/bkerler/mtkclient.git "${MTK_DIR}"
    else
        log_info "mtkclient repo already exists at ${MTK_DIR}."
    fi

    log_info "Installing MediaTek & EDL udev rules..."
    if [[ -f "${MTK_DIR}/Setup/Linux/51-edl.rules" && -f "${MTK_DIR}/Setup/Linux/52-mtk.rules" ]]; then
        run_cmd cp "${MTK_DIR}/Setup/Linux/51-edl.rules" "${MTK_DIR}/Setup/Linux/52-mtk.rules" /etc/udev/rules.d/
        run_cmd udevadm control -R
        run_cmd udevadm trigger
    elif [[ "${DRY_RUN}" != "true" ]]; then
        log_warn "udev rule files not found under ${MTK_DIR}/Setup/Linux/; check repository layout."
    fi

    if [[ -n "${real_user}" && "${real_user}" != "root" ]]; then
        run_cmd usermod -aG plugdev,dialout "${real_user}" || true
    fi

    log_info "Creating mtkclient CLI Python virtualenv (skipping heavy PySide6 GUI on RPi)..."
    run_cmd python3 -m venv "${MTK_DIR}/.venv"
    run_cmd "${MTK_DIR}/.venv/bin/pip" install --upgrade pip wheel setuptools pyusb pycryptodome pycryptodomex colorama pyserial

    run_cmd mkdir -p "${WORK_DIR}/backup" "${WORK_DIR}/patch_work"
    download_latest_magisk_apk "${WORK_DIR}"

    if [[ -n "${real_user}" && "${real_user}" != "root" ]]; then
        run_cmd chown -R "${real_user}:${real_user}" "${MTK_DIR}" "${WORK_DIR}"
    fi

    log_success "Installation complete! Next: run '$0 --backup' and connect tablet in BROM mode."
}

do_backup() {
    ensure_mtkclient_ready
    local backup_dir="${WORK_DIR}/backup"
    run_cmd mkdir -p "${backup_dir}"

    local parts files
    parts="boot_${SLOT},init_boot_${SLOT},vendor_boot_${SLOT},vbmeta_${SLOT},vbmeta_system_${SLOT},vbmeta_vendor_${SLOT},seccfg,nvram,nvdata,proinfo"
    files="${backup_dir}/boot_${SLOT}.img,${backup_dir}/init_boot_${SLOT}.img,${backup_dir}/vendor_boot_${SLOT}.img,${backup_dir}/vbmeta_${SLOT}.img,${backup_dir}/vbmeta_system_${SLOT}.img,${backup_dir}/vbmeta_vendor_${SLOT}.img,${backup_dir}/seccfg.img,${backup_dir}/nvram.img,${backup_dir}/nvdata.img,${backup_dir}/proinfo.img"

    stop_modemmanager_temporarily

    log_info "Starting mtkclient BROM partition backup into ${backup_dir}/"
    log_info "On the tablet: unplug USB -> power off completely -> hold Vol+ & Vol- -> plug USB back in."

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '%b[DRY-RUN]%b (cd %q && %q -u %q r %q %q --write_preloader_to_file)\n' \
            "${YELLOW}" "${NC}" "${backup_dir}" "$(mtk_python)" "$(mtk_script)" "${parts}" "${files}"
        return 0
    fi

    (
        cd "${backup_dir}"
        "$(mtk_python)" -u "$(mtk_script)" r "${parts}" "${files}" --write_preloader_to_file
    )
    log_success "All stock partitions dumped safely to ${backup_dir}/"
}

detect_magisk_arch_dir() {
    case "$(uname -m)" in
        aarch64|arm64) printf '%s' "arm64-v8a" ;;
        x86_64|amd64)  printf '%s' "x86_64" ;;
        armv7l|armhf)  printf '%s' "armeabi-v7a" ;;
        i686|i386)     printf '%s' "x86" ;;
        *)
            log_error "Unsupported host architecture for native magiskboot: $(uname -m)"
            exit 1
            ;;
    esac
}

do_patch() {
    local backup_dir="${WORK_DIR}/backup"
    local extract_dir="${WORK_DIR}/magisk_extract"
    local patch_dir="${WORK_DIR}/patch_work"
    local host_abi
    host_abi="$(detect_magisk_arch_dir)"

    local apk
    apk="$(find_magisk_apk)"
    if [[ -z "${apk}" ]]; then
        download_latest_magisk_apk "${WORK_DIR}"
        apk="$(find_magisk_apk)"
    fi

    if [[ "${DRY_RUN}" == "true" ]]; then
        log_info "[DRY-RUN] Would extract ${apk:-Magisk.apk} (${host_abi}), detect ramdisk in boot_${SLOT}.img vs init_boot_${SLOT}.img, run boot_patch.sh, and generate vbmeta_${SLOT}_disabled.img"
        return 0
    fi

    if [[ ! -f "${backup_dir}/boot_${SLOT}.img" ]]; then
        log_error "Stock backup ${backup_dir}/boot_${SLOT}.img not found. Run '$0 --backup' first."
        exit 1
    fi

    rm -rf "${extract_dir}" "${patch_dir}"
    mkdir -p "${extract_dir}" "${patch_dir}"

    log_info "Extracting Magisk binaries (${host_abi}) from $(basename "${apk}")..."
    unzip -qo "${apk}" -d "${extract_dir}"

    # Host tool (magiskboot) matches host CPU; target binaries for Android device are arm64-v8a
    local target_abi="arm64-v8a"
    cp "${extract_dir}/assets/boot_patch.sh" "${extract_dir}/assets/util_functions.sh" "${patch_dir}/"
    cp "${extract_dir}/lib/${host_abi}/libmagiskboot.so" "${patch_dir}/magiskboot"
    cp "${extract_dir}/lib/${target_abi}/libmagiskinit.so" "${patch_dir}/magiskinit"
    cp "${extract_dir}/lib/${target_abi}/libmagisk.so" "${patch_dir}/magisk"
    cp "${extract_dir}/lib/${target_abi}/libinit-ld.so" "${patch_dir}/init-ld"
    chmod +x "${patch_dir}/magiskboot" "${patch_dir}/magiskinit" "${patch_dir}/magisk" "${patch_dir}/init-ld" "${patch_dir}/boot_patch.sh"

    # Auto-detect whether ramdisk lives in init_boot_<slot> or boot_<slot>
    local target_part="boot_${SLOT}"
    local target_img="${backup_dir}/boot_${SLOT}.img"
    local inspect_tmp="${patch_dir}/_inspect"
    mkdir -p "${inspect_tmp}"

    if [[ -f "${backup_dir}/init_boot_${SLOT}.img" ]]; then
        local init_out
        init_out="$(cd "${inspect_tmp}" && "${patch_dir}/magiskboot" unpack -h "${backup_dir}/init_boot_${SLOT}.img" 2>&1 || true)"
        rm -rf "${inspect_tmp:?}"/*
        if grep -qE 'RAMDISK_SZ[[:space:]]+\[[1-9]' <<< "${init_out}"; then
            target_part="init_boot_${SLOT}"
            target_img="${backup_dir}/init_boot_${SLOT}.img"
            log_info "Detected non-empty ramdisk inside ${target_part}.img (Android 13+ GKI layout)."
        fi
    fi

    if [[ "${target_part}" == "boot_${SLOT}" ]]; then
        local boot_out
        boot_out="$(cd "${inspect_tmp}" && "${patch_dir}/magiskboot" unpack -h "${backup_dir}/boot_${SLOT}.img" 2>&1 || true)"
        rm -rf "${inspect_tmp:?}"/*
        if ! grep -qE 'RAMDISK_SZ[[:space:]]+\[[1-9]' <<< "${boot_out}"; then
            log_error "Neither init_boot_${SLOT}.img nor boot_${SLOT}.img contains a valid ramdisk!"
            exit 1
        fi
        log_info "Detected ramdisk inside ${target_part}.img (classic header v2/v3 layout)."
    fi
    rmdir "${inspect_tmp}"

    printf '%s\n' "${target_part}" > "${patch_dir}/target_partition.txt"

    log_info "Patching ${target_img} with Magisk (KEEPVERITY=${KEEP_VERITY}, KEEPFORCEENCRYPT=${KEEP_FORCEENCRYPT}, PREINITDEVICE=${PREINIT_DEVICE})..."
    (
        cd "${patch_dir}"
        BOOTMODE=false \
        KEEPVERITY="${KEEP_VERITY}" \
        KEEPFORCEENCRYPT="${KEEP_FORCEENCRYPT}" \
        PATCHVBMETAFLAG=false \
        RECOVERYMODE=false \
        LEGACYSAR=false \
        PREINITDEVICE="${PREINIT_DEVICE}" \
        bash ./boot_patch.sh "${target_img}"
    )

    if [[ ! -f "${patch_dir}/new-boot.img" ]]; then
        log_error "Magisk patching failed: ${patch_dir}/new-boot.img was not created."
        exit 1
    fi

    local orig_sz new_sz
    orig_sz="$(stat -c %s "${target_img}")"
    new_sz="$(stat -c %s "${patch_dir}/new-boot.img")"
    log_success "Patched ${target_part} -> ${patch_dir}/new-boot.img (${new_sz} bytes, stock=${orig_sz} bytes)"

    # Also prepare AVB-disabled vbmeta_<slot> (sets flags at offset 0x7b to 0x03 = HASHTREE_DISABLED|VERIFICATION_DISABLED)
    if [[ -f "${backup_dir}/vbmeta_${SLOT}.img" ]]; then
        local vb_src="${backup_dir}/vbmeta_${SLOT}.img"
        local vb_dst="${patch_dir}/vbmeta_${SLOT}_disabled.img"
        if head -c 4 "${vb_src}" | grep -q '^AVB0$'; then
            cp "${vb_src}" "${vb_dst}"
            printf '\x03' | dd of="${vb_dst}" bs=1 seek=123 count=1 conv=notrunc status=none
            log_success "Prepared AVB-disabled vbmeta: ${vb_dst} (offset 0x7b -> 0x03)"
        else
            log_warn "${vb_src} does not start with AVB0 magic; skipped vbmeta_disabled generation."
        fi
    fi
}

confirm_destructive() {
    local prompt="$1"
    if [[ "${AUTO_YES}" == "true" || "${DRY_RUN}" == "true" ]]; then
        return 0
    fi
    printf '%b[WARNING]%b %s\n' "${YELLOW}" "${NC}" "${prompt}"
    read -r -p "Type YES to continue: " answer
    if [[ "${answer}" != "YES" ]]; then
        log_error "Aborted by user."
        exit 1
    fi
}

do_unlock_and_flash() {
    ensure_mtkclient_ready
    local backup_dir="${WORK_DIR}/backup"
    local patch_dir="${WORK_DIR}/patch_work"
    local patched_img="${patch_dir}/new-boot.img"
    local target_part="boot_${SLOT}"

    if [[ -f "${patch_dir}/target_partition.txt" ]]; then
        target_part="$(tr -d '[:space:]' < "${patch_dir}/target_partition.txt")"
    fi

    if [[ "${DRY_RUN}" != "true" ]]; then
        if [[ ! -f "${patched_img}" ]]; then
            log_error "Patched image not found at ${patched_img}. Run '$0 --patch' first."
            exit 1
        fi
        if [[ ! -f "${backup_dir}/seccfg.img" ]]; then
            log_error "Safety check failed: ${backup_dir}/seccfg.img missing. Run '$0 --backup' first."
            exit 1
        fi
    fi

    local wipe_note="format metadata/userdata/md_udc (FACTORY RESET — WIPES ALL DATA)"
    if [[ "${SKIP_WIPE}" == "true" ]]; then
        wipe_note="SKIP wipe (--skip-wipe set)"
    fi
    confirm_destructive "This will unlock bootloader (seccfg), ${wipe_note}, flash ${target_part} with ${patched_img}, and reset the tablet."

    stop_modemmanager_temporarily

    local w_parts="${target_part}"
    local w_files="${patched_img}"
    if [[ "${DISABLE_VBMETA}" == "true" ]]; then
        local vb_disabled="${patch_dir}/vbmeta_${SLOT}_disabled.img"
        if [[ "${DRY_RUN}" != "true" && ! -f "${vb_disabled}" ]]; then
            log_error "AVB-disabled vbmeta not found at ${vb_disabled}. Run '$0 --patch' first."
            exit 1
        fi
        w_parts="${w_parts},vbmeta_${SLOT}"
        w_files="${w_files},${vb_disabled}"
    fi

    log_info "Step 1/4: Unlocking bootloader (mtk da seccfg unlock)..."
    run_cmd "$(mtk_python)" -u "$(mtk_script)" da seccfg unlock

    if [[ "${SKIP_WIPE}" != "true" ]]; then
        log_info "Step 2/4: Formatting metadata, userdata, and md_udc..."
        run_cmd "$(mtk_python)" -u "$(mtk_script)" e metadata,userdata,md_udc
    else
        log_warn "Step 2/4: Skipping userdata/metadata wipe (--skip-wipe)."
    fi

    log_info "Step 3/4: Flashing ${w_parts}..."
    run_cmd "$(mtk_python)" -u "$(mtk_script)" w "${w_parts}" "${w_files}"

    log_info "Step 4/4: Sending MediaTek reset command..."
    run_cmd "$(mtk_python)" -u "$(mtk_script)" reset

    log_success "Unlock & flash complete! Unplug USB, power on the tablet, finish setup, enable USB debugging, then run '$0 --install-magisk-app'."
}

do_flash_vbmeta_disabled() {
    ensure_mtkclient_ready
    local vb_disabled="${WORK_DIR}/patch_work/vbmeta_${SLOT}_disabled.img"
    if [[ "${DRY_RUN}" != "true" && ! -f "${vb_disabled}" ]]; then
        log_error "AVB-disabled vbmeta not found at ${vb_disabled}. Run '$0 --patch' first."
        exit 1
    fi

    confirm_destructive "This will flash AVB-disabled vbmeta_${SLOT} (${vb_disabled}) and reset the tablet."
    stop_modemmanager_temporarily

    log_info "Flashing vbmeta_${SLOT} with ${vb_disabled}..."
    run_cmd "$(mtk_python)" -u "$(mtk_script)" w "vbmeta_${SLOT}" "${vb_disabled}"
    run_cmd "$(mtk_python)" -u "$(mtk_script)" reset
    log_success "Flashed AVB-disabled vbmeta_${SLOT}. Unplug USB and power on the tablet."
}

do_restore_stock() {
    ensure_mtkclient_ready
    local backup_dir="${WORK_DIR}/backup"
    local boot_orig="${backup_dir}/boot_${SLOT}.img"
    local vb_orig="${backup_dir}/vbmeta_${SLOT}.img"

    if [[ "${DRY_RUN}" != "true" && ( ! -f "${boot_orig}" || ! -f "${vb_orig}" ) ]]; then
        log_error "Stock backups missing in ${backup_dir}/ (need boot_${SLOT}.img and vbmeta_${SLOT}.img)."
        exit 1
    fi

    confirm_destructive "This will restore stock boot_${SLOT} and vbmeta_${SLOT} from ${backup_dir}/ and reset the tablet."
    stop_modemmanager_temporarily

    log_info "Restoring stock boot_${SLOT} and vbmeta_${SLOT}..."
    run_cmd "$(mtk_python)" -u "$(mtk_script)" w "boot_${SLOT},vbmeta_${SLOT}" "${boot_orig},${vb_orig}"
    run_cmd "$(mtk_python)" -u "$(mtk_script)" reset
    log_success "Stock boot_${SLOT} and vbmeta_${SLOT} restored."
}

do_install_magisk_app() {
    local apk
    apk="$(find_magisk_apk)"
    if [[ -z "${apk}" ]]; then
        download_latest_magisk_apk "${WORK_DIR}"
        apk="$(find_magisk_apk)"
    fi

    if [[ "${DRY_RUN}" == "true" ]]; then
        log_info "[DRY-RUN] Would run: adb install -r ${apk:-Magisk.apk} && adb shell su -c id"
        return 0
    fi

    if ! adb get-state >/dev/null 2>&1; then
        log_error "No authorized ADB device detected. Boot Android, enable USB debugging, and authorize this host."
        exit 1
    fi

    log_info "Installing $(basename "${apk}") onto tablet via ADB..."
    adb install -r "${apk}"
    log_success "Magisk APK installed."

    log_info "Testing su access (tap Grant on the tablet if Magisk prompts)..."
    if adb shell 'if command -v su >/dev/null 2>&1; then su -c id; elif [ -x /debug_ramdisk/su ]; then /debug_ramdisk/su -c id; else exit 1; fi'; then
        log_success "Root verified!"
    else
        log_warn "su did not succeed yet — open the Magisk app once on the tablet to finish environment setup and grant shell root, then re-run."
    fi
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --status)                ACTION="status"; shift ;;
        --install)               ACTION="install"; shift ;;
        --backup)                ACTION="backup"; shift ;;
        --patch)                 ACTION="patch"; shift ;;
        --unlock-and-flash)      ACTION="unlock-and-flash"; shift ;;
        --flash-vbmeta-disabled) ACTION="flash-vbmeta-disabled"; shift ;;
        --restore-stock)         ACTION="restore-stock"; shift ;;
        --install-magisk-app)    ACTION="install-magisk-app"; shift ;;
        --slot)                  SLOT="${2:-}"; shift 2 ;;
        --work-dir)              WORK_DIR="${2:-}"; shift 2 ;;
        --mtk-dir)               MTK_DIR="${2:-}"; shift 2 ;;
        --magisk-apk)            MAGISK_APK="${2:-}"; shift 2 ;;
        --preinit-device)        PREINIT_DEVICE="${2:-}"; shift 2 ;;
        --disable-vbmeta)        DISABLE_VBMETA="true"; shift ;;
        --skip-wipe)             SKIP_WIPE="true"; shift ;;
        --yes)                   AUTO_YES="true"; shift ;;
        --dry-run)               DRY_RUN="true"; shift ;;
        -h|--help)               usage; exit 0 ;;
        *)
            log_error "Unknown option: $1"
            usage
            exit 1
            ;;
    esac
done

case "${SLOT}" in
    a|b) ;;
    *)
        log_error "Invalid --slot '${SLOT}' (expected 'a' or 'b')."
        exit 1
        ;;
esac

case "${ACTION}" in
    status)                do_status ;;
    install)               do_install ;;
    backup)                do_backup ;;
    patch)                 do_patch ;;
    unlock-and-flash)      do_unlock_and_flash ;;
    flash-vbmeta-disabled) do_flash_vbmeta_disabled ;;
    restore-stock)         do_restore_stock ;;
    install-magisk-app)    do_install_magisk_app ;;
esac
