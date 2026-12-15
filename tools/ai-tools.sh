#!/usr/bin/env bash
# Installer for modern AI coding agents, CLI tools, VS Code, and Cline.
# Replaces legacy ai_tools.sh with verified official installers and clean tool selection.

set -euo pipefail

ALL_TOOLS=(
    gemini
    claude
    codex
    opencode
    pi
    openclaw
    antigravity
    antigravity-ide
    vibe
    hermes
    vscode
    cline
)

SELECTED_TOOLS=()
DRY_RUN="false"
SUCCEEDED=()
SKIPPED=()
FAILED=()

log_info()    { printf '[INFO]  %s\n' "$*"; }
log_warn()    { printf '[WARN]  %s\n' "$*" >&2; }
log_error()   { printf '[ERROR] %s\n' "$*" >&2; }
log_success() { printf '[OK]    %s\n' "$*"; }

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Install AI coding CLIs, agents, VS Code, and the Cline extension on Linux/WSL/macOS.

Options:
  --all                     Install all supported tools
  --antigravity-gemini      Install Google Antigravity (CLI + Desktop IDE) & Gemini CLI bundle
  --claude-chatgpt          Install Anthropic Claude Code & OpenAI Codex / ChatGPT bundle
  --only <t1,t2,...>        Comma-separated subset of tools to install
  --list                    List available tools and their official install methods
  --dry-run                 Print install commands without executing them
  -h, --help                Show this help message

Available tools:
  ${ALL_TOOLS[*]} (alias: chatgpt -> codex)

Examples:
  $0 --list
  $0 --antigravity-gemini
  $0 --claude-chatgpt
  $0 --only gemini,claude,codex,antigravity,antigravity-ide
  $0 --all
EOF
}

