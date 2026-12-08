#!/usr/bin/env bash
# ==============================================================================
# Raspberry Pi Desktop, Chinese Input (fcitx5-chewing), Hardware Diagnostics,
# Networking, Dev Tools & Docker Essentials Installer (Debian 12/13 & Ubuntu)
# ==============================================================================

set -euo pipefail

DRY_RUN="false"

usage() {
    cat <<EOF
Usage: sudo $0 [OPTIONS]

Install Raspberry Pi desktop browser (Chromium + CJK fonts + fcitx5-chewing),
hardware/disk/tape diagnostics, networking, development tools, and Docker.

Options:
  --dry-run      Print commands without modifying the system
  -h, --help     Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN="true"; shift ;;
        -h|--help) usage; exit 0 ;;
        *)         echo "Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

if [[ "${DRY_RUN}" != "true" && "$(id -u)" -ne 0 ]]; then
    echo "請使用 sudo 或以 root 身份執行此腳本。" >&2
    exit 1
fi

run_cmd() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] %s\n' "$*"
        return 0
    fi
    "$@"
}

export DEBIAN_FRONTEND=noninteractive
TARGET_USER="${SUDO_USER:-${USER:-ericlian}}"

echo "=== 1. 更新套件索引 ==="
run_cmd apt-get update

echo "=== 2. 安裝瀏覽器與中文輸入法/字型（ARM64 適用） ==="
run_cmd apt-get install -y \
    chromium \
    chromium-l10n \
    fonts-noto-cjk \
    fcitx5 \
    fcitx5-chewing

echo "=== 3. 安裝系統監控、磁碟與硬體診斷工具 ==="
run_cmd apt-get install -y \
    htop \
    btop \
    iotop \
    ncdu \
    tmux \
    tree \
    nvme-cli \
    smartmontools \
    lm-sensors \
    pciutils \
    usbutils \
    lsscsi \
    sg3-utils \
    mt-st \
    mbuffer

echo "=== 4. 安裝網路診斷、檔案傳輸與壓縮工具 ==="
DNS_PKG="bind9-dnsutils"
if ! apt-cache show bind9-dnsutils >/dev/null 2>&1; then
    DNS_PKG="dnsutils"
fi
run_cmd apt-get install -y \
    curl \
    wget \
    net-tools \
    iproute2 \
    "${DNS_PKG}" \
    mtr-tiny \
    iperf3 \
    nmap \
    tcpdump \
    rsync \
    rclone \
    p7zip-full \
    unzip \
    jq

echo "=== 5. 安裝開發與版本控制環境 ==="
run_cmd apt-get install -y \
    git \
    vim \
    neovim \
    python3-pip \
    python3-venv \
    python3-serial

echo "=== 6. 安裝 Docker Engine ==="
if [[ -f /etc/apt/sources.list.d/docker.list ]] && apt-cache show docker-ce >/dev/null 2>&1; then
    if dpkg -s docker-buildx >/dev/null 2>&1; then
        run_cmd apt-get remove -y docker-buildx
    fi
    run_cmd apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
else
    echo "未偵測到 Docker CE 官方來源，安裝 Debian/Ubuntu 內建 docker.io + docker-compose..."
    run_cmd apt-get install -y docker.io docker-compose
fi
run_cmd systemctl enable --now docker
if id "${TARGET_USER}" >/dev/null 2>&1; then
    run_cmd usermod -aG docker "${TARGET_USER}" || true
fi

echo "=================================================="
echo " 常用軟體與 Chromium 安裝完成！"
echo "=================================================="
if [[ "${DRY_RUN}" != "true" ]]; then
    chromium --version || true
fi
