#!/usr/bin/env bash
# ==============================================================================
# Conexant CX93010 Modem, HylaFAX (Single & Dual-Port), mgetty-voice & Asterisk VoIP Toolkit
# Supports Debian 12/13 (Raspberry Pi OS) & Ubuntu (22.04/24.04/26.04)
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

TARGET_USER="${SUDO_USER:-${USER:-$(id -un)}}"
ACTION=""
DRY_RUN="false"
FAX_SERVER_HOST=""
ASTERISK_CONFIG_DIR="/etc/asterisk"
EXT6001_PASS=""
EXT6002_PASS=""
MODEM_PORTS="/dev/ttyACM0,/dev/ttyACM1"

SERIAL_PKGS=(minicom picocom screen python3 python3-pip python3-serial sox libsox-fmt-all)
HYLAFAX_SERVER_PKGS=(hylafax-server hylafax-client ghostscript libtiff-tools mailutils postfix)
HYLAFAX_CLIENT_PKGS=(hylafax-client ghostscript libtiff-tools)
MGETTY_VOICE_PKGS=(mgetty mgetty-voice sox libsox-fmt-all)

log_info()    { printf "${CYAN}[INFO]${NC}  %s\n" "$*"; }
log_warn()    { printf "${YELLOW}[WARN]${NC}  %s\n" "$*" >&2; }
log_error()   { printf "${RED}[ERROR]${NC} %s\n" "$*" >&2; }
log_success() { printf "${GREEN}[OK]${NC}    %s\n" "$*"; }

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Install and configure Conexant CX93010 serial tools, HylaFAX (server/client/dual-port),
mgetty-voice, and Asterisk PJSIP VoIP PBX on Raspberry Pi OS / Debian / Ubuntu.

Actions:
  --install-all                Install Serial/Python + HylaFAX Server + mgetty-voice + Asterisk
  --install-serial             Install minicom, picocom, screen, python3-serial, sox (+ dialout group)
  --install-hylafax-server     Install hylafax-server, hylafax-client, ghostscript, libtiff-tools, postfix
  --install-hylafax-client     Install hylafax-client + ghostscript + libtiff-tools (use --fax-server <IP>)
  --install-mgetty-voice       Install mgetty, mgetty-voice, sox, libsox-fmt-all
  --install-mgetty-fax         Install standalone mgetty-fax (lightweight alternative to hylafax-client)
  --install-asterisk           Install Asterisk PBX (native APT on Ubuntu/Bookworm, or arm64 Docker on Debian 13)
  --configure-asterisk         Generate PJSIP (6001/6002) + Dialplan (6001/6002/600 Echo) configs
  --configure-dual-port        Show & configure dual-port HylaFAX ModemGroup for ttyACM0 + ttyACM1
  --status                     Inspect USB modems (/dev/ttyACM*), dialout group, sendfax, Asterisk

Options:
  --fax-server <IP|HOST>       Remote HylaFAX server host to write into /etc/hylafax/hyla.conf
  --asterisk-dir <DIR>         Directory for Asterisk configs (default: /etc/asterisk)
  --ext6001-pass <PASS>        Password for SIP extension 6001 (auto-generated if omitted)
  --ext6002-pass <PASS>        Password for SIP extension 6002 (auto-generated if omitted)
  --ports <p1,p2>              Comma-separated modem devices for dual-port check (default: /dev/ttyACM0,/dev/ttyACM1)
  --dry-run                    Print commands without modifying the system
  -h, --help                   Show this help message

Examples:
  sudo $0 --install-all
  sudo $0 --install-hylafax-client --fax-server 192.168.1.100
  sudo $0 --install-asterisk --configure-asterisk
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

apt_update_once() {
    if [[ "${APT_UPDATED:-false}" == "false" ]]; then
        run_cmd "${SUDO[@]}" apt-get update
        APT_UPDATED="true"
    fi
}

gen_password() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -base64 16 | tr -dc 'A-Za-z0-9' | head -c 16
    else
        python3 -c 'import secrets,string; print("".join(secrets.choice(string.ascii_letters+string.digits) for _ in range(16)))'
    fi
}

