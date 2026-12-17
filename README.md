# RPi_K8S

Modernized, idempotent automation scripts for building **Raspberry Pi & Linux Kubernetes clusters** (`kubeadm` v1.37 + `containerd` and lightweight **K3s**), installing **AI coding CLIs & agents**, provisioning **Windows dev workstations / L2TP VPNs**, and configuring **AWS EC2 Security Groups**.

## Repository Structure

```text
RPi_K8S/
├── setup.sh                   # Unified interactive launcher for all toolkits
├── .github/workflows/ci.yml   # Automated CI: LF check, bash -n, ShellCheck, py_compile, PowerShell AST
├── k8s/
│   ├── common.sh              # Shared helpers (swap, sysctl, containerd, RPi cgroups, kubeconfig, Flannel CNI)
│   ├── rpi-kubeadm.sh         # Raspberry Pi OS (Bookworm/Trixie) & Ubuntu on RPi kubeadm setup
│   ├── debian-kubeadm.sh      # Ubuntu (22.04/24.04/26.04) & Debian (12/13) server kubeadm setup
│   ├── rhel-kubeadm.sh        # Rocky Linux / AlmaLinux / RHEL / CentOS Stream 9+ kubeadm setup
│   └── install-k3s.sh         # Lightweight K3s installer (server/agent/HA/uninstall) for RPi & Linux
├── tools/
│   ├── ai-tools.sh            # Official installers for Gemini CLI, Codex, OpenCode, Pi, OpenClaw, Antigravity, Vibe, Hermes, VS Code, Cline
│   ├── ltfs-tape.sh           # LTFS build dependencies + SCSI/tape drive utilities (mt-st, sg3-utils, lsscsi, fuse3)
│   ├── plume-impactor.sh      # PlumeImpactor (dev.khcrysalis.PlumeImpactor) Flatpak/Flathub iOS sideloading installer & runner
│   ├── rpi-airplay-uxplay.sh  # AirPlay Receiver: UxPlay (Mirroring + Audio) & Shairport-Sync (APT + armhf source build)
│   ├── rpi-desktop-essentials.sh # Chromium, CJK fonts/fcitx5-chewing, btop/nvme/smart/tape/net diagnostics, dev tools & Docker
│   ├── rpi-healthcheck.sh     # Non-destructive RPi healthcheck (power/throttling, cgroups, APT, USB SDR/Modem/Tape, offline data)
│   ├── rpi-led-heartbeat.sh   # Raspberry Pi onboard ACT/PWR LED heartbeat, stealth & restore manager (live + config.txt)
│   ├── rpi-mpt3sas.sh         # Broadcom/LSI SAS HBA (mpt3sas + scsi_transport_sas + raid_class + st/sg) kernel module builder
│   ├── rpi-mtk-root.sh        # MediaTek Android USB root toolkit (mtkclient BROM backup/unlock + native ARM64 Magisk patcher)
│   ├── rpi-remote-desktop.sh  # Raspberry Pi / Debian / Ubuntu RDP (xrdp) + VNC (wayvnc) manager with Wayland/DRM fixes
│   ├── rpi-survival-rf.sh     # Raspberry Pi Off-Grid Survival, Comms, SDR/PortaPack, Offline Maps, Kiwix ZIMs & OpenWrt flasher
│   ├── rtw88-wifi-fix.sh      # Realtek rtw88 PCIe Wi-Fi (RTL8821CE/8822CE) Deep PS, LPS & BIOS ASPM/L1SS fix
│   ├── survival-board/        # Zero-dependency offline emergency HTML portal (auto-deployed to lighttpd)
│   ├── telephony-modem.sh     # Conexant CX93010 Serial, HylaFAX (Server/Client/Dual-Port), mgetty-voice & Asterisk PJSIP PBX
│   └── cx93010_auto_dial.py   # Python pyserial CX93010 voice auto-dialer, AT tester & WAV (AT+VTX) streamer
├── windows/
│   ├── setup-workstation.ps1  # Winget workstation provisioning + WSL2 Ubuntu setup
│   └── setup-l2tp-vpn.ps1     # Parameterized Windows L2TP/IPsec VPN configuration
├── aws/
│   └── configure-sg.sh        # Safe, parameterized AWS EC2 Security Group helper
├── .gitattributes             # Enforces LF for *.sh and CRLF for *.ps1
└── .gitignore
```

