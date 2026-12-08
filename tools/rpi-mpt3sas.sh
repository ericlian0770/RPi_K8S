#!/usr/bin/env bash
# ==============================================================================
# Raspberry Pi 5 / Linux Broadcom/LSI SAS HBA (mpt3sas) + Dependencies Installer
# Builds & installs mpt3sas, scsi_transport_sas, raid_class (and irq_poll_compat
# when CONFIG_IRQ_POLL is unset in stock Raspberry Pi OS kernels), loads st/sg,
# persists boot modules, and optionally enables RPi 5 PCIe in config.txt.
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

KVER="$(uname -r)"
KMAJOR_MINOR="$(printf '%s' "${KVER}" | sed -E 's/^([0-9]+\.[0-9]+).*/\1/')"
KBUILD_DIR="/lib/modules/${KVER}/build"
EXTRA_DIR="/lib/modules/${KVER}/updates/mpt3sas"
RPI_LINUX_REPO="${RPI_LINUX_REPO:-https://github.com/raspberrypi/linux.git}"
RPI_LINUX_BRANCH="${RPI_LINUX_BRANCH:-rpi-${KMAJOR_MINOR}.y}"

ACTION="install"
ENABLE_PCIE="false"
PCIE_GEN3="false"
ALLOW_BOOT_AUTOLOAD="false"
FORCE_REBUILD="false"
DRY_RUN="false"

log_info()    { printf '%b[INFO]%b  %s\n' "${CYAN}" "${NC}" "$*"; }
log_warn()    { printf '%b[WARN]%b  %s\n' "${YELLOW}" "${NC}" "$*" >&2; }
log_error()   { printf '%b[ERROR]%b %s\n' "${RED}" "${NC}" "$*" >&2; }
log_success() { printf '%b[OK]%b    %s\n' "${GREEN}" "${NC}" "$*"; }

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Install kernel headers, build dependencies, and Broadcom/LSI SAS HBA driver (mpt3sas)
plus SCSI tape dependencies (raid_class, scsi_transport_sas, st, sg) on Raspberry Pi.

By default, mpt3sas is BLACKLISTED from early boot auto-loading (prevents RPi PCIe boot
hangs with SAS2008/SAS3008 HBAs) while remaining loadable on demand via '--load'.

Actions:
  --install         Install headers/deps, build mpt3sas modules, blacklist boot autoload (default)
  --load            Load mpt3sas (with poll_queues=0 msix_disable=1), st, sg on demand & probe tape
  --unload          Safely unload mpt3sas module before reboot/poweroff
  --disable-boot    Prevent mpt3sas from loading at boot (blacklist mpt3sas + remove modules-load)
  --deps-only       Install kernel headers & module build dependencies only
  --status          Check mpt3sas/st/sg modules, boot blacklist, PCIe SAS devices & /dev/nst* (no sudo)

Options:
  --force-rebuild   Rebuild and install patched mpt3sas even if an existing module is present
  --autoload        Opt-in: allow mpt3sas to load automatically at boot (not recommended on RPi CM4/Pi 5)
  --enable-pcie     Enable external PCIe slot (dtparam=pciex1) in /boot/firmware/config.txt
  --pcie-gen3       Also set dtparam=pciex1_gen=3 (use with --enable-pcie on RPi 5)
  --branch <NAME>   Override raspberrypi/linux git branch (default: ${RPI_LINUX_BRANCH})
  --dry-run         Print planned commands without modifying the system
  -h, --help        Show this help message

Examples:
  sudo $0 --install --enable-pcie      # Build mpt3sas, keep boot safe (no auto-load at boot)
  sudo $0 --disable-boot               # Ensure mpt3sas will NOT load during boot
  sudo $0 --load                       # Manually load mpt3sas + st + sg AFTER boot & test LTO drive
  sudo $0 --unload                     # Unload mpt3sas cleanly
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

