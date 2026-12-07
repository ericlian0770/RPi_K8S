#!/usr/bin/env bash
# ==============================================================================
# Raspberry Pi (ARMv7 / ARM64) Off-Grid Survival, Comms & RF Core Master Script
# Features:
#   1. Memory Optimization (2GB Swap via dphys-swapfile or Trixie rpi-swap)
#   2. Core Survival & RF Apps (Kiwix, Meshtastic, Direwolf, HackRF, RTL-SDR, IRC, Lighttpd)
#   3. Extra Survival Profiles (49 additional Debian-verified off-grid apps):
#        - RF & Ham Radio Extra: rtl-433, readsb (ADS-B), wsjtx, js8call, qsstv, pat (Winlink), xastir, chirp, hamlib, SoapySDR
#        - Mesh, Voice & Air-Gapped Comms: batctl (B.A.T.M.A.N.), mumble-server, weechat, syncthing, tor, onionshare-cli, magic-wormhole, qrencode, zbar-tools, gammu
#        - Offline Reference, Recovery & Diagnostics: poppler-utils, pandoc, espeak-ng, qalc, units, sqlite3, ffmpeg, yt-dlp, testdisk/photorec, gddrescue, smartmontools, borgbackup, restic, nmap, wavemon, pass, oathtool, paperkey
#   4. Kiwix Offline ZIM Downloader (Medical ZH/EN, Wikipedia ZH, iFixit, Appropedia, Wikivoyage)
#   5. Offline Geodata Retrieval (Taiwan / Japan OSM & Mapsforge)
#   6. PortaPack H1 / HackRF Mayhem Firmware Flasher
#   7. Orange Pi Zero OpenWrt MicroSD Flasher
# ==============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
BOLD='\033[1m'
NC='\033[0m'

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    SUDO=(sudo)
else
    SUDO=()
fi

TARGET_USER="${SUDO_USER:-${USER:-$(id -un)}}"
TARGET_HOME="$(getent passwd "${TARGET_USER}" | cut -d: -f6 || echo "${HOME}")"

ZIM_DIR="${TARGET_HOME}/zim_data"
MAP_DIR="${TARGET_HOME}/offline_maps"
VAULT_DIR="${TARGET_HOME}/secure_vault"
TOOLS_DIR="${TARGET_HOME}/portapack_tools"

BITCHAT_REPO="${BITCHAT_REPO:-https://github.com/permissionlesstech/bitchat.git}"
DRY_RUN="false"
MODE="menu"

RF_EXTRA_PKGS=(
    rtl-433
    readsb
    wsjtx
    js8call
    qsstv
    pat
    xastir
    chirp
    libhamlib-utils
    soapysdr-tools
)

COMMS_EXTRA_PKGS=(
    batctl
    mumble-server
    weechat
    syncthing
    tor
    torsocks
    onionshare-cli
    magic-wormhole
    qrencode
    zbar-tools
    gammu
)

OPS_EXTRA_PKGS=(
    poppler-utils
    pandoc
    espeak-ng
    units
    bc
    qalc
    sqlite3
    jq
    ffmpeg
    yt-dlp
    dict
    testdisk
    gddrescue
    smartmontools
    borgbackup
    restic
    rsync
    nmap
    tcpdump
    mtr-tiny
    iperf3
    iw
    wavemon
    picocom
    screen
    pass
    oathtool
    paperkey
)

MAP_APPS_PKGS=(
    navit
    maptool
    qgis
    marble
    viking
    qmapshack
    osmium-tool
    gdal-bin
    gpsprune
    default-jre
    flatpak
)

MAP_SELECT=""
ZIM_SELECT=""
CONVERT_PBF=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Raspberry Pi Off-Grid Survival, Communications, & RF/SDR Master Toolkit.
Run with no options to open the interactive menu.

Options:
  --install-all         Configure 2GB swap + install Core Survival & RF toolchain
  --install-full        Configure 2GB swap + install Core + all Extra Survival & Map App profiles
  --install-extras      Install all 3 Extra Survival profiles (RF + Comms/Mesh + Ops/Recovery)
  --install-rf-extra    Install Extra RF/Ham Radio apps (rtl-433, readsb, wsjtx, js8call, pat, chirp, ...)
  --install-comms-extra Install Extra Mesh/Voice/Comms apps (batctl, mumble-server, syncthing, tor, qrencode, ...)
  --install-ops-extra   Install Extra Offline Docs/Recovery/Diagnostics apps (testdisk, gddrescue, borg, nmap, pass, ...)
  --install-map-apps    Install Offline Map Viewers & Converters (navit, maptool, qgis, marble, qmapshack, viking, Cruiser Desktop + Elevate)
  --download-cruiser    Download Cruiser Desktop (Mapsforge .map viewer) + Elevate theme into ~/offline_maps/cruiser (no sudo)
  --download-maps <id>  Download offline maps into ~/offline_maps (tw-pbf|jp-pbf|tw-map|jp-map|all-tw|all)
  --download-zim <id>   Download latest Kiwix ZIM archive into ~/zim_data (zh-med|en-med|zh-wiki|ifixit|appropedia|wikivoyage|essentials)
  --convert-navit <pbf> Convert a Geofabrik .osm.pbf file into a Navit .bin routing map using maptool
  --configure-swap      Configure 2048 MB swap only
  --start-kiwix         Start kiwix-serve daemon on port 8080 for *.zim files in ~/zim_data
  --list-apps           Print full categorized inventory of included survival apps
  --dry-run             Print system-modifying commands without executing them
  -h, --help            Show this help message