---

## Quickstart

```bash
# Run unified launcher menu
bash setup.sh

# Run non-destructive system & readiness healthcheck (no sudo needed)
bash tools/rpi-healthcheck.sh
```

## 1. Kubernetes Setup (`k8s/`)

### Option A: Lightweight K3s (Recommended for Raspberry Pi)

K3s bundles `containerd`, Flannel, and CoreDNS with low memory overhead — ideal for Raspberry Pi 4/5 nodes.

```bash
# Control-plane server
sudo bash k8s/install-k3s.sh --role server --hostname rpi-k3s-1

# Optional HA (embedded etcd) without bundled Traefik
sudo bash k8s/install-k3s.sh --role server --cluster-init --disable-traefik

# Join a worker node (get the token from the server output or /var/lib/rancher/k3s/server/node-token)
sudo bash k8s/install-k3s.sh \
  --role agent \
  --hostname rpi-k3s-2 \
  --server-url https://<SERVER_IP>:6443 \
  --token <NODE_TOKEN>

# Uninstall K3s
sudo bash k8s/install-k3s.sh --uninstall
```

> **Note (Raspberry Pi):** If memory cgroups (`cgroup_memory=1 cgroup_enable=memory`) are not yet enabled in `/boot/firmware/cmdline.txt` (or `/boot/cmdline.txt`), the script updates the file and asks you to reboot before continuing.

### Option B: Standard `kubeadm` Cluster (`v1.37` + `containerd` + Flannel)

All `kubeadm` scripts configure:
- Swap disabled (including `dphys-swapfile` / `rpi-swap` on Raspberry Pi OS)
- Kernel modules (`overlay`, `br_netfilter`) and `sysctl` forwarding rules
- `containerd` with `SystemdCgroup = true`
- Official community package repository (`pkgs.k8s.io/core:/stable:/v1.37/`)
- Flannel CNI (`10.244.0.0/16`) and non-root `~/.kube/config`

#### Raspberry Pi OS / Ubuntu on RPi
```bash
# Control plane (add --allow-scheduling for single-node/homelab clusters)
sudo bash k8s/rpi-kubeadm.sh --hostname rpi-cp1 --role control-plane --allow-scheduling

# Worker node (optional --with-hardware-tools installs i2c-tools, ipmitool, python3-venv)
sudo bash k8s/rpi-kubeadm.sh --hostname rpi-worker1 --role worker --with-hardware-tools
```

#### Ubuntu / Debian Servers
```bash
# Control plane
sudo bash k8s/debian-kubeadm.sh --role control-plane --with-ops-tools

# Worker node
sudo bash k8s/debian-kubeadm.sh --role worker --join "kubeadm join <IP>:6443 --token <TOKEN> --discovery-token-ca-cert-hash sha256:<HASH>"
```

#### Rocky Linux / AlmaLinux / RHEL / CentOS Stream 9+
```bash
# Control plane (automatically sets SELinux permissive & opens required firewalld ports)
sudo bash k8s/rhel-kubeadm.sh --role control-plane

# Worker node
sudo bash k8s/rhel-kubeadm.sh --role worker
```

Pass `--k8s-version v1.36` (or any supported minor branch on `pkgs.k8s.io`) to target a different Kubernetes minor version, or `--cni none --pod-cidr <CIDR>` if you plan to install Calico or Cilium yourself.

---

## 2. AI Coding & Agent Tools (`tools/ai-tools.sh`)

Installs verified official CLI packages and editors on Linux, WSL2, or macOS without broken flags or placeholder packages.