install_dependencies() {
    log_info "Installing kernel headers (${KVER}) and module build + SCSI dependencies..."
    run_cmd "${SUDO[@]}" apt-get update

    local header_pkg="linux-headers-${KVER}"
    if ! apt-cache show "${header_pkg}" >/dev/null 2>&1; then
        if apt-cache show linux-headers-rpi-2712 >/dev/null 2>&1; then
            header_pkg="linux-headers-rpi-2712"
        elif apt-cache show linux-headers-rpi-v8 >/dev/null 2>&1; then
            header_pkg="linux-headers-rpi-v8"
        else
            header_pkg="raspberrypi-kernel-headers"
        fi
    fi

    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        "${header_pkg}" \
        build-essential \
        git \
        bc \
        bison \
        flex \
        libssl-dev \
        libelf-dev \
        libncurses-dev \
        dwarves \
        kmod \
        dkms \
        pciutils \
        lsscsi \
        sg3-utils \
        mt-st

    log_success "Kernel headers (${header_pkg}) and build/SCSI dependencies installed."
}

write_irq_poll_compat() {
    local out_dir="$1"
    cat <<'EOF' > "${out_dir}/irq_poll_compat.c"
// SPDX-License-Identifier: GPL-2.0
/*
 * Minimal out-of-tree irq_poll compatibility module for kernels compiled
 * without CONFIG_IRQ_POLL (e.g. stock Raspberry Pi OS 6.18 rpi-2712).
 * Uses per-CPU tasklets (softirq BH context) to mirror IRQ_POLL_SOFTIRQ.
 */
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/interrupt.h>
#include <linux/irq_poll.h>
#include <linux/delay.h>
#include <linux/percpu.h>
#include <linux/list.h>

static DEFINE_PER_CPU(struct list_head, compat_iop_list);
static DEFINE_PER_CPU(struct tasklet_struct, compat_iop_tasklet);

static void compat_iop_tasklet_fn(unsigned long data)
{
	struct list_head *list = this_cpu_ptr(&compat_iop_list);
	int budget = 256;
	unsigned long flags;

	local_irq_save(flags);
	while (!list_empty(list)) {
		struct irq_poll *iop;
		int work;

		if (budget <= 0) {
			tasklet_schedule(this_cpu_ptr(&compat_iop_tasklet));
			break;
		}

		iop = list_entry(list->next, struct irq_poll, list);
		local_irq_restore(flags);

		work = iop->poll(iop, iop->weight);
		budget -= work;

		local_irq_save(flags);
		if (work >= iop->weight && test_bit(IRQ_POLL_F_SCHED, &iop->state)) {
			if (!list_empty(&iop->list))
				list_move_tail(&iop->list, list);
		}
	}
	local_irq_restore(flags);
}

void irq_poll_sched(struct irq_poll *iop)
{
	unsigned long flags;

	if (test_bit(IRQ_POLL_F_DISABLE, &iop->state))
		return;
	if (test_and_set_bit(IRQ_POLL_F_SCHED, &iop->state))
		return;

	local_irq_save(flags);
	list_add_tail(&iop->list, this_cpu_ptr(&compat_iop_list));
	tasklet_schedule(this_cpu_ptr(&compat_iop_tasklet));
	local_irq_restore(flags);
}
EXPORT_SYMBOL(irq_poll_sched);

static void compat_irq_poll_complete_locked(struct irq_poll *iop)
{
	list_del_init(&iop->list);
	smp_mb__before_atomic();
	clear_bit_unlock(IRQ_POLL_F_SCHED, &iop->state);
}

void irq_poll_complete(struct irq_poll *iop)
{
	unsigned long flags;

	local_irq_save(flags);
	compat_irq_poll_complete_locked(iop);
	local_irq_restore(flags);
}
EXPORT_SYMBOL(irq_poll_complete);

void irq_poll_disable(struct irq_poll *iop)
{
	set_bit(IRQ_POLL_F_DISABLE, &iop->state);
	while (test_and_set_bit(IRQ_POLL_F_SCHED, &iop->state))
		msleep(1);
}
EXPORT_SYMBOL(irq_poll_disable);

void irq_poll_enable(struct irq_poll *iop)
{
	BUG_ON(!test_bit(IRQ_POLL_F_DISABLE, &iop->state));
	smp_mb__before_atomic();
	clear_bit_unlock(IRQ_POLL_F_SCHED, &iop->state);
	clear_bit_unlock(IRQ_POLL_F_DISABLE, &iop->state);
}
EXPORT_SYMBOL(irq_poll_enable);

void irq_poll_init(struct irq_poll *iop, int weight, irq_poll_fn *poll_fn)
{
	memset(iop, 0, sizeof(*iop));
	INIT_LIST_HEAD(&iop->list);
	iop->weight = weight;
	iop->poll = poll_fn;
}
EXPORT_SYMBOL(irq_poll_init);

static int __init irq_poll_compat_init(void)
{
	int cpu;

	for_each_possible_cpu(cpu) {
		INIT_LIST_HEAD(per_cpu_ptr(&compat_iop_list, cpu));
		tasklet_init(per_cpu_ptr(&compat_iop_tasklet, cpu),
			     compat_iop_tasklet_fn, 0);
	}
	pr_info("irq_poll_compat: loaded tasklet-backed irq_poll shim for mpt3sas\n");
	return 0;
}

static void __exit irq_poll_compat_exit(void)
{
	int cpu;

	for_each_possible_cpu(cpu)
		tasklet_kill(per_cpu_ptr(&compat_iop_tasklet, cpu));
}

module_init(irq_poll_compat_init);
module_exit(irq_poll_compat_exit);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Out-of-tree irq_poll compatibility module for mpt3sas on Raspberry Pi OS");
EOF

    cat <<'EOF' > "${out_dir}/Makefile"
obj-m += irq_poll_compat.o
EOF
}