Environment Variables:
  BITCHAT_REPO          Override Git repository URL for Bitchat Linux Go/Rust build
EOF
}

list_apps() {
    cat <<'EOF'
=== Included Off-Grid Survival & RF App Inventory ===

[Core Survival & RF]
  - Knowledge & Docs:    kiwix-tools, w3m, lynx, fbi, translate-shell
  - Security & Vault:    cryptsetup, openssl, gnupg, age, keepassxc
  - Core SDR & APRS:     hackrf, dfu-util, rtl-sdr, multimon-ng, sox, gqrx-sdr, gnuradio, direwolf, fldigi, ax25-tools
  - GPS & Maps:          gpsd, gpsd-clients, chrony, minicom, navit
  - Local Services:      hostapd, dnsmasq, lighttpd, php-cgi, ngircd
  - LoRa / Mesh:         meshtastic (pip), optional Bitchat (Go/Rust fork)

[Extra Profile 1: Advanced RF, Ham Radio & Telemetry (--install-rf-extra)]
  - ISM Weather/Sensors: rtl-433 (433/868/915 MHz sensor & weather decoder)
  - Aviation ADS-B:      readsb (aircraft transponder tracking)
  - Weak-Signal Comms:   wsjtx (FT8/FT4), js8call (off-grid HF text/relay), qsstv (SSTV images)
  - Radio Email & APRS:  pat (Winlink off-grid radio email), xastir (APRS tactical map)
  - Radio Control:       chirp (transceiver programming), libhamlib-utils (rigctl), soapysdr-tools

[Extra Profile 2: Mesh, Voice, Chat & Air-Gapped Comms (--install-comms-extra)]
  - L2 Wi-Fi Mesh:       batctl (B.A.T.M.A.N. adv)
  - Local Voice & Chat:  mumble-server (low-bandwidth PTT voice), weechat (IRC client)
  - P2P File & Sync:     syncthing (zero-cloud LAN/mesh sync), magic-wormhole, onionshare-cli
  - Resilient Network:   tor, torsocks
  - Air-Gapped & SMS:    qrencode, zbar-tools (QR encode/decode), gammu (USB GSM/LTE SMS)

[Extra Profile 3: Offline Docs, Recovery, Diagnostics & Security (--install-ops-extra)]
  - Offline Reference:   poppler-utils, pandoc, espeak-ng (offline TTS), units, bc, qalc, sqlite3, jq, dict
  - Media Pre-Caching:   ffmpeg, yt-dlp
  - Disk & Data Rescue:  testdisk (includes photorec), gddrescue, smartmontools
  - Encrypted Backups:   borgbackup, restic, rsync
  - Net/RF Diagnostics:  nmap, tcpdump, mtr-tiny, iperf3, iw, wavemon, picocom, screen
  - Offline Auth & Keys: pass, oathtool (TOTP 2FA), paperkey (printable GPG backup)

[Offline Map Viewers & Converters (--install-map-apps)]
  - Mapsforge (.map):    Cruiser Desktop (Java/VTM + OpenAndroMaps Elevate theme -> ~/offline_maps/run-cruiser.sh)
  - OSM Vector (.pbf):   qgis (opens .osm.pbf directly), osmium-tool, gdal-bin
  - Turn-by-Turn Nav:    navit + maptool (converts .osm.pbf -> Navit .bin routing map)
  - Topo & GPX Viewers:  marble, qmapshack, viking, gpsprune
  - Optional 64-bit App: flatpak (install Organic Maps via: flatpak install flathub app.organicmaps.desktop)
EOF
}

run_cmd() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] %s\n' "$*"
        return 0
    fi
    "$@"
}

ensure_dirs() {
    run_cmd mkdir -p "${ZIM_DIR}" "${MAP_DIR}" "${VAULT_DIR}" "${TOOLS_DIR}"
}

extract_zip() {
    local zip_file="$1"
    if command -v unzip >/dev/null 2>&1; then
        run_cmd unzip -o "${zip_file}"
    elif command -v python3 >/dev/null 2>&1; then
        run_cmd python3 -m zipfile -e "${zip_file}" .
    else
        echo -e "${RED}Neither 'unzip' nor 'python3' is available to extract ${zip_file}.${NC}" >&2
        return 1
    fi
}

apt_update_once() {
    if [[ "${APT_UPDATED:-false}" == "false" ]]; then
        run_cmd "${SUDO[@]}" apt-get update
        APT_UPDATED="true"
    fi
}

# ------------------------------------------------------------------------------
# 1. Swap Configuration (2048 MB via dphys-swapfile or Raspberry Pi OS Trixie rpi-swap)
# ------------------------------------------------------------------------------
configure_swap() {
    echo -e "\n${YELLOW}=== Configuring Swap to 2048 MB ===${NC}"
    if [[ -f /etc/dphys-swapfile ]]; then
        run_cmd "${SUDO[@]}" dphys-swapfile swapoff || true
        run_cmd "${SUDO[@]}" sed -i 's/^#*CONF_SWAPSIZE=.*/CONF_SWAPSIZE=2048/' /etc/dphys-swapfile
        run_cmd "${SUDO[@]}" dphys-swapfile setup
        run_cmd "${SUDO[@]}" dphys-swapfile swapon
        echo -e "${GREEN}dphys-swapfile configured to 2048 MB.${NC}"
    elif [[ -f /etc/rpi/swap.conf || -d /etc/rpi/swap.conf.d ]]; then
        echo -e "${CYAN}Detected Raspberry Pi OS rpi-swap; configuring 2048 MB drop-in...${NC}"
        if [[ "${DRY_RUN}" == "true" ]]; then
            printf '[DRY-RUN] Write /etc/rpi/swap.conf.d/50-survival-2g.conf (MaxSizeMiB=2048)\n'
        else
            "${SUDO[@]}" mkdir -p /etc/rpi/swap.conf.d
            cat <<'EOF' | "${SUDO[@]}" tee /etc/rpi/swap.conf.d/50-survival-2g.conf >/dev/null
[Main]
Mechanism=auto

[Zram]
MaxSizeMiB=2048

[File]
MaxSizeMiB=2048
EOF
            echo -e "${GREEN}rpi-swap configured for up to 2048 MB (takes effect on reload/reboot).${NC}"
        fi
    else
        echo -e "${CYAN}Neither dphys-swapfile nor rpi-swap detected; keeping existing swap settings.${NC}"
    fi
}