```bash
# View all supported tools and install methods
bash tools/ai-tools.sh --list

# One-command Google Antigravity (CLI + Desktop IDE) + Gemini CLI bundle
bash tools/ai-tools.sh --antigravity-gemini

# One-command Anthropic Claude Code + OpenAI Codex / ChatGPT bundle
bash tools/ai-tools.sh --claude-chatgpt

# Install specific tools
bash tools/ai-tools.sh --only gemini,claude,codex,opencode,antigravity,antigravity-ide,cline

# Preview commands without installing
bash tools/ai-tools.sh --all --dry-run

# Install everything
bash tools/ai-tools.sh --all
```

Included tools:
| Name | Tool | Install Source |
| :--- | :--- | :--- |
| `gemini` | Google Gemini CLI | `npm install -g @google/gemini-cli` |
| `claude` | Anthropic Claude Code CLI (+ Claude Web App shortcut) | `https://claude.ai/install.sh` |
| `codex` (`chatgpt`) | OpenAI Codex / ChatGPT CLI (+ ChatGPT Web App shortcut) | `npm install -g @openai/codex` |
| `opencode` | OpenCode | `https://opencode.ai/install` |
| `pi` | Pi Coding Agent | `npm install -g --ignore-scripts @earendil-works/pi-coding-agent` |
| `openclaw` | OpenClaw | `https://openclaw.ai/install.sh` |
| `antigravity` | Google Antigravity CLI (`agy`) | `https://antigravity.google/cli/install.sh` |
| `antigravity-ide` | Google Antigravity Desktop IDE (`antigravity`) | Official Google APT repo (`antigravity-debian`, `amd64`/`arm64`) |
| `vibe` | Mistral Vibe CLI | `https://mistral.ai/vibe/install.sh` |
| `hermes` | Nous Research Hermes Agent | `https://hermes-agent.nousresearch.com/install.sh` |
| `vscode` | Visual Studio Code | Official Microsoft APT repository |
| `cline` | Cline VS Code Extension | `code --install-extension saoudrizwan.claude-dev` |

### LTFS & Tape Drive Toolkit (`tools/ltfs-tape.sh`)

Installs LTFS compilation dependencies (`git`, `build-essential`, `automake`, `autoconf`, `libtool`, `pkg-config`, `libfuse-dev`, `uuid-dev`, `libxml2-dev`, `libsnmp-dev`, `libicu-dev`) and Linux SCSI/tape utilities (`mt-st`, `sg3-utils`, `lsscsi`, `fuse3`).

```bash
# Install all LTFS build deps and SCSI/tape utilities
sudo bash tools/ltfs-tape.sh --install

# Inspect connected SCSI / tape devices (/dev/sgX, /dev/nst0)
bash tools/ltfs-tape.sh --status

# Build Broadcom/LSI SAS HBA driver (mpt3sas) — blacklisted at boot by default for safe RPi PCIe startup
sudo bash tools/rpi-mpt3sas.sh --install --enable-pcie
# Load mpt3sas + st + sg safely AFTER boot & inspect LTO tape drive
sudo bash tools/rpi-mpt3sas.sh --load
bash tools/rpi-mpt3sas.sh --status
```

### Off-Grid Survival & RF Core Toolkit (`tools/rpi-survival-rf.sh`)

Interactive menu and modular installer for Raspberry Pi (ARMv7 / ARM64) covering **101 Debian-verified off-grid survival apps**, plus an auto-updating **Kiwix ZIM offline library downloader** (Medical ZH/EN, Wikipedia ZH, iFixit, Appropedia, Wikivoyage), Taiwan/Japan offline maps, PortaPack H1 Mayhem firmware flashing, and Orange Pi Zero OpenWrt MicroSD flashing.