build_and_install_mpt3sas() {
    if [[ "${FORCE_REBUILD}" != "true" ]] && /sbin/modinfo mpt3sas >/dev/null 2>&1; then
        log_success "Kernel module 'mpt3sas' is already installed: $(/sbin/modinfo -n mpt3sas)"
        log_info "Use --force-rebuild to recompile with the ARM64 32-bit MMIO writel patch."
        return 0
    fi

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Sparse-clone %s (%s), build raid_class + scsi_transport_sas (+ irq_poll_compat if needed) + mpt3sas, install to %s, depmod -a\n' \
            "${RPI_LINUX_REPO}" "${RPI_LINUX_BRANCH}" "${EXTRA_DIR}"
        return 0
    fi

    if [[ ! -d "${KBUILD_DIR}" ]]; then
        log_error "Kernel build directory ${KBUILD_DIR} not found. Ensure linux-headers-${KVER} is installed."
        exit 1
    fi

    local work_dir
    work_dir="$(mktemp -d)"
    trap 'rm -rf "${work_dir:-}"' EXIT RETURN

    log_info "Sparse-cloning ${RPI_LINUX_REPO} (branch ${RPI_LINUX_BRANCH})..."
    git clone --depth 1 --filter=blob:none --sparse -b "${RPI_LINUX_BRANCH}" "${RPI_LINUX_REPO}" "${work_dir}/linux"
    (
        cd "${work_dir}/linux"
        git sparse-checkout set --no-cone \
            /drivers/scsi/mpt3sas/ \
            /drivers/scsi/raid_class.c \
            /drivers/scsi/scsi_transport_sas.c \
            '/drivers/scsi/*.h'
    )

    local extra_symvers=""
    local built_modules=()

    # 1. Build irq_poll_compat if running kernel lacks CONFIG_IRQ_POLL
    if ! grep -qw 'irq_poll_init' "${KBUILD_DIR}/Module.symvers" 2>/dev/null; then
        log_info "Kernel ${KVER} lacks CONFIG_IRQ_POLL; building irq_poll_compat.ko..."
        mkdir -p "${work_dir}/irq_poll_compat"
        write_irq_poll_compat "${work_dir}/irq_poll_compat"
        make -C "${KBUILD_DIR}" M="${work_dir}/irq_poll_compat" -j"$(nproc)" modules
        extra_symvers="${work_dir}/irq_poll_compat/Module.symvers"
        built_modules+=("${work_dir}/irq_poll_compat/irq_poll_compat.ko")
    fi

    # 2. Build raid_class.ko and scsi_transport_sas.ko if missing or force-rebuilding
    mkdir -p "${work_dir}/scsi_deps"
    cp "${work_dir}/linux/drivers/scsi/"*.h "${work_dir}/scsi_deps/" 2>/dev/null || true
    local dep_objs=""
    if [[ "${FORCE_REBUILD}" == "true" ]] || ! /sbin/modinfo raid_class >/dev/null 2>&1; then
        cp "${work_dir}/linux/drivers/scsi/raid_class.c" "${work_dir}/scsi_deps/"
        dep_objs+=" raid_class.o"
        built_modules+=("${work_dir}/scsi_deps/raid_class.ko")
    fi
    if [[ "${FORCE_REBUILD}" == "true" ]] || ! /sbin/modinfo scsi_transport_sas >/dev/null 2>&1; then
        cp "${work_dir}/linux/drivers/scsi/scsi_transport_sas.c" "${work_dir}/scsi_deps/"
        dep_objs+=" scsi_transport_sas.o"
        built_modules+=("${work_dir}/scsi_deps/scsi_transport_sas.ko")
    fi

    if [[ -n "${dep_objs}" ]]; then
        log_info "Building SCSI dependency modules:${dep_objs}..."
        cat <<EOF > "${work_dir}/scsi_deps/Makefile"
ccflags-y += -DCONFIG_SCSI_SAS_ATTRS_MODULE=1 -DCONFIG_RAID_CLASS_MODULE=1
obj-m +=${dep_objs}
EOF
        make -C "${KBUILD_DIR}" M="${work_dir}/scsi_deps" KBUILD_EXTRA_SYMBOLS="${extra_symvers}" -j"$(nproc)" modules
        extra_symvers="${extra_symvers:+${extra_symvers} }${work_dir}/scsi_deps/Module.symvers"
    fi

    # 3. Build mpt3sas.ko with ARM64/BCM2711 32-bit split MMIO writel patch
    log_info "Patching mpt3sas_base.c to use 32-bit split writel (with wmb) on ARM64 and building mpt3sas.ko..."
    cp -r "${work_dir}/linux/drivers/scsi/mpt3sas" "${work_dir}/mpt3sas"
    sed -i 's/#if defined(writeq) && defined(CONFIG_64BIT)/#if defined(writeq) \&\& defined(CONFIG_64BIT) \&\& !defined(CONFIG_ARM64)/' \
        "${work_dir}/mpt3sas/mpt3sas_base.c"
    sed -i 's/\t__raw_writel((u32)(b), addr);/\twmb();\n\t__raw_writel((u32)(b), addr);/' \
        "${work_dir}/mpt3sas/mpt3sas_base.c"
    sed -i 's/^obj-\$(CONFIG_SCSI_MPT3SAS)/obj-m/' "${work_dir}/mpt3sas/Makefile"
    printf '\nccflags-y += -DCONFIG_SCSI_SAS_ATTRS_MODULE=1 -DCONFIG_RAID_CLASS_MODULE=1 -DCONFIG_SCSI_MPT3SAS_MODULE=1\n' >> "${work_dir}/mpt3sas/Makefile"
    make -C "${KBUILD_DIR}" M="${work_dir}/mpt3sas" KBUILD_EXTRA_SYMBOLS="${extra_symvers}" -j"$(nproc)" modules
    built_modules+=("${work_dir}/mpt3sas/mpt3sas.ko")

    # 4. Install built modules into /lib/modules/$(uname -r)/extra/mpt3sas
    log_info "Installing ${#built_modules[@]} kernel module(s) into ${EXTRA_DIR}..."
    "${SUDO[@]}" mkdir -p "${EXTRA_DIR}"
    for ko in "${built_modules[@]}"; do
        "${SUDO[@]}" install -m 644 "${ko}" "${EXTRA_DIR}/"
    done

    "${SUDO[@]}" /sbin/depmod -a "${KVER}"
    rm -rf "${work_dir}"
    trap - EXIT RETURN
    log_success "Installed mpt3sas and dependencies into ${EXTRA_DIR} and updated depmod."
}