# ------------------------------------------------------------------------------
# 2. Core System Dependencies, SDR, Communications, and Encrypted Storage
# ------------------------------------------------------------------------------
install_survival_system() {
    echo -e "\n${YELLOW}=== Installing Core Off-Grid & RF Toolchain ===${NC}"
    ensure_dirs
    apt_update_once

    # (A) Core build, system, I2C, audio, and Bluetooth dependencies
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        curl wget git build-essential pkg-config \
        python3 python3-pip python3-venv python3-smbus \
        golang-go udev unzip tmux htop pv util-linux \
        i2c-tools alsa-utils libasound2-dev bluetooth bluez rfkill libbluetooth-dev

    # (B) Offline knowledge base, terminal browsers, framebuffer viewer, translator
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        kiwix-tools w3m lynx fbi translate-shell

    # (C) Encrypted storage & security (veracrypt checked separately since it is not in Debian APT)
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        cryptsetup openssl gnupg age keepassxc
    if apt-cache show veracrypt >/dev/null 2>&1; then
        run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y veracrypt
    else
        echo -e "${CYAN}[INFO] 'veracrypt' is not in default Debian/RPi OS APT repos; download ARM .deb from https://veracrypt.fr if needed.${NC}"
    fi

    # (D) HackRF, PortaPack H1, APRS, and SDR tools
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        hackrf libhackrf-dev dfu-util \
        rtl-sdr librtlsdr-dev multimon-ng sox libsox-fmt-all \
        gqrx-sdr gnuradio direwolf fldigi ax25-tools

    # (E) GPS timing & lightweight offline navigation
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        gpsd gpsd-clients chrony minicom navit

    # (F) Local offline Wi-Fi AP, lightweight web board, and IRC server
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y \
        hostapd dnsmasq lighttpd php-cgi ngircd

    # (G) Meshtastic LoRa CLI
    echo -e "\n${YELLOW}[+] Installing Meshtastic LoRa CLI...${NC}"
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] python3 -m pip install --upgrade meshtastic --break-system-packages\n'
    else
        python3 -m pip install --upgrade meshtastic --break-system-packages \
            || python3 -m pip install --upgrade --user meshtastic \
            || echo -e "${YELLOW}[WARN] Meshtastic pip install failed; install inside a venv if preferred.${NC}"
    fi

    # (H) Bitchat BLE P2P Mesh node (detects Go/Rust Linux source vs Swift-only upstream)
    echo -e "\n${YELLOW}[+] Checking Bitchat repository (${BITCHAT_REPO})...${NC}"
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] git clone %s <temp> && build Go/Rust binary if supported\n' "${BITCHAT_REPO}"
    else
        local temp_dir
        temp_dir="$(mktemp -d)"
        if git clone --depth 1 "${BITCHAT_REPO}" "${temp_dir}"; then
            if [[ -f "${temp_dir}/go.mod" ]]; then
                (
                    cd "${temp_dir}"
                    arch="$(uname -m)"
                    if [[ "${arch}" == "armv7l" || "${arch}" == "armv6l" ]]; then
                        export GOARCH=arm
                        export GOARM=7
                    fi
                    go mod download
                    go build -o bitchat
                    "${SUDO[@]}" mv bitchat /usr/local/bin/
                    "${SUDO[@]}" setcap 'cap_net_raw,cap_net_admin+eip' /usr/local/bin/bitchat || true
                )
                echo -e "${GREEN}Built and installed /usr/local/bin/bitchat (Go).${NC}"
            elif [[ -f "${temp_dir}/Cargo.toml" ]] && command -v cargo >/dev/null 2>&1; then
                (
                    cd "${temp_dir}"
                    cargo build --release
                    bin_path="$(find target/release -maxdepth 1 -type f -executable | head -n 1)"
                    if [[ -n "${bin_path}" ]]; then
                        "${SUDO[@]}" cp "${bin_path}" /usr/local/bin/bitchat
                        "${SUDO[@]}" setcap 'cap_net_raw,cap_net_admin+eip' /usr/local/bin/bitchat || true
                    fi
                )
                echo -e "${GREEN}Built and installed /usr/local/bin/bitchat (Rust).${NC}"
            else
                echo -e "${YELLOW}[WARN] ${BITCHAT_REPO} does not contain a Go (go.mod) or Rust (Cargo.toml) Linux CLI (upstream permissionlesstech/bitchat is Swift/Apple).${NC}"
                echo -e "${YELLOW}       Skipping Bitchat build. Set BITCHAT_REPO=<linux-fork-url> to build a Linux CLI client.${NC}"
            fi
        else
            echo -e "${YELLOW}[WARN] Could not clone ${BITCHAT_REPO}; skipping Bitchat build.${NC}"
        fi
        rm -rf "${temp_dir}"
    fi

    # (I) Hardware permissions & HackRF / PortaPack udev rules
    echo -e "\n${YELLOW}[+] Configuring hardware groups and HackRF/PortaPack udev rules...${NC}"
    run_cmd "${SUDO[@]}" usermod -aG dialout,plugdev,i2c "${TARGET_USER}" || true
    run_cmd "${SUDO[@]}" rfkill unblock bluetooth || true
    if command -v raspi-config >/dev/null 2>&1; then
        run_cmd "${SUDO[@]}" raspi-config nonint do_i2c 0 || true
    fi

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Write /etc/udev/rules.d/52-hackrf.rules and reload udev\n'
    else
        cat <<'EOF' | "${SUDO[@]}" tee /etc/udev/rules.d/52-hackrf.rules >/dev/null
