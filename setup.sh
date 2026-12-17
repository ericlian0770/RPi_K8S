#!/usr/bin/env bash
# Unified interactive launcher for the RPi_K8S automation repository.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

CYAN='\033[1;36m'
BOLD='\033[1m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

usage() {
    cat <<EOF
Usage: $0 [COMMAND]

Unified entrypoint for RPi_K8S toolkits. Run with no arguments for the interactive menu.

Commands:
  health      Run Raspberry Pi / Linux healthcheck & readiness diagnostic (no sudo)
  led         Check Raspberry Pi ACT/PWR heartbeat LED status (no sudo)
  airplay     Check UxPlay & Shairport-Sync AirPlay receiver status (no sudo)
  desktop     Show Raspberry Pi Desktop / Chromium / CJK / Diagnostics installer usage
  survival    Launch Off-Grid Survival, RF, Maps & Kiwix hub menu
  k3s         Show K3s installer usage
  kubeadm     Show Raspberry Pi kubeadm installer usage
  ai          List available AI coding CLIs & agents
  antigravity Install Google Antigravity (CLI + Desktop IDE) & Gemini CLI bundle
  claude      Install Anthropic Claude Code & OpenAI Codex / ChatGPT bundle
  ltfs        Check LTFS / SCSI tape drive status
  mpt3sas     Check Broadcom/LSI SAS HBA (mpt3sas) driver & PCIe status (no sudo)
  mtk-root    Check MediaTek Android USB root toolkit (mtkclient + Magisk) status
  plume       Check PlumeImpactor (iOS sideloading via Flatpak/Flathub) status (no sudo)
  rdp-vnc     Check VNC (5900) and RDP/xrdp (3389) remote desktop status (no sudo)
  rtw88       Check Realtek rtw88 PCIe Wi-Fi (RTL8821CE) ASPM / LPS fix status
  telephony   Check Conexant CX93010 modem, HylaFAX & Asterisk status
  -h, --help  Show this help message
EOF
}

if [[ $# -gt 0 ]]; then
    case "$1" in
        health)    exec bash "${REPO_DIR}/tools/rpi-healthcheck.sh" ;;
        led)       exec bash "${REPO_DIR}/tools/rpi-led-heartbeat.sh" --status ;;
        airplay)   exec bash "${REPO_DIR}/tools/rpi-airplay-uxplay.sh" --status ;;
        desktop)   exec bash "${REPO_DIR}/tools/rpi-desktop-essentials.sh" --help ;;
        survival)  exec bash "${REPO_DIR}/tools/rpi-survival-rf.sh" ;;
        k3s)       exec bash "${REPO_DIR}/k8s/install-k3s.sh" --help ;;
        kubeadm)   exec bash "${REPO_DIR}/k8s/rpi-kubeadm.sh" --help ;;
        ai)          exec bash "${REPO_DIR}/tools/ai-tools.sh" --list ;;
        antigravity) exec bash "${REPO_DIR}/tools/ai-tools.sh" --antigravity-gemini ;;
        claude)      exec bash "${REPO_DIR}/tools/ai-tools.sh" --claude-chatgpt ;;
        ltfs)      exec bash "${REPO_DIR}/tools/ltfs-tape.sh" --status ;;
        mpt3sas)   exec bash "${REPO_DIR}/tools/rpi-mpt3sas.sh" --status ;;
        mtk-root)  exec bash "${REPO_DIR}/tools/rpi-mtk-root.sh" --status ;;
        plume)     exec bash "${REPO_DIR}/tools/plume-impactor.sh" --status ;;
        rdp-vnc)   exec bash "${REPO_DIR}/tools/rpi-remote-desktop.sh" --status ;;
        rtw88)     exec bash "${REPO_DIR}/tools/rtw88-wifi-fix.sh" --status ;;
        telephony) exec bash "${REPO_DIR}/tools/telephony-modem.sh" --status ;;
        -h|--help) usage; exit 0 ;;
        *)         printf '%bUnknown command: %s%b\n' "${RED}" "$1" "${NC}" >&2; usage; exit 1 ;;
    esac