configure_boot_policy() {
    log_info "Writing proven Raspberry Pi mpt3sas module options (poll_queues=0 msix_disable=0 max_msix_vectors=1)..."
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Write /etc/modprobe.d/mpt3sas.conf (options mpt3sas poll_queues=0 msix_disable=0 max_msix_vectors=1)\n'
    else
        cat <<'EOF' | "${SUDO[@]}" tee /etc/modprobe.d/mpt3sas.conf >/dev/null
# Proven Raspberry Pi PCIe options for Broadcom/LSI SAS2008/SAS3008 HBAs
options mpt3sas poll_queues=0 msix_disable=0 max_msix_vectors=1
EOF
    fi

    if [[ "${ALLOW_BOOT_AUTOLOAD}" == "true" ]]; then
        log_warn "Opt-in --autoload enabled: removing boot blacklist and enabling mpt3sas at boot."
        run_cmd "${SUDO[@]}" rm -f /etc/modprobe.d/blacklist-mpt3sas.conf
        if [[ "${DRY_RUN}" == "true" ]]; then
            printf '[DRY-RUN] Write /etc/modules-load.d/mpt3sas-ltfs.conf (mpt3sas, st, sg)\n'
        else
            cat <<'EOF' | "${SUDO[@]}" tee /etc/modules-load.d/mpt3sas-ltfs.conf >/dev/null
mpt3sas
st
sg
EOF
        fi
    else
        log_info "Disabling mpt3sas auto-load at boot (prevents PCIe boot hangs; manual 'sudo $0 --load' still works)..."
        if [[ "${DRY_RUN}" == "true" ]]; then
            printf '[DRY-RUN] Write /etc/modprobe.d/blacklist-mpt3sas.conf (blacklist mpt3sas only, no /bin/false)\n'
            printf '[DRY-RUN] Write /etc/modules-load.d/mpt3sas-ltfs.conf (st, sg only)\n'
        else
            cat <<'EOF' | "${SUDO[@]}" tee /etc/modprobe.d/blacklist-mpt3sas.conf >/dev/null
# Prevent udev from auto-loading mpt3sas during early boot on Raspberry Pi.
# Manual loading after boot ('sudo modprobe mpt3sas' or 'tools/rpi-mpt3sas.sh --load') remains allowed.
blacklist mpt3sas
EOF
            cat <<'EOF' | "${SUDO[@]}" tee /etc/modules-load.d/mpt3sas-ltfs.conf >/dev/null
# Load SCSI tape & generic drivers at boot; load mpt3sas manually after boot
st
sg
EOF
            log_success "Configured safe boot: mpt3sas will NOT load at boot (use 'sudo $0 --load' after boot)."
        fi
    fi

    if [[ "${DRY_RUN}" != "true" ]] && command -v update-initramfs >/dev/null 2>&1; then
        log_info "Updating initramfs so early boot respects mpt3sas blacklist..."
        "${SUDO[@]}" update-initramfs -u -k "${KVER}" || true
    fi
}