ATTR{idVendor}=="1fc9", ATTR{idProduct}=="000c", MODE="0666", GROUP="plugdev"
ATTR{idVendor}=="1d50", ATTR{idProduct}=="604b", MODE="0666", GROUP="plugdev"
ATTR{idVendor}=="1d50", ATTR{idProduct}=="6089", MODE="0666", GROUP="plugdev"
EOF
        "${SUDO[@]}" udevadm control --reload-rules || true
        "${SUDO[@]}" udevadm trigger || true
    fi

    # (J) Local offline survival bulletin board & IRC service
    run_cmd "${SUDO[@]}" mkdir -p /var/www/html/survival_board
    if [[ -f "${SCRIPT_DIR}/survival-board/index.html" ]]; then
        run_cmd "${SUDO[@]}" cp "${SCRIPT_DIR}/survival-board/index.html" /var/www/html/survival_board/index.html
    fi
    run_cmd "${SUDO[@]}" chown -R www-data:www-data /var/www/html/survival_board
    run_cmd "${SUDO[@]}" chmod 775 /var/www/html/survival_board
    run_cmd "${SUDO[@]}" systemctl enable --now lighttpd || true
    run_cmd "${SUDO[@]}" systemctl enable --now ngircd || true

    echo -e "\n${GREEN}Core off-grid survival & RF toolchain installation complete!${NC}"
}

# ------------------------------------------------------------------------------
# 3. Extra Modular Survival App Profiles
# ------------------------------------------------------------------------------
install_rf_extra() {
    echo -e "\n${YELLOW}=== Installing Extra RF, Ham Radio & Telemetry Apps (${#RF_EXTRA_PKGS[@]} pkgs) ===${NC}"
    apt_update_once
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${RF_EXTRA_PKGS[@]}"
    echo -e "${GREEN}Extra RF & Ham Radio apps installed (rtl-433, readsb, wsjtx, js8call, qsstv, pat, xastir, chirp, hamlib, SoapySDR).${NC}"
}

install_comms_extra() {
    echo -e "\n${YELLOW}=== Installing Extra Mesh, Voice, Chat & Air-Gapped Comms Apps (${#COMMS_EXTRA_PKGS[@]} pkgs) ===${NC}"
    apt_update_once
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${COMMS_EXTRA_PKGS[@]}"
    echo -e "${GREEN}Extra Comms & Mesh apps installed (batctl, mumble-server, weechat, syncthing, tor, onionshare-cli, magic-wormhole, qrencode, zbar, gammu).${NC}"
}

install_ops_extra() {
    echo -e "\n${YELLOW}=== Installing Extra Offline Reference, Recovery & Diagnostics Apps (${#OPS_EXTRA_PKGS[@]} pkgs) ===${NC}"
    apt_update_once
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${OPS_EXTRA_PKGS[@]}"
    echo -e "${GREEN}Extra Offline Reference, Recovery & Security apps installed (testdisk/photorec, gddrescue, smartmontools, borg, restic, nmap, wavemon, pass, oathtool, paperkey, ...).${NC}"
}

install_all_extras() {
    install_rf_extra
    install_comms_extra
    install_ops_extra
    install_map_apps
}

download_cruiser_desktop() {
    ensure_dirs
    local cruiser_dir="${MAP_DIR}/cruiser"
    local themes_dir="${MAP_DIR}/themes"
    echo -e "\n${YELLOW}=== Downloading Cruiser Desktop (Mapsforge .map Viewer) & Elevate Theme ===${NC}"
    run_cmd mkdir -p "${cruiser_dir}" "${themes_dir}"

    local cruiser_url
    cruiser_url="$(curl -fsSL --max-time 20 https://api.github.com/repos/devemux86/cruiser/releases/latest \
        | grep -Eo 'https://[^"]+cruiser-[0-9.]+\.zip' | head -n 1 || true)"
    if [[ -z "${cruiser_url}" ]]; then
        echo -e "${RED}Could not resolve latest Cruiser Desktop .zip URL from GitHub.${NC}"
        return 1
    fi

    echo "Cruiser Desktop: ${cruiser_url}"
    (
        cd "${cruiser_dir}"
        run_cmd wget -c -O cruiser.zip "${cruiser_url}"
        extract_zip cruiser.zip
    )

    echo "Downloading OpenAndroMaps Elevate render theme..."
    (
        cd "${themes_dir}"
        run_cmd wget -c -O Elevate.zip "https://www.openandromaps.org/wp-content/users/tobias/Elevate.zip"
        extract_zip Elevate.zip
    )

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Create launcher %s/run-cruiser.sh\n' "${MAP_DIR}"
    else
        cat <<EOF > "${MAP_DIR}/run-cruiser.sh"