install_serial() {
    log_info "Installing Conexant CX93010 serial debug, audio, and Python pyserial tools..."
    apt_update_once
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${SERIAL_PKGS[@]}"
    run_cmd "${SUDO[@]}" usermod -aG dialout "${TARGET_USER}" || true
    log_success "Serial & pyserial tools installed. Re-login for 'dialout' group membership to take effect."
}

install_hylafax_server() {
    log_info "Installing HylaFAX Server + PDF/TIFF conversion + Postfix..."
    apt_update_once
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${HYLAFAX_SERVER_PKGS[@]}"
    log_success "HylaFAX Server installed."
    log_info "Next: run 'sudo faxsetup' and 'sudo faxaddmodem ttyACM0' (and 'ttyACM1' for dual-port)."
}

install_hylafax_client() {
    log_info "Installing HylaFAX Client (sendfax / faxstat / faxrm)..."
    apt_update_once
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${HYLAFAX_CLIENT_PKGS[@]}"

    if [[ -n "${FAX_SERVER_HOST}" ]]; then
        log_info "Configuring /etc/hylafax/hyla.conf -> Host: ${FAX_SERVER_HOST}"
        if [[ "${DRY_RUN}" == "true" ]]; then
            printf '[DRY-RUN] Write /etc/hylafax/hyla.conf (Host: %s, Port: 4559, AutoCoverPage: No)\n' "${FAX_SERVER_HOST}"
        else
            "${SUDO[@]}" mkdir -p /etc/hylafax
            cat <<EOF | "${SUDO[@]}" tee /etc/hylafax/hyla.conf >/dev/null
Host:               ${FAX_SERVER_HOST}
Port:               4559
AutoCoverPage:      No
EOF
        fi
    fi
    log_success "HylaFAX Client installed."
}

install_mgetty_voice() {
    log_info "Installing mgetty-voice (vgetty / vm) and SoX..."
    apt_update_once
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${MGETTY_VOICE_PKGS[@]}"
    log_success "mgetty-voice & SoX installed."
}

install_mgetty_fax() {
    if dpkg -s hylafax-client >/dev/null 2>&1; then
        log_warn "'hylafax-client' is installed and also provides /usr/bin/sendfax; installing mgetty-fax may conflict."
    fi
    log_info "Installing standalone mgetty-fax..."
    apt_update_once
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y mgetty-fax
    log_success "mgetty-fax installed."
}

configure_asterisk_files() {
    local cfg_dir="${ASTERISK_CONFIG_DIR}"
    local pass6001="${EXT6001_PASS:-$(gen_password)}"
    local pass6002="${EXT6002_PASS:-$(gen_password)}"

    log_info "Writing Asterisk PJSIP & Dialplan configs in ${cfg_dir}..."
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Backup & write %s/pjsip.conf (UDP 5060, ext 6001/6002)\n' "${cfg_dir}"
        printf '[DRY-RUN] Backup & write %s/extensions.conf (ext 6001, 6002, 600 Echo)\n' "${cfg_dir}"
        return 0
    fi

    "${SUDO[@]}" mkdir -p "${cfg_dir}"
    if [[ -f "${cfg_dir}/pjsip.conf" && ! -f "${cfg_dir}/pjsip.conf.bak" ]]; then
        "${SUDO[@]}" cp "${cfg_dir}/pjsip.conf" "${cfg_dir}/pjsip.conf.bak"
    fi
    if [[ -f "${cfg_dir}/extensions.conf" && ! -f "${cfg_dir}/extensions.conf.bak" ]]; then
        "${SUDO[@]}" cp "${cfg_dir}/extensions.conf" "${cfg_dir}/extensions.conf.bak"
    fi

    cat <<EOF | "${SUDO[@]}" tee "${cfg_dir}/pjsip.conf" >/dev/null
; ==========================================
; Global Transport (UDP 5060)
; ==========================================
[transport-udp]
type=transport
protocol=udp
bind=0.0.0.0:5060

; ==========================================
; Templates
; ==========================================
[endpoint-template](!)
type=endpoint
context=from-internal
disallow=all
allow=ulaw,alaw,opus
direct_media=no

[auth-template](!)
type=auth
auth_type=userpass

[aor-template](!)
type=aor
max_contacts=1

; ==========================================
; Extension 6001
; ==========================================
[6001](endpoint-template)
auth=6001
aors=6001

[6001](auth-template)
username=6001
password=${pass6001}

[6001](aor-template)

; ==========================================
; Extension 6002
; ==========================================
[6002](endpoint-template)
auth=6002
aors=6002

[6002](auth-template)
username=6002
password=${pass6002}

[6002](aor-template)
EOF

    cat <<'EOF' | "${SUDO[@]}" tee "${cfg_dir}/extensions.conf" >/dev/null
[general]
static=yes
writeprotect=no

[from-internal]
exten => 6001,1,NoOp(Calling Extension 6001)
 same => n,Dial(PJSIP/6001,30)
 same => n,Hangup()

exten => 6002,1,NoOp(Calling Extension 6002)
 same => n,Dial(PJSIP/6002,30)
 same => n,Hangup()

; Echo test (dial 600 to verify bidirectional RTP audio)
exten => 600,1,NoOp(Echo Test)
 same => n,Answer()
 same => n,Echo()
 same => n,Hangup()
EOF

    "${SUDO[@]}" chmod 640 "${cfg_dir}/pjsip.conf" "${cfg_dir}/extensions.conf"
    log_success "Asterisk configs written to ${cfg_dir}!"
    printf '  Extension 6001 password: %s\n' "${pass6001}"
    printf '  Extension 6002 password: %s\n' "${pass6002}"
}