list_tools() {
    cat <<'EOF'
Available AI & Dev Tools:
  gemini          - Google Gemini CLI           (npm: @google/gemini-cli)
  claude          - Anthropic Claude Code CLI   (https://claude.ai/install.sh + Claude desktop shortcut)
  codex (chatgpt) - OpenAI Codex / ChatGPT CLI  (npm: @openai/codex + ChatGPT desktop shortcut)
  opencode        - OpenCode terminal agent     (https://opencode.ai/install)
  pi              - Pi Coding Agent             (npm: @earendil-works/pi-coding-agent, Node 22+)
  openclaw        - OpenClaw personal AI agent  (https://openclaw.ai/install.sh)
  antigravity     - Google Antigravity CLI      (https://antigravity.google/cli/install.sh)
  antigravity-ide - Google Antigravity IDE      (Official Google APT repo on Debian/Ubuntu amd64/arm64)
  vibe            - Mistral Vibe CLI            (https://mistral.ai/vibe/install.sh)
  hermes          - Nous Research Hermes Agent  (https://hermes-agent.nousresearch.com/install.sh)
  vscode          - Visual Studio Code          (Official Microsoft APT repo on Debian/Ubuntu)
  cline           - Cline VS Code extension     (code --install-extension saoudrizwan.claude-dev)
EOF
}

run_cmd() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] %s\n' "$*"
        return 0
    fi
    "$@"
}

run_pipe_installer() {
    local url="$1"
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] curl -fsSL %s | bash\n' "${url}"
        return 0
    fi
    curl -fsSL "${url}" | bash
}

require_cmd() {
    local cmd="$1"
    if ! command -v "${cmd}" >/dev/null 2>&1; then
        log_warn "Required command '${cmd}' is not installed."
        return 1
    fi
    return 0
}

check_node_min_major() {
    local min_major="$1"
    if ! command -v node >/dev/null 2>&1; then
        return 1
    fi
    local major
    major="$(node -v | sed -E 's/^v([0-9]+).*/\1/')"
    [[ "${major}" -ge "${min_major}" ]]
}

ensure_user_npm_prefix() {
    if [[ "${DRY_RUN}" == "true" ]]; then
        return 0
    fi
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        local prefix
        prefix="$(npm config get prefix 2>/dev/null || true)"
        if [[ -z "${prefix}" || ! -w "${prefix}" ]]; then
            mkdir -p "${HOME}/.local/bin"
            npm config set prefix "${HOME}/.local"
            export PATH="${HOME}/.local/bin:${PATH}"
            if [[ -f "${HOME}/.bashrc" ]] && ! grep -q '\.local/bin' "${HOME}/.bashrc"; then
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> "${HOME}/.bashrc"
            fi
        fi
    fi
}

run_sudo() {
    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        "$@"
    else
        sudo "$@"
    fi
}

ensure_npm() {
    if command -v npm >/dev/null 2>&1; then
        return 0
    fi
    if command -v apt-get >/dev/null 2>&1; then
        log_info "'npm' not found; installing nodejs and npm via APT..."
        run_cmd run_sudo apt-get update
        run_cmd run_sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs npm
        return 0
    fi
    require_cmd npm || return 2
}

create_webapp_desktop_entry() {
    local slug="$1"
    local title="$2"
    local url="$3"
    local browser=""
    for b in google-chrome chromium chromium-browser; do
        if command -v "${b}" >/dev/null 2>&1; then
            browser="$(command -v "${b}")"
            break
        fi
    done
    if [[ -z "${browser}" ]]; then
        return 0
    fi
    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Create desktop launcher ~/.local/share/applications/%s.desktop -> %s --app=%s\n' "${slug}" "${browser}" "${url}"
        return 0
    fi
    local app_dir="${HOME}/.local/share/applications"
    mkdir -p "${app_dir}"
    cat > "${app_dir}/${slug}.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=${title}
Comment=${title} Web App
Exec=${browser} --app=${url}
Terminal=false
Categories=Development;Network;
StartupNotify=true
EOF
    chmod 644 "${app_dir}/${slug}.desktop"
}

install_gemini() {
    ensure_npm || return 2
    ensure_user_npm_prefix
    run_cmd npm install -g @google/gemini-cli
}

install_claude() {
    require_cmd curl || return 2
    run_pipe_installer "https://claude.ai/install.sh"
    if [[ "${DRY_RUN}" != "true" && -f "${HOME}/.bashrc" ]] && ! grep -q '\.local/bin' "${HOME}/.bashrc"; then
        echo 'export PATH="$HOME/.local/bin:$PATH"' >> "${HOME}/.bashrc"
    fi
    create_webapp_desktop_entry "claude-ai" "Claude" "https://claude.ai"
}

install_codex() {
    ensure_npm || return 2
    ensure_user_npm_prefix
    run_cmd npm install -g @openai/codex
    create_webapp_desktop_entry "chatgpt-web" "ChatGPT" "https://chatgpt.com"
}

install_opencode() {
    require_cmd curl || return 2
    run_pipe_installer "https://opencode.ai/install"
}

install_pi() {
    require_cmd npm || return 2
    if ! check_node_min_major 22; then
        log_warn "Pi Coding Agent recommends Node.js 22+; current version: $(node -v 2>/dev/null || echo 'missing')."
    fi
    ensure_user_npm_prefix
    run_cmd npm install -g --ignore-scripts @earendil-works/pi-coding-agent
}

install_openclaw() {
    require_cmd curl || return 2
    run_pipe_installer "https://openclaw.ai/install.sh"
}

install_antigravity() {
    require_cmd curl || return 2
    run_pipe_installer "https://antigravity.google/cli/install.sh"
    if [[ "${DRY_RUN}" != "true" && -f "${HOME}/.bashrc" ]] && ! grep -q '\.local/bin' "${HOME}/.bashrc"; then
        echo 'export PATH="$HOME/.local/bin:$PATH"' >> "${HOME}/.bashrc"
    fi
}

install_antigravity_ide() {
    if ! command -v apt-get >/dev/null 2>&1; then
        log_warn "Automatic Antigravity IDE APT setup currently supports Debian/Ubuntu (amd64/arm64). Download from https://antigravity.google/download on other OSes."
        return 2
    fi
    require_cmd curl || return 2
    require_cmd gpg || return 2

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Configure official Google Antigravity APT repo (antigravity-debian) and install antigravity\n'
        return 0
    fi

    local arch
    arch="$(dpkg --print-architecture)"
    if [[ "${arch}" != "amd64" && "${arch}" != "arm64" ]]; then
        log_warn "Google Antigravity APT repo supports amd64 and arm64; detected '${arch}'. Skipping."
        return 2
    fi

    run_sudo install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://us-central1-apt.pkg.dev/doc/repo-signing-key.gpg \
        | gpg --dearmor --yes \
        | run_sudo tee /etc/apt/keyrings/antigravity-repo-key.gpg >/dev/null
    run_sudo chmod 644 /etc/apt/keyrings/antigravity-repo-key.gpg

    echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/antigravity-repo-key.gpg] https://us-central1-apt.pkg.dev/projects/antigravity-auto-updater-dev/ antigravity-debian main" \
        | run_sudo tee /etc/apt/sources.list.d/antigravity.list >/dev/null

    run_sudo apt-get update
    run_sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y antigravity
}

install_vibe() {
    require_cmd curl || return 2
    run_pipe_installer "https://mistral.ai/vibe/install.sh"
}

install_hermes() {
    require_cmd curl || return 2
    run_pipe_installer "https://hermes-agent.nousresearch.com/install.sh"
}

install_vscode() {
    if ! command -v apt-get >/dev/null 2>&1; then
        log_warn "Automatic VS Code setup currently supports Debian/Ubuntu (apt). Skipping on this OS."
        return 2
    fi
    require_cmd curl || return 2
    require_cmd gpg || return 2

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] Configure Microsoft APT repo and install code\n'
        return 0
    fi

    local arch
    arch="$(dpkg --print-architecture)"
    run_sudo install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://packages.microsoft.com/keys/microsoft.asc \
        | gpg --dearmor --yes \
        | run_sudo tee /etc/apt/keyrings/packages.microsoft.gpg >/dev/null
    run_sudo chmod 644 /etc/apt/keyrings/packages.microsoft.gpg

    echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/packages.microsoft.gpg] https://packages.microsoft.com/repos/code stable main" \
        | run_sudo tee /etc/apt/sources.list.d/vscode.list >/dev/null

    run_sudo apt-get update
    run_sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y code
}