#!/usr/bin/env bash
set -euo pipefail
CRUISER_SH="\$(find "${cruiser_dir}" -maxdepth 2 -name 'cruiser.sh' | head -n 1)"
if [[ -n "\${CRUISER_SH}" ]]; then
    cd "\$(dirname "\${CRUISER_SH}")"
    exec bash ./cruiser.sh "\$@"
fi
JAR_FILE="\$(find "${cruiser_dir}" -maxdepth 2 -name '*cruiser*.jar' | head -n 1)"
if [[ -z "\${JAR_FILE}" ]]; then
    echo "Cruiser JAR not found in ${cruiser_dir}" >&2
    exit 1
fi
cd "\$(dirname "\${JAR_FILE}")"
exec java -Xmx1024m -jar "\$(basename "\${JAR_FILE}")" "\$@"
EOF
        chmod +x "${MAP_DIR}/run-cruiser.sh"
        echo -e "${GREEN}Cruiser Desktop ready! Launch on desktop with: ${MAP_DIR}/run-cruiser.sh${NC}"
        echo -e "${CYAN}  Load Mapsforge .map files from: ${MAP_DIR}${NC}"
        echo -e "${CYAN}  Load Elevate theme XML from:    ${themes_dir}/Elevate.xml${NC}"
    fi
}

install_map_apps() {
    echo -e "\n${YELLOW}=== Installing Offline Map Viewers & Converters (${#MAP_APPS_PKGS[@]} APT pkgs + Cruiser) ===${NC}"
    apt_update_once
    run_cmd "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${MAP_APPS_PKGS[@]}"
    download_cruiser_desktop || echo -e "${YELLOW}[WARN] Cruiser Desktop download skipped/failed; retry with --download-cruiser.${NC}"
    echo -e "${GREEN}Offline map apps installed!${NC}"
    echo -e "${CYAN}  - Open Mapsforge .map:  ${MAP_DIR}/run-cruiser.sh (Java Cruiser + Elevate theme)${NC}"
    echo -e "${CYAN}  - Open Geofabrik .pbf:  qgis ~/offline_maps/taiwan-latest.osm.pbf${NC}"
    echo -e "${CYAN}  - Convert .pbf->Navit:  $0 --convert-navit ~/offline_maps/taiwan-latest.osm.pbf${NC}"
    echo -e "${CYAN}  - Organic Maps (64bit): flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo && flatpak install -y flathub app.organicmaps.desktop${NC}"
}

convert_pbf_to_navit() {
    local pbf_file="$1"
    if [[ ! -f "${pbf_file}" ]]; then
        echo -e "${RED}File not found: ${pbf_file}${NC}"
        return 1
    fi
    if [[ "${DRY_RUN}" != "true" ]] && ! command -v maptool >/dev/null 2>&1; then
        echo -e "${RED}'maptool' is not installed. Run: sudo $0 --install-map-apps${NC}"
        return 1
    fi
    local out_bin="${pbf_file%.osm.pbf}.bin"
    echo -e "${YELLOW}Converting ${pbf_file} -> ${out_bin} for Navit...${NC}"
    run_cmd maptool --protobuf -i "${pbf_file}" "${out_bin}"
    echo -e "${GREEN}Navit binary map generated: ${out_bin}${NC}"
    echo -e "${CYAN}Add to ~/.navit/navit.xml inside <mapset>: <map type=\"binfile\" enabled=\"yes\" data=\"${out_bin}\" />${NC}"
}

# ------------------------------------------------------------------------------
# 4. Kiwix Offline Knowledge Base (.zim) Downloader
# ------------------------------------------------------------------------------
fetch_latest_zim() {
    local base_url="$1"
    local prefix="$2"
    local label="$3"

    echo -e "${CYAN}Resolving latest ${label} archive from ${base_url}...${NC}"
    local filename
    filename="$(curl -fsSL --max-time 20 "${base_url}" | grep -Eo "${prefix}[0-9]{4}-[0-9]{2}\.zim" | sort -u | tail -n 1 || true)"
    if [[ -z "${filename}" ]]; then
        echo -e "${RED}Could not find matching ZIM archive (${prefix}*.zim) at ${base_url}.${NC}"
        return 1
    fi

    echo -e "${GREEN}Downloading ${filename} to ${ZIM_DIR}...${NC}"
    (
        cd "${ZIM_DIR}"
        run_cmd wget -c "${base_url}${filename}"
    )
    echo -e "${GREEN}Saved: ${ZIM_DIR}/${filename}${NC}"
}

download_zim_by_id() {
    local id="$1"
    ensure_dirs
    case "${id}" in
        zh-med)     fetch_latest_zim "https://download.kiwix.org/zim/wikipedia/" "wikipedia_zh_medicine_maxi_" "Wikipedia Medicine (ZH)" ;;
        en-med)     fetch_latest_zim "https://download.kiwix.org/zim/wikipedia/" "wikipedia_en_medicine_maxi_" "Wikipedia Medicine (EN)" ;;
        zh-wiki)    fetch_latest_zim "https://download.kiwix.org/zim/wikipedia/" "wikipedia_zh_all_mini_" "Wikipedia ZH Mini" ;;
        ifixit)     fetch_latest_zim "https://download.kiwix.org/zim/ifixit/" "ifixit_en_all_" "iFixit Repair Guides" ;;
        appropedia) fetch_latest_zim "https://download.kiwix.org/zim/other/" "appropedia_en_all_maxi_" "Appropedia Off-Grid Tech" ;;
        wikivoyage) fetch_latest_zim "https://download.kiwix.org/zim/wikivoyage/" "wikivoyage_en_all_maxi_" "Wikivoyage Offline Guide" ;;
        essentials)
            download_zim_by_id zh-med
            download_zim_by_id appropedia
            ;;
        *)
            echo -e "${RED}Invalid ZIM ID '${id}'. Valid: zh-med, en-med, zh-wiki, ifixit, appropedia, wikivoyage, essentials${NC}"
            return 1
            ;;
    esac
}