install_asterisk() {
    apt_update_once
    local cand
    cand="$(apt-cache policy asterisk 2>/dev/null | awk '/Candidate:/ {print $2}' || true)"

    if [[ -n "${cand}" && "${cand}" != "(none)" ]]; then
        log_info "Installing native Asterisk PBX via APT (${cand})..."
        run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y asterisk
        run_cmd "${SUDO[@]}" systemctl enable --now asterisk
        log_success "Native Asterisk service enabled and running."
    else
        log_warn "'asterisk' is not packaged in Debian 13 Trixie APT; using multi-arch Docker image (andrius/asterisk:stable)..."
        if ! command -v docker >/dev/null 2>&1; then
            log_error "Docker is not installed. Install Docker first or compile Asterisk from source."
            return 1
        fi
        local compose_dir="${ASTERISK_CONFIG_DIR}"
        if [[ "${compose_dir}" == "/etc/asterisk" ]]; then
            compose_dir="/opt/asterisk-pbx"
            ASTERISK_CONFIG_DIR="${compose_dir}/config"
        fi
        run_cmd "${SUDO[@]}" mkdir -p "${ASTERISK_CONFIG_DIR}"
        if [[ ! -f "${ASTERISK_CONFIG_DIR}/pjsip.conf" ]]; then
            configure_asterisk_files
        fi
        if [[ "${DRY_RUN}" == "true" ]]; then
            printf '[DRY-RUN] docker run -d --name asterisk --restart unless-stopped --network host -v %s/pjsip.conf:/etc/asterisk/pjsip.conf:ro -v %s/extensions.conf:/etc/asterisk/extensions.conf:ro andrius/asterisk:stable\n' \
                "${ASTERISK_CONFIG_DIR}" "${ASTERISK_CONFIG_DIR}"
        else
            "${SUDO[@]}" docker rm -f asterisk 2>/dev/null || true
            "${SUDO[@]}" docker run -d \
                --name asterisk \
                --restart unless-stopped \
                --network host \
                -v "${ASTERISK_CONFIG_DIR}/pjsip.conf:/etc/asterisk/pjsip.conf:ro" \
                -v "${ASTERISK_CONFIG_DIR}/extensions.conf:/etc/asterisk/extensions.conf:ro" \
                andrius/asterisk:stable
            log_success "Asterisk Docker container started with --network host (UDP 5060 + RTP 10000-20000)."
            log_info "Enter Asterisk CLI with: sudo docker exec -it asterisk asterisk -rvvv"
        fi
    fi
}