load_sas_on_demand() {
    log_info "Loading st, sg, and mpt3sas on demand (poll_queues=0 msix_disable=0 max_msix_vectors=1)..."
    if [[ -f /etc/modprobe.d/blacklist-mpt3sas.conf ]] && grep -q '/bin/false' /etc/modprobe.d/blacklist-mpt3sas.conf; then
        log_warn "Removing '/bin/false' line from /etc/modprobe.d/blacklist-mpt3sas.conf so manual modprobe can succeed (keeping 'blacklist mpt3sas')..."
        run_cmd "${SUDO[@]}" sed -i '/\/bin\/false/d' /etc/modprobe.d/blacklist-mpt3sas.conf
    fi
    run_cmd "${SUDO[@]}" /sbin/modprobe st
    run_cmd "${SUDO[@]}" /sbin/modprobe sg
    run_cmd "${SUDO[@]}" /sbin/modprobe mpt3sas poll_queues=0 msix_disable=0 max_msix_vectors=1
    log_success "Loaded mpt3sas, st, and sg."
    if [[ "${DRY_RUN}" != "true" ]]; then
        sleep 2
        show_status
        if [[ -e /dev/nst0 ]] && command -v mt >/dev/null 2>&1; then
            log_info "Querying /dev/nst0 tape drive status..."
            "${SUDO[@]}" mt -f /dev/nst0 status || true
        fi
    fi
}