download_zim_library() {
    ensure_dirs
    echo -e "\n${CYAN}=== Kiwix Offline Knowledge Base (.zim) Downloader ===${NC}"
    echo "1) Wikipedia Medicine (中文醫療百科 - wikipedia_zh_medicine_maxi)"
    echo "2) Wikipedia Medicine (English Medical Encyclopedia - wikipedia_en_medicine_maxi)"
    echo "3) Wikipedia 中文維基精簡版 (wikipedia_zh_all_mini)"
    echo "4) iFixit Repair Guides (離線硬體/家電維修手冊 - ifixit_en_all)"
    echo "5) Appropedia Off-Grid Tech (水淨化/太陽能/防災工程 - appropedia_en_all_maxi)"
    echo "6) Wikivoyage Offline World Guide (離線地理/交通/急救指南 - wikivoyage_en_all_maxi)"
    echo "7) Essentials bundle (中文醫療百科 + Appropedia 防災工程)"
    echo "0) Back to main menu"
    read -r -p "Select ZIM archive [0-7]: " zchoice

    case "${zchoice}" in
        1) download_zim_by_id zh-med ;;
        2) download_zim_by_id en-med ;;
        3) download_zim_by_id zh-wiki ;;
        4) download_zim_by_id ifixit ;;
        5) download_zim_by_id appropedia ;;
        6) download_zim_by_id wikivoyage ;;
        7) download_zim_by_id essentials ;;
        0) return 0 ;;
        *) echo -e "${RED}Invalid selection.${NC}"; return 1 ;;
    esac
}

# ------------------------------------------------------------------------------
# 5. Asia Offline Map Downloader (Taiwan & Japan)
# ------------------------------------------------------------------------------
download_map_by_id() {
    local id="$1"
    ensure_dirs
    (
        cd "${MAP_DIR}"
        case "${id}" in
            tw-pbf)
                echo -e "${CYAN}[+] Downloading Taiwan OSM vector (.osm.pbf, ~315 MB) -> for QGIS / Navit maptool...${NC}"
                run_cmd wget -c https://download.geofabrik.de/asia/taiwan-latest.osm.pbf
                ;;
            jp-pbf)
                echo -e "${CYAN}[+] Downloading Japan OSM vector (.osm.pbf, ~2.4 GB) -> for QGIS / Navit maptool...${NC}"
                run_cmd wget -c https://download.geofabrik.de/asia/japan-latest.osm.pbf
                ;;
            tw-map)
                echo -e "${CYAN}[+] Downloading Taiwan OpenAndroMaps Mapsforge (.map, ~154 MB) -> for Cruiser / OsmAnd...${NC}"
                run_cmd wget -c https://ftp.gwdg.de/pub/misc/openstreetmap/openandromaps/mapsV5/asia/Taiwan.zip
                extract_zip Taiwan.zip
                ;;
            jp-map)
                echo -e "${CYAN}[+] Downloading Japan OpenAndroMaps Mapsforge (.map, ~1.5 GB) -> for Cruiser / OsmAnd...${NC}"
                run_cmd wget -c https://ftp.gwdg.de/pub/misc/openstreetmap/openandromaps/mapsV5/asia/Japan.zip
                extract_zip Japan.zip
                ;;
            all-tw)
                download_map_by_id tw-pbf
                download_map_by_id tw-map
                ;;
            all)
                download_map_by_id tw-pbf
                download_map_by_id tw-map
                download_map_by_id jp-map
                download_map_by_id jp-pbf
                ;;
            *)
                echo -e "${RED}Invalid map ID '${id}'. Valid: tw-pbf, jp-pbf, tw-map, jp-map, all-tw, all${NC}"
                return 1
                ;;
        esac
    )
    echo -e "${GREEN}Maps saved in: ${MAP_DIR}${NC}"
}

download_maps() {
    ensure_dirs
    echo -e "\n${CYAN}=== 亞洲離線圖資下載選單 ===${NC}"
    echo "1) 下載台灣 OSM 向量圖資 (Geofabrik .osm.pbf, 約 315MB - 適用 QGIS / Navit maptool)"
    echo "2) 下載日本 OSM 向量圖資 (Geofabrik .osm.pbf, 約 2.4GB - 適用 QGIS / Navit maptool)"
    echo "3) 下載台灣 Mapsforge 離線圖磚 (.map 壓縮包, 約 154MB - 適用 Cruiser / OsmAnd)"
    echo "4) 下載日本 Mapsforge 離線圖磚 (.map 壓縮包, 約 1.5GB - 適用 Cruiser / OsmAnd)"
    echo "5) 一次下載台灣全部圖資 (OSM .pbf + Mapsforge .map)"
    echo "6) 一次下載台灣 + 日本全部圖資 (全部 4 份)"
    echo "7) 安裝開啟地圖的 App (Cruiser Desktop + Elevate + QGIS + Navit/maptool + Marble + QMapShack)"
    echo "0) 返回主選單"
    read -r -p "請選擇 [0-7]: " mchoice

    case "${mchoice}" in
        1) download_map_by_id tw-pbf ;;
        2) download_map_by_id jp-pbf ;;
        3) download_map_by_id tw-map ;;
        4) download_map_by_id jp-map ;;
        5) download_map_by_id all-tw ;;
        6) download_map_by_id all ;;
        7) install_map_apps ;;
        0) return 0 ;;
        *) echo -e "${RED}Invalid selection.${NC}"; return 1 ;;
    esac
}