```bash
# Launch interactive menu
bash tools/rpi-survival-rf.sh

# List all categorized survival apps
bash tools/rpi-survival-rf.sh --list-apps

# Core setup (2GB swap + core survival/RF apps + udev rules)
sudo bash tools/rpi-survival-rf.sh --install-all

# Full suite (Core + all 49 extra RF/Ham, Mesh/Voice/Tor, and Recovery/Security apps)
sudo bash tools/rpi-survival-rf.sh --install-full

# Or install individual extra survival profiles
sudo bash tools/rpi-survival-rf.sh --install-rf-extra      # rtl-433, readsb, wsjtx, js8call, qsstv, pat, xastir, chirp, hamlib, SoapySDR
sudo bash tools/rpi-survival-rf.sh --install-comms-extra   # batctl, mumble-server, weechat, syncthing, tor, onionshare-cli, magic-wormhole, qrencode, zbar, gammu
sudo bash tools/rpi-survival-rf.sh --install-ops-extra     # testdisk/photorec, gddrescue, smartmontools, borg, restic, nmap, wavemon, pass, oathtool, paperkey, espeak-ng, yt-dlp
sudo bash tools/rpi-survival-rf.sh --install-map-apps      # Cruiser Desktop (Mapsforge .map) + Elevate theme, QGIS (.osm.pbf), Navit + maptool, Marble, QMapShack, Viking, GpsPrune

# Download Taiwan & Japan offline maps + Cruiser Desktop without sudo
bash tools/rpi-survival-rf.sh --download-cruiser
bash tools/rpi-survival-rf.sh --download-maps all          # tw-pbf, jp-pbf, tw-map, jp-map, all-tw, or all
bash tools/rpi-survival-rf.sh --convert-navit ~/offline_maps/taiwan-latest.osm.pbf

# Preview any mode without modifying the system
bash tools/rpi-survival-rf.sh --install-full --dry-run
```

### Conexant CX93010 Modem, HylaFAX & Asterisk VoIP (`tools/telephony-modem.sh`, `tools/cx93010_auto_dial.py`)

Installs and configures serial AT debugging (`minicom`, `picocom`, `screen`, `python3-serial`, `sox`), **HylaFAX** fax server/remote client (including dual-port `ttyACM0`/`ttyACM1` guidance), **mgetty-voice**, and **Asterisk PJSIP PBX** (native APT on Ubuntu/Debian 12, or multi-arch `andrius/asterisk:stable` Docker container with `--network host` on Debian 13 Trixie).

```bash
# Check connected USB modems (/dev/ttyACM*), dialout group, and installed tools
bash tools/telephony-modem.sh --status

# Install full telephony stack (Serial/pyserial + HylaFAX Server + mgetty-voice + Asterisk)
sudo bash tools/telephony-modem.sh --install-all

# Or install individual components
sudo bash tools/telephony-modem.sh --install-serial
sudo bash tools/telephony-modem.sh --install-hylafax-client --fax-server 192.168.1.100
sudo bash tools/telephony-modem.sh --install-asterisk --configure-asterisk
bash tools/telephony-modem.sh --configure-dual-port

# Test Conexant CX93010 AT commands or place a voice call (optional WAV playback via AT+VTX)
python3 tools/cx93010_auto_dial.py --port /dev/ttyACM0 --at-test
python3 tools/cx93010_auto_dial.py --port /dev/ttyACM0 --number 0912345678 --duration 15
python3 tools/cx93010_auto_dial.py --port /dev/ttyACM1 --number 0912345678 --wav alert.wav
```

### Raspberry Pi Heartbeat LED (`tools/rpi-led-heartbeat.sh`)

Configures the onboard ACT/PWR LEDs to Linux kernel `heartbeat` (live via `/sys/class/leds` + persistent in `/boot/firmware/config.txt` or `/boot/config.txt`), or switches to `--stealth` (dark mode) / `--restore` (defaults).

```bash
# Check current live LED triggers & config.txt settings (no sudo)
bash tools/rpi-led-heartbeat.sh --status

# Enable green ACT heartbeat LED immediately + persist in config.txt + systemd boot service
sudo bash tools/rpi-led-heartbeat.sh --enable --install-service

# Enable BOTH red (PWR) + green (ACT) heartbeat LEDs live + on boot
sudo bash tools/rpi-led-heartbeat.sh --led both --install-service

# Dark / off-grid stealth mode (disable both ACT and PWR LEDs)
sudo bash tools/rpi-led-heartbeat.sh --stealth

# Restore default Raspberry Pi OS LED behavior (ACT=mmc0, PWR=default-on)
sudo bash tools/rpi-led-heartbeat.sh --restore
```