install_cline() {
    if ! command -v code >/dev/null 2>&1; then
        log_warn "VS Code CLI ('code') not found. Install VS Code first, then install Cline."
        return 2
    fi
    run_cmd code --install-extension saoudrizwan.claude-dev
}

parse_args() {
    if [[ $# -eq 0 ]]; then
        usage
        exit 0
    fi

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --all)
                SELECTED_TOOLS=("${ALL_TOOLS[@]}")
                shift
                ;;
            --antigravity-gemini)
                SELECTED_TOOLS=(gemini antigravity antigravity-ide)
                shift
                ;;
            --claude-chatgpt)
                SELECTED_TOOLS=(claude codex)
                shift
                ;;
            --only)
                IFS=',' read -r -a SELECTED_TOOLS <<< "$2"
                shift 2
                ;;
            --list)
                list_tools
                exit 0
                ;;
            --dry-run)
                DRY_RUN="true"
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                log_error "Unknown option: $1"
                usage
                exit 1
                ;;
        esac
    done

    if [[ ${#SELECTED_TOOLS[@]} -eq 0 ]]; then
        log_error "No tools selected. Use --all or --only <tool1,tool2>."
        exit 1
    fi
}

main() {
    parse_args "$@"

    for tool in "${SELECTED_TOOLS[@]}"; do
        log_info "Installing '${tool}'..."
        rc=0
        case "${tool}" in
            gemini)          install_gemini          || rc=$? ;;
            claude)          install_claude          || rc=$? ;;
            codex|chatgpt)   install_codex           || rc=$? ;;
            opencode)        install_opencode        || rc=$? ;;
            pi)          install_pi          || rc=$? ;;
            openclaw)    install_openclaw    || rc=$? ;;
            antigravity)     install_antigravity     || rc=$? ;;
            antigravity-ide) install_antigravity_ide || rc=$? ;;
            vibe)            install_vibe            || rc=$? ;;
            hermes)      install_hermes      || rc=$? ;;
            vscode)      install_vscode      || rc=$? ;;
            cline)       install_cline       || rc=$? ;;
            *)
                log_error "Unknown tool '${tool}'. Run '$0 --list' to see valid names."
                rc=1
                ;;
        esac

        if [[ ${rc} -eq 0 ]]; then
            log_success "${tool} installed."
            SUCCEEDED+=("${tool}")
        elif [[ ${rc} -eq 2 ]]; then
            log_warn "${tool} skipped due to missing prerequisite."
            SKIPPED+=("${tool}")
        else
            log_error "${tool} failed (exit code ${rc})."
            FAILED+=("${tool}")
        fi
    done

    printf '\n=== Summary ===\n'
    printf 'Succeeded (%d): %s\n' "${#SUCCEEDED[@]}" "${SUCCEEDED[*]:-none}"
    printf 'Skipped   (%d): %s\n' "${#SKIPPED[@]}"   "${SKIPPED[*]:-none}"
    printf 'Failed    (%d): %s\n' "${#FAILED[@]}"    "${FAILED[*]:-none}"

    if [[ ${#FAILED[@]} -gt 0 ]]; then
        exit 1
    fi
}

main "$@"