unload_sas() {
    log_info "Unloading mpt3sas module..."
    run_cmd "${SUDO[@]}" /sbin/modprobe -r mpt3sas || true
    log_success "mpt3sas unloaded."
}

configure_pcie_config_txt() {
    if [[ "${ENABLE_PCIE}" != "true" ]]; then
        return 0
    fi
    local cfg_file=""
    if [[ -f /boot/firmware/config.txt ]]; then
        cfg_file="/boot/firmware/config.txt"
    elif [[ -f /boot/config.txt ]]; then
        cfg_file="/boot/config.txt"
    else
        log_warn "No Raspberry Pi config.txt found; skipping PCIe dtparam."
        return 0
    fi

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Ensure dtparam=pciex1%s in %s\n' "${PCIE_GEN3:+ and dtparam=pciex1_gen=3}" "${cfg_file}"
        return 0
    fi

    if ! grep -Eq '^[[:space:]]*dtparam=pciex1(=on)?([[:space:]]|$)' "${cfg_file}"; then
        printf '\n# Enable Raspberry Pi 5 PCIe slot for SAS HBA (mpt3sas)\ndtparam=pciex1\n' | "${SUDO[@]}" tee -a "${cfg_file}" >/dev/null
        log_success "Added dtparam=pciex1 to ${cfg_file} (reboot required if PCIe was previously disabled)."
    else
        log_info "dtparam=pciex1 already enabled in ${cfg_file}."
    fi

    if [[ "${PCIE_GEN3}" == "true" ]] && ! grep -Eq '^[[:space:]]*dtparam=pciex1_gen=3' "${cfg_file}"; then
        printf 'dtparam=pciex1_gen=3\n' | "${SUDO[@]}" tee -a "${cfg_file}" >/dev/null
        log_success "Added dtparam=pciex1_gen=3 to ${cfg_file}."
    fi

    # Enable 32-bit PCIe DMA window for LSI SAS2008 on CM4/Pi5 if overlay exists
    local dma_overlay="pcie-32bit-dma"
    if [[ "${KVER}" == *rpi-2712* && -f /boot/firmware/overlays/pcie-32bit-dma-pi5.dtbo ]]; then
        dma_overlay="pcie-32bit-dma-pi5"
    fi
    if [[ -f "/boot/firmware/overlays/${dma_overlay}.dtbo" ]] && ! grep -Eq "^[[:space:]]*dtoverlay=${dma_overlay}" "${cfg_file}"; then
        printf 'dtoverlay=%s\n' "${dma_overlay}" | "${SUDO[@]}" tee -a "${cfg_file}" >/dev/null
        log_success "Added dtoverlay=${dma_overlay} to ${cfg_file} (required for LSI SAS2008 DMA)."
    fi
}