### AirPlay Receiver: UxPlay + Shairport-Sync (`tools/rpi-airplay-uxplay.sh`)

Installs **UxPlay** (AirPlay Screen Mirroring + Audio) and **Shairport-Sync** (dedicated AirPlay Audio) natively via APT on Debian 12/13 (`arm64` & `armhf` — no `snap` required!), with a `--build-from-source` fallback for older 32-bit `armhf` boards and non-colliding port/name configuration.

```bash
# Check UxPlay, Shairport-Sync, and Avahi mDNS status (no sudo)
bash tools/rpi-airplay-uxplay.sh --status

# Install UxPlay + Shairport-Sync + GStreamer + systemd auto-start on boot
sudo bash tools/rpi-airplay-uxplay.sh --install-all --install-service

# Build latest FDH2/UxPlay from source (useful on older 32-bit armhf Raspberry Pi OS)
sudo bash tools/rpi-airplay-uxplay.sh --build-from-source --install-service
```

### Desktop, CJK Input & Diagnostics Essentials (`tools/rpi-desktop-essentials.sh`)

Installs Chromium (+ l10n), `fonts-noto-cjk`, `fcitx5-chewing`, system/disk/tape monitors (`htop`, `btop`, `iotop`, `ncdu`, `nvme-cli`, `smartmontools`, `lm-sensors`, `lsscsi`, `sg3-utils`, `mt-st`, `mbuffer`), network & transfer tools (`bind9-dnsutils`/`dnsutils`, `mtr-tiny`, `iperf3`, `nmap`, `tcpdump`, `rclone`, `p7zip-full`), dev tools (`vim`, `neovim`, `python3-serial`), and Docker.

```bash
sudo bash tools/rpi-desktop-essentials.sh
```

### Remote Desktop: RDP + VNC Manager (`tools/rpi-remote-desktop.sh`)

Enables and configures both **VNC (`wayvnc` on port `5900`)** and **RDP (`xrdp` + `xorgxrdp` on port `3389`)** on Raspberry Pi OS (Bookworm/Trixie `labwc` Wayland + `lightdm`) and Debian/Ubuntu—automatically adding `xrdp` to `ssl-cert`, clearing `DRMDevice` in `/etc/X11/xrdp/xorg.conf` to avoid black screens, and creating a clean `~/.xsession` unsetting `DBUS_SESSION_BUS_ADDRESS` and `XDG_RUNTIME_DIR` so RDP coexists with an auto-logged-in Wayland desktop.

```bash
# Check active VNC/RDP services, listening ports, and ~/.xsession (no sudo)
bash tools/rpi-remote-desktop.sh --status

# Enable both VNC (5900) and RDP (3389) with Raspberry Pi OS Wayland/DRM fixes
sudo bash tools/rpi-remote-desktop.sh --enable-all

# Enable only VNC or only RDP (optional --desktop rpd-x|xfce|lxde|auto)
sudo bash tools/rpi-remote-desktop.sh --enable-vnc
sudo bash tools/rpi-remote-desktop.sh --enable-rdp --desktop rpd-x

# Preview changes without modifying the system
bash tools/rpi-remote-desktop.sh --enable-all --dry-run

# Stop and disable VNC & RDP services
sudo bash tools/rpi-remote-desktop.sh --disable-all
```

### MediaTek Android USB Root Toolkit (`tools/rpi-mtk-root.sh`)