configure_dual_port() {
    log_info "Dual-Port Modem Control Setup (${MODEM_PORTS})"
    IFS=',' read -r -a ports <<< "${MODEM_PORTS}"
    for p in "${ports[@]}"; do
        if [[ -e "${p}" ]]; then
            log_success "Detected modem device: ${p}"
        else
            log_warn "Modem device not currently connected: ${p}"
        fi
    done

    cat <<'EOF'

=== Dual-Port HylaFAX & Python Control Guide ===
1. Register each physical modem port in HylaFAX:
   sudo faxaddmodem ttyACM0
   sudo faxaddmodem ttyACM1

2. Configure ModemGroup in /var/spool/hylafax/etc/config (load-balancing or dedicated lines):
   ModemGroup: "any:ttyACM[0-1]"
   ModemGroup: "line1:ttyACM0"
   ModemGroup: "line2:ttyACM1"

3. Target a specific port with sendfax (-h modem@host):
   sendfax -h ttyACM0@localhost -n -d 031234567 document.pdf
   sendfax -h ttyACM1@localhost -n -d 039876543 document.pdf

4. Target a specific port with Python CX93010 auto-dialer:
   python3 tools/cx93010_auto_dial.py --port /dev/ttyACM0 --number 0912345678
   python3 tools/cx93010_auto_dial.py --port /dev/ttyACM1 --number 0987654321
EOF
}

show_status() {
    log_info "=== Telephony & Modem Status ==="
    echo "Connected serial/modem nodes:"
    ls -la /dev/ttyACM* /dev/ttyUSB* 2>/dev/null || echo "  (none connected)"
    echo "User '${TARGET_USER}' groups: $(id -nG "${TARGET_USER}" 2>/dev/null || id -nG)"
    for cmd in picocom minicom screen sendfax faxstat vgetty sox asterisk docker; do
        printf '  %-12s %s\n' "${cmd}:" "$(command -v "${cmd}" 2>/dev/null || echo MISSING)"
    done
    if python3 -c "import serial" 2>/dev/null; then
        echo "  pyserial:    INSTALLED"
    else
        echo "  pyserial:    MISSING"
    fi
}

parse_args() {
    if [[ $# -eq 0 ]]; then
        usage
        exit 0
    fi

    local actions=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --install-all)            actions+=(install-all); shift ;;
            --install-serial)         actions+=(install-serial); shift ;;
            --install-hylafax-server) actions+=(install-hylafax-server); shift ;;
            --install-hylafax-client) actions+=(install-hylafax-client); shift ;;
            --install-mgetty-voice)   actions+=(install-mgetty-voice); shift ;;
            --install-mgetty-fax)     actions+=(install-mgetty-fax); shift ;;
            --install-asterisk)       actions+=(install-asterisk); shift ;;
            --configure-asterisk)     actions+=(configure-asterisk); shift ;;
            --configure-dual-port)    actions+=(configure-dual-port); shift ;;
            --status)                 actions+=(status); shift ;;
            --fax-server)             FAX_SERVER_HOST="$2"; shift 2 ;;
            --asterisk-dir)           ASTERISK_CONFIG_DIR="$2"; shift 2 ;;
            --ext6001-pass)           EXT6001_PASS="$2"; shift 2 ;;
            --ext6002-pass)           EXT6002_PASS="$2"; shift 2 ;;
            --ports)                  MODEM_PORTS="$2"; shift 2 ;;
            --dry-run)                DRY_RUN="true"; shift ;;
            -h|--help)                usage; exit 0 ;;
            *)                        log_error "Unknown option: $1"; usage; exit 1 ;;
        esac
    done

    if [[ ${#actions[@]} -eq 0 ]]; then
        log_error "No action specified."
        usage
        exit 1
    fi
    ACTION="${actions[*]}"
}

main() {
    parse_args "$@"
    for act in ${ACTION}; do
        case "${act}" in
            install-all)
                install_serial
                install_hylafax_server
                install_mgetty_voice
                install_asterisk
                ;;
            install-serial)         install_serial ;;
            install-hylafax-server) install_hylafax_server ;;
            install-hylafax-client) install_hylafax_client ;;
            install-mgetty-voice)   install_mgetty_voice ;;
            install-mgetty-fax)     install_mgetty_fax ;;
            install-asterisk)       install_asterisk ;;
            configure-asterisk)     configure_asterisk_files ;;
            configure-dual-port)    configure_dual_port ;;
            status)                 show_status ;;
        esac
    done
}

main "$@"