fi

while true; do
    printf "\n${CYAN}==========================================================${NC}\n"
    printf "${CYAN}${BOLD}               RPi_K8S Unified Setup Launcher             ${NC}\n"
    printf "${CYAN}==========================================================${NC}\n"
    echo " 1) System Healthcheck & Readiness Diagnostic (no sudo)"
    echo " 2) Off-Grid Survival, RF, Offline Maps & Kiwix Hub"
    echo " 3) Kubernetes: Lightweight K3s (help / flags)"
    echo " 4) Kubernetes: kubeadm for Raspberry Pi OS (help / flags)"
    echo " 5) AI Coding CLIs & Agents (list available tools)"
    echo " 6) LTFS & SCSI Tape Drive Status"
    echo " 7) Conexant CX93010 Modem, HylaFAX & Asterisk Status"
    echo " 8) Raspberry Pi Heartbeat LED Status & Options"
    echo " 9) AirPlay / UxPlay + Shairport-Sync Status & Options"
    echo "10) MediaTek Android USB Root Toolkit (mtkclient + Magisk) Status"
    echo "11) Install Google Antigravity (CLI + Desktop IDE) + Gemini CLI"
    echo "12) Install Anthropic Claude Code + OpenAI Codex / ChatGPT"
    echo "13) PlumeImpactor (iOS Sideloading via Flatpak/Flathub) Status & Options"
    echo "14) Realtek rtw88 PCIe Wi-Fi (RTL8821CE) ASPM / LPS Fix Status & Options"
    echo "15) Remote Desktop (RDP + VNC) Status & Options"
    echo " 0) Exit"
    printf "${CYAN}----------------------------------------------------------${NC}\n"
    read -r -p "Select option [0-15]: " choice

    case "${choice}" in
        1) bash "${REPO_DIR}/tools/rpi-healthcheck.sh" || true ;;
        2) bash "${REPO_DIR}/tools/rpi-survival-rf.sh" || true ;;
        3) bash "${REPO_DIR}/k8s/install-k3s.sh" --help ;;
        4) bash "${REPO_DIR}/k8s/rpi-kubeadm.sh" --help ;;
        5) bash "${REPO_DIR}/tools/ai-tools.sh" --list ;;
        6) bash "${REPO_DIR}/tools/ltfs-tape.sh" --status || true ;;
        7) bash "${REPO_DIR}/tools/telephony-modem.sh" --status || true ;;
        8) bash "${REPO_DIR}/tools/rpi-led-heartbeat.sh" --status || true; bash "${REPO_DIR}/tools/rpi-led-heartbeat.sh" --help ;;
        9) bash "${REPO_DIR}/tools/rpi-airplay-uxplay.sh" --status || true; bash "${REPO_DIR}/tools/rpi-airplay-uxplay.sh" --help ;;
        10) bash "${REPO_DIR}/tools/rpi-mtk-root.sh" --status || true; bash "${REPO_DIR}/tools/rpi-mtk-root.sh" --help ;;
        11) bash "${REPO_DIR}/tools/ai-tools.sh" --antigravity-gemini || true ;;
        12) bash "${REPO_DIR}/tools/ai-tools.sh" --claude-chatgpt || true ;;
        13) bash "${REPO_DIR}/tools/plume-impactor.sh" --status || true; bash "${REPO_DIR}/tools/plume-impactor.sh" --help ;;
        14) bash "${REPO_DIR}/tools/rtw88-wifi-fix.sh" --status || true; bash "${REPO_DIR}/tools/rtw88-wifi-fix.sh" --help ;;
        15) bash "${REPO_DIR}/tools/rpi-remote-desktop.sh" --status || true; bash "${REPO_DIR}/tools/rpi-remote-desktop.sh" --help ;;
        0) echo "Bye."; exit 0 ;;
        *) printf '%bInvalid choice.%b\n' "${YELLOW}" "${NC}" ;;
    esac
done