End-to-end Raspberry Pi / ARM64 Linux USB rooting toolkit for MediaTek Android tablets and phones (verified on **Lenovo Tab M8 (4th Gen) 2024 — `TB301FU`, MT8768/MT6765, Android 13**). Installs `adb`, `fastboot`, `mtkclient` (CLI venv without heavy PySide6), and latest **Magisk APK**; dumps exact stock partitions (`boot`, `init_boot`, `vendor_boot`, `vbmeta*`, `seccfg`, `nvram`, `nvdata`, `proinfo`, `preloader`) over BROM; auto-detects `boot` vs `init_boot` ramdisk layout and patches natively on ARM64 via `libmagiskboot.so` + `boot_patch.sh`; unlocks `seccfg`, wipes `metadata`/`userdata`/`md_udc`, flashes the patched image (plus optional AVB-disabled `vbmeta`), and verifies `su`.

```bash
# Inspect connected USB/ADB devices, host tools, and existing backups (no sudo)
bash tools/rpi-mtk-root.sh --status

# Install adb, fastboot, mtkclient venv, udev rules & latest Magisk APK
sudo bash tools/rpi-mtk-root.sh --install

# Dump exact stock partitions & preloader via MediaTek BROM mode (stops ModemManager safely)
bash tools/rpi-mtk-root.sh --backup

# Auto-detect ramdisk target (boot_a vs init_boot_a), patch natively with Magisk, build AVB-disabled vbmeta
bash tools/rpi-mtk-root.sh --patch

# Unlock bootloader (seccfg), format userdata/metadata/md_udc, flash patched boot & reboot
bash tools/rpi-mtk-root.sh --unlock-and-flash

# Optional: also disable AVB verification in vbmeta_a, or flash it later if stock vbmeta bootloops
bash tools/rpi-mtk-root.sh --flash-vbmeta-disabled

# After Android boots and USB debugging is re-enabled, install Magisk APK & verify su
bash tools/rpi-mtk-root.sh --install-magisk-app
```

### PlumeImpactor — iOS Sideloading via Flatpak (`tools/plume-impactor.sh`)

Sets up **Flatpak**, the official **Flathub** repository (`https://flathub.org/en/setup`), and `usbmuxd`, then installs and runs **PlumeImpactor** (`dev.khcrysalis.PlumeImpactor`) on Linux (Debian/Ubuntu, Fedora, Arch, openSUSE).

```bash
# Check Flatpak, Flathub remote, PlumeImpactor, usbmuxd & connected Apple USB devices (no sudo)
bash tools/plume-impactor.sh --status

# Install Flatpak + usbmuxd, add Flathub, and install dev.khcrysalis.PlumeImpactor
sudo bash tools/plume-impactor.sh --install

# Or install in user scope (when flatpak is already installed)
bash tools/plume-impactor.sh --install --user

# Launch PlumeImpactor (wraps: flatpak run dev.khcrysalis.PlumeImpactor)
bash tools/plume-impactor.sh --run

# Update or preview commands without modifying the system
sudo bash tools/plume-impactor.sh --update
bash tools/plume-impactor.sh --install --dry-run
```

### Realtek `rtw88` PCIe Wi-Fi Fix (`tools/rtw88-wifi-fix.sh`)

Diagnoses and permanently fixes Realtek `rtw88` PCIe Wi-Fi dropouts and `dmesg` spam (`firmware failed to ack driver for leaving Deep Power mode`, `failed to read ASPM, ret=-5`, `firmware failed to leave lps state`, `mac power on failed`, PCIe `header type 7f`)—verified on **Lenovo IdeaPad 81MU (`RTL8821CE [10ec:c821]`, Ubuntu 24.04, kernel 6.16.4)**. Configures `rtw88_core disable_lps_deep=y` + `rtw88_pci disable_aspm=y`, fixes NetworkManager `wifi.powersave = 2` override ordering (`zz-wifi-powersave-off.conf`) + `iw` dispatcher, and installs udev/systemd/resume hooks using `setpci` to clear BIOS-locked PCIe ASPM L0s/L1 and L1.1/L1.2 Substates on both the card and its parent root port.