show_status() {
    log_info "=== mpt3sas & SCSI Tape Driver Status (${KVER}) ==="
    for mod in mpt3sas scsi_transport_sas raid_class irq_poll_compat st sg; do
        local path loaded
        path="$(/sbin/modinfo -n "${mod}" 2>/dev/null || echo MISSING)"
        if lsmod | awk '{print $1}' | grep -qx "${mod}"; then
            loaded="LOADED"
        else
            loaded="not-loaded"
        fi
        printf '  %-20s %-11s %s\n' "${mod}:" "${loaded}" "${path}"
    done

    printf '\nPCIe SAS / Storage Controllers:\n'
    lspci -nn 2>/dev/null | grep -iE 'sas|scsi|lsi|broadcom|mpt|pci bridge' | sed 's/^/  /' || echo "  (none)"

    printf '\nSCSI / Tape Devices (lsscsi -g):\n'
    if command -v lsscsi >/dev/null 2>&1; then
        lsscsi -g 2>/dev/null | sed 's/^/  /' || echo "  (none)"
    else
        echo "  lsscsi not installed"
    fi

    if [[ -f /boot/firmware/config.txt ]]; then
        printf '\nPCIe settings in /boot/firmware/config.txt:\n'
        grep -E '^[[:space:]]*dtparam=pciex1' /boot/firmware/config.txt | sed 's/^/  /' || echo "  (no dtparam=pciex1 set; run with --enable-pcie)"
    fi

    printf '\nBoot auto-load policy:\n'
    if [[ -f /etc/modprobe.d/blacklist-mpt3sas.conf ]] && grep -Eq '^[[:space:]]*blacklist[[:space:]]+mpt3sas' /etc/modprobe.d/blacklist-mpt3sas.conf; then
        echo "  mpt3sas boot auto-load: DISABLED (safe — load manually via 'sudo $0 --load')"
    else
        echo "  mpt3sas boot auto-load: ENABLED"
    fi
    if [[ -f /etc/modprobe.d/mpt3sas.conf ]]; then
        sed 's/^/  /' /etc/modprobe.d/mpt3sas.conf
    fi
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --install)      ACTION="install"; shift ;;
            --load)         ACTION="load"; shift ;;
            --unload)       ACTION="unload"; shift ;;
            --disable-boot) ACTION="disable-boot"; shift ;;
            --deps-only)    ACTION="deps-only"; shift ;;
            --status)       ACTION="status"; shift ;;
            --autoload)      ALLOW_BOOT_AUTOLOAD="true"; shift ;;
            --force-rebuild) FORCE_REBUILD="true"; shift ;;
            --enable-pcie)  ENABLE_PCIE="true"; shift ;;
            --pcie-gen3)    ENABLE_PCIE="true"; PCIE_GEN3="true"; shift ;;
            --branch)       RPI_LINUX_BRANCH="$2"; shift 2 ;;
            --dry-run)      DRY_RUN="true"; shift ;;
            -h|--help)      usage; exit 0 ;;
            *)              log_error "Unknown option: $1"; usage; exit 1 ;;
        esac
    done
}

main() {
    parse_args "$@"
    case "${ACTION}" in
        status)
            show_status
            ;;
        deps-only)
            install_dependencies
            ;;
        disable-boot)
            ALLOW_BOOT_AUTOLOAD="false"
            configure_boot_policy
            show_status
            ;;
        load)
            load_sas_on_demand
            ;;
        unload)
            unload_sas
            ;;
        install)
            install_dependencies
            build_and_install_mpt3sas
            configure_boot_policy
            configure_pcie_config_txt
            show_status
            ;;
    esac
}

main "$@"