# ------------------------------------------------------------------------------
# 6. PortaPack H1 / HackRF Mayhem Firmware Flasher
# ------------------------------------------------------------------------------
flash_mayhem_firmware() {
    echo -e "\n${YELLOW}=== PortaPack H1 / HackRF Mayhem Firmware Flasher ===${NC}"
    echo "Connect HackRF / PortaPack via USB before proceeding."
    read -r -p "Mayhem version tag (e.g. v2.4.0, or press Enter for latest): " mver

    local work_dir pkg_url
    work_dir="$(mktemp -d)"
    trap 'rm -rf "${work_dir}"' RETURN

    if [[ -z "${mver}" ]]; then
        echo "Fetching latest Mayhem firmware release URL..."
        pkg_url="$(curl -fsSL https://api.github.com/repos/portapack-mayhem/mayhem-firmware/releases/latest \
            | grep -Eo 'https://[^"]+FIRMWARE_mayhem_[^"]+\.zip' | head -n 1 || true)"
        if [[ -z "${pkg_url}" ]]; then
            pkg_url="$(curl -fsSL https://api.github.com/repos/portapack-mayhem/mayhem-firmware/releases/latest \
                | grep -Eo 'https://[^"]+mayhem[^"]+\.(zip|tar\.xz)' | head -n 1 || true)"
        fi
    else
        [[ "${mver}" == v* ]] || mver="v${mver}"
        pkg_url="https://github.com/portapack-mayhem/mayhem-firmware/releases/download/${mver}/FIRMWARE_mayhem_${mver}.zip"
    fi

    if [[ -z "${pkg_url}" ]]; then
        echo -e "${RED}Could not resolve Mayhem firmware download URL.${NC}"
        return 1
    fi

    echo "Downloading: ${pkg_url}"
    (
        cd "${work_dir}"
        if [[ "${pkg_url}" == *.zip ]]; then
            run_cmd wget -O mayhem.zip "${pkg_url}"
            run_cmd unzip -o mayhem.zip
        else
            run_cmd wget -O mayhem.tar.xz "${pkg_url}"
            run_cmd tar -xvf mayhem.tar.xz
        fi

        if [[ "${DRY_RUN}" == "true" ]]; then
            printf '[DRY-RUN] Flash extracted Mayhem .bin via hackrf_spiflash\n'
            return 0
        fi

        if [[ -f ./flash_portapack_mayhem.sh ]]; then
            chmod +x ./flash_portapack_mayhem.sh
            ./flash_portapack_mayhem.sh
        else
            bin_file="$(find . -name '*.bin' | head -n 1 || true)"
            if [[ -n "${bin_file}" ]]; then
                hackrf_spiflash -w "${bin_file}"
            else
                echo -e "${RED}Error: No firmware .bin file found in archive.${NC}"
                return 1
            fi
        fi
    )
    echo -e "${GREEN}Mayhem firmware flashing finished. Replug USB to reboot device.${NC}"
}

# ------------------------------------------------------------------------------
# 7. Orange Pi Zero OpenWrt MicroSD Flasher
# ------------------------------------------------------------------------------
flash_openwrt_sd() {
    ensure_dirs
    echo -e "\n${YELLOW}=== Orange Pi Zero OpenWrt SD Card Flasher ===${NC}"
    local img_url="https://downloads.openwrt.org/releases/24.10.3/targets/sunxi/cortexa7/openwrt-24.10.3-sunxi-cortexa7-xunlong_orangepi-zero-ext4-sdcard.img.gz"
    local img_file="${TOOLS_DIR}/openwrt-orangepi-zero-24.10.3.img.gz"

    if [[ ! -f "${img_file}" ]]; then
        echo "[+] Downloading OpenWrt 24.10.3 image..."
        run_cmd wget -O "${img_file}" "${img_url}"
    fi

    echo -e "\nAvailable block devices:"
    lsblk -d -o NAME,SIZE,MODEL,TRAN

    echo -e "\n${RED}WARNING: Select ONLY an external USB card reader (e.g. sda, sdb). Never select mmcblk0!${NC}"
    read -r -p "Target device name (e.g. sda): " tgt_dev

    local dev_path="/dev/${tgt_dev}"
    local root_disk
    root_disk="$(lsblk -no pkname "$(findmnt -no SOURCE /)" 2>/dev/null || true)"

    if [[ -z "${tgt_dev}" || ! -b "${dev_path}" || "${tgt_dev}" == "mmcblk0" || "${tgt_dev}" == "${root_disk}" ]]; then
        echo -e "${RED}Invalid target device or root system disk detected. Operation cancelled!${NC}"
        return 1
    fi

    read -r -p "ALL DATA ON ${dev_path} WILL BE ERASED. Continue? (y/N): " confirm
    if [[ "${confirm}" =~ ^[Yy]$ ]]; then
        run_cmd "${SUDO[@]}" umount "${dev_path}"* 2>/dev/null || true
        if [[ "${DRY_RUN}" == "true" ]]; then
            printf '[DRY-RUN] gzip -dc %s | pv | sudo dd of=%s bs=4M conv=fsync status=none\n' "${img_file}" "${dev_path}"
        else
            gzip -dc "${img_file}" | pv | "${SUDO[@]}" dd of="${dev_path}" bs=4M conv=fsync status=none
            sync
        fi
        echo -e "${GREEN}Flashing complete! Safely remove the MicroSD card for Orange Pi Zero.${NC}"
    else
        echo "Cancelled."
    fi
}