```bash
# Inspect rtw88 PCIe devices, ASPM/L1SS registers, module params, NM powersave & dmesg
sudo bash tools/rtw88-wifi-fix.sh --status

# Install all persistent fixes (modprobe, NetworkManager, udev, systemd & sleep hook)
sudo bash tools/rtw88-wifi-fix.sh --install

# Preview actions without modifying the system
bash tools/rtw88-wifi-fix.sh --install --dry-run

# Apply runtime ASPM/L1SS and iw power_save off immediately, or uninstall
sudo bash tools/rtw88-wifi-fix.sh --apply-now
sudo bash tools/rtw88-wifi-fix.sh --uninstall
```

---

## 3. Windows Setup (`windows/`)

### Workstation Provisioning (`windows/setup-workstation.ps1`)
Installs core development tools, browsers, utilities (via verified `winget` IDs), and sets up WSL2 + Ubuntu.

```powershell
# Run in an elevated PowerShell prompt for full app + WSL2 setup
.\windows\setup-workstation.ps1

# Preview commands only
.\windows\setup-workstation.ps1 -DryRun

# Install apps only (skip WSL2)
.\windows\setup-workstation.ps1 -SkipWSL
```

### L2TP/IPsec VPN (`windows/setup-l2tp-vpn.ps1`)
Prompts securely for the PSK so credentials are never hardcoded or stored in shell history.

```powershell
.\windows\setup-l2tp-vpn.ps1 -Name 'Home VPN' -ServerAddress 'vpn.example.com' -SplitTunnel -DisableHistory
```

---

## 4. AWS Security Group Helper (`aws/configure-sg.sh`)

Parameterizes EC2 Security Group changes and defaults the CIDR to your current public IP (`/32`) instead of exposing all ports to `0.0.0.0/0`.

```bash
# Open SSH (22) and Kubernetes API (6443) for your current public IP only
bash aws/configure-sg.sh --group-id sg-0123456789abcdef0 --region ap-northeast-1 --preset k8s

# Dry-run custom port
bash aws/configure-sg.sh --group-id sg-0123456789abcdef0 --port 8080 --cidr 203.0.113.5/32 --dry-run
```

---

## Migration from Legacy Files

| Legacy File | Replaced By | Key Improvements |
| :--- | :--- | :--- |
| `fastinstall_k8s_RPi.sh` | `k8s/rpi-kubeadm.sh` & `k8s/install-k3s.sh` | Removed Python 2 / CentOS pip dump & dead `apt.kubernetes.io`; added `containerd` CRI, `pkgs.k8s.io` v1.37, `/boot/firmware/cmdline.txt` cgroup reboot check, and K3s support |
| `fastserver_k8s_Server.sh` & `Server2.sh` | `k8s/debian-kubeadm.sh` | Deduplicated into one clean script; removed conflicting snap/microk8s/docker installs, duplicate `kubeadm init`, and hardcoded `scp` |
| `fastserver_k8s_Server_CentOS.sh` | `k8s/rhel-kubeadm.sh` | Migrated from EOL CentOS 7 (`yum`) to Rocky/Alma/RHEL 9+ (`dnf`), fixed `systemd` cgroup driver, `pkgs.k8s.io` RPM repo, `firewalld`, and modern `control-plane` taint |
| `ai_tools.sh` | `tools/ai-tools.sh` | Replaced placeholders and invalid `--break-system-packages` flags with verified official installers & `--only`/`--dry-run` options |
| `win.ps` | `windows/setup-workstation.ps1` | Fixed `.ps1` extension, corrected winget IDs (`Git.Git`, `OpenJS.NodeJS.LTS`, `OpenVPNTechnologies.OpenVPNConnect`, `AnyDeskSoftwareGmbH.AnyDesk`, `pCloudAG.pCloudDrive`), fixed invalid `-ForegroundColor Windows` |
| `Win_Shell_VPN_con.ps1` | `windows/setup-l2tp-vpn.ps1` | Fixed Unicode en-dash (`–HistorySaveStyle`), parameterized server/name, added secure PSK prompt |
| `AWS.sh` | `aws/configure-sg.sh` | Removed hardcoded SG ID & unsafe `0.0.0.0/0` all-ports default; added presets, auto-detected `/32` CIDR, and idempotency |