start_kiwix() {
    ensure_dirs
    echo -e "\n${YELLOW}Starting Kiwix offline knowledge server on port 8080...${NC}"
    shopt -s nullglob
    local zims=("${ZIM_DIR}"/*.zim)
    shopt -u nullglob

    if [[ ${#zims[@]} -eq 0 ]]; then
        echo -e "${RED}No .zim files found in ${ZIM_DIR}. Use the Kiwix ZIM Downloader first.${NC}"
        return 1
    fi

    run_cmd kiwix-serve --port=8080 --daemon "${zims[@]}"
    echo -e "${GREEN}Kiwix server started: http://<raspberry-pi-ip>:8080${NC}"
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --install-all)         MODE="install-all"; shift ;;
            --install-full)        MODE="install-full"; shift ;;
            --install-extras)      MODE="install-extras"; shift ;;
            --install-rf-extra)    MODE="install-rf-extra"; shift ;;
            --install-comms-extra) MODE="install-comms-extra"; shift ;;
            --install-ops-extra)   MODE="install-ops-extra"; shift ;;
            --install-map-apps)    MODE="install-map-apps"; shift ;;
            --download-cruiser)    MODE="download-cruiser"; shift ;;
            --download-maps)       MODE="download-maps"; MAP_SELECT="$2"; shift 2 ;;
            --download-zim)        MODE="download-zim"; ZIM_SELECT="$2"; shift 2 ;;
            --convert-navit)       MODE="convert-navit"; CONVERT_PBF="$2"; shift 2 ;;
            --configure-swap)      MODE="configure-swap"; shift ;;
            --start-kiwix)         MODE="start-kiwix"; shift ;;
            --list-apps)           MODE="list-apps"; shift ;;
            --dry-run)             DRY_RUN="true"; shift ;;
            -h|--help)             usage; exit 0 ;;
            *)                     echo -e "${RED}Unknown option: $1${NC}" >&2; usage; exit 1 ;;
        esac
    done
}

interactive_menu() {
    ensure_dirs
    while true; do
        echo -e "\n${CYAN}================================================================${NC}"
        echo -e "${CYAN}${BOLD}     Raspberry Pi Off-Grid Survival, Comms & SDR Hub            ${NC}"
        echo -e "${CYAN}================================================================${NC}"
        echo " 1) Core automated setup (2GB Swap + Survival/Comms + Meshtastic + SDR)"
        echo " 2) FULL survival suite (Core + All 49 Extra RF/Mesh/Recovery apps)"
        echo " 3) Install Extra Survival Profiles (RF / Mesh-Comms / Recovery-Ops)"
        echo " 4) Download Kiwix Offline ZIM Libraries (Medical, iFixit, Appropedia...)"
        echo " 5) Start Kiwix offline knowledge server (Port 8080)"
        echo " 6) Download Asia offline maps (Taiwan / Japan)"
        echo " 7) Flash PortaPack H1 / HackRF Mayhem firmware"
        echo " 8) Flash Orange Pi Zero OpenWrt image to MicroSD"
        echo " 9) Configure Swap only (2048 MB)"
        echo "10) List all included survival apps"
        echo " 0) Exit"
        echo -e "${CYAN}----------------------------------------------------------------${NC}"
        read -r -p "Select option [0-10]: " opt

        case "${opt}" in
            1) configure_swap; install_survival_system ;;
            2) configure_swap; install_survival_system; install_all_extras ;;
            3)
                echo -e "\n${CYAN}--- Extra Survival App Profiles ---${NC}"
                echo "1) Advanced RF & Ham Radio (rtl-433, readsb, wsjtx, js8call, pat, chirp...)"
                echo "2) Mesh, Voice & Air-Gapped Comms (batctl, mumble, syncthing, tor, qrencode...)"
                echo "3) Offline Docs, Recovery & Diagnostics (testdisk, gddrescue, borg, nmap, pass...)"
                echo "4) All 3 Extra Profiles"
                read -r -p "Select profile [1-4]: " pchoice
                case "${pchoice}" in
                    1) install_rf_extra ;;
                    2) install_comms_extra ;;
                    3) install_ops_extra ;;
                    4) install_all_extras ;;
                    *) echo -e "${RED}Invalid profile.${NC}" ;;
                esac
                ;;
            4) download_zim_library || true ;;
            5) start_kiwix || true ;;
            6) download_maps || true ;;
            7) flash_mayhem_firmware || true ;;
            8) flash_openwrt_sd || true ;;
            9) configure_swap ;;
            10) list_apps ;;
            0) echo "Exiting."; exit 0 ;;
            *) echo -e "${RED}Invalid option.${NC}" ;;
        esac
    done
}

main() {
    parse_args "$@"
    case "${MODE}" in
        install-all)         configure_swap; install_survival_system ;;
        install-full)        configure_swap; install_survival_system; install_all_extras ;;
        install-extras)      install_all_extras ;;
        install-rf-extra)    install_rf_extra ;;
        install-comms-extra) install_comms_extra ;;
        install-ops-extra)   install_ops_extra ;;
        install-map-apps)    install_map_apps ;;
        download-cruiser)    download_cruiser_desktop ;;
        download-maps)       download_map_by_id "${MAP_SELECT}" ;;
        download-zim)        download_zim_by_id "${ZIM_SELECT}" ;;
        convert-navit)       convert_pbf_to_navit "${CONVERT_PBF}" ;;
        configure-swap)      configure_swap ;;
        start-kiwix)         start_kiwix ;;
        list-apps)           list_apps ;;
        menu)                interactive_menu ;;
    esac
}

main "$@"
