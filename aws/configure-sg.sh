#!/usr/bin/env bash
# Safe, parameterized AWS EC2 Security Group ingress/egress helper.
# Replaces legacy AWS.sh (which hardcoded a specific SG ID and opened all ports to 0.0.0.0/0).

set -euo pipefail

GROUP_ID="${AWS_SG_ID:-}"
REGION="${AWS_REGION:-ap-northeast-1}"
CIDR=""
PRESET=""
PROTOCOL="tcp"
PORT=""
DIRECTION="ingress"
ALLOW_ALL_DANGEROUS="false"
DRY_RUN="false"

log_info()    { printf '[INFO]  %s\n' "$*"; }
log_warn()    { printf '[WARN]  %s\n' "$*" >&2; }
log_error()   { printf '[ERROR] %s\n' "$*" >&2; }
log_success() { printf '[OK]    %s\n' "$*"; }

usage() {
    cat <<EOF
Usage: $0 --group-id <sg-xxxxxxxx> [OPTIONS]

Safely authorize AWS EC2 Security Group rules. Defaults CIDR to your current public IP (/32).

Options:
  --group-id <sg-id>          Target EC2 Security Group ID (or set AWS_SG_ID)
  --region <region>           AWS region (default: ${REGION})
  --cidr <CIDR>               Source/destination CIDR (default: auto-detected <your-ip>/32)
  --preset <ssh|k8s|web>      Apply a curated port preset:
                                ssh : TCP 22
                                k8s : TCP 6443 (Kubernetes API) + TCP 22 (SSH)
                                web : TCP 80, TCP 443
  --protocol <tcp|udp|-1>     Protocol for custom rule (default: tcp)
  --port <PORT|FROM-TO>       Port or range for custom rule (e.g. 6443 or 30000-32767)
  --direction <ingress|egress|both>
                              Rule direction (default: ingress)
  --allow-all-dangerous       Explicit opt-in required to open all traffic (-1)
  --dry-run                   Print AWS CLI commands without executing
  -h, --help                  Show this help message

Examples:
  $0 --group-id sg-0123456789abcdef0 --region ap-northeast-1 --preset k8s
  $0 --group-id sg-0123456789abcdef0 --port 8080 --cidr 203.0.113.5/32
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --group-id) GROUP_ID="$2"; shift 2 ;;
            --region) REGION="$2"; shift 2 ;;
            --cidr) CIDR="$2"; shift 2 ;;
            --preset) PRESET="$2"; shift 2 ;;
            --protocol) PROTOCOL="$2"; shift 2 ;;
            --port) PORT="$2"; shift 2 ;;
            --direction) DIRECTION="$2"; shift 2 ;;
            --allow-all-dangerous) ALLOW_ALL_DANGEROUS="true"; shift ;;
            --dry-run) DRY_RUN="true"; shift ;;
            -h|--help) usage; exit 0 ;;
            *) log_error "Unknown option: $1"; usage; exit 1 ;;
        esac
    done
}

detect_public_cidr() {
    local ip
    ip="$(curl -fsSL https://checkip.amazonaws.com | tr -d '[:space:]')"
    if [[ -z "${ip}" ]]; then
        log_error "Could not detect public IP. Pass --cidr explicitly."
        exit 1
    fi
    printf '%s/32' "${ip}"
}

apply_rule() {
    local dir="$1"
    local proto="$2"
    local port="$3"
    local cidr="$4"

    local subcmd
    if [[ "${dir}" == "ingress" ]]; then
        subcmd="authorize-security-group-ingress"
    else
        subcmd="authorize-security-group-egress"
    fi

    local cmd=(
        aws ec2 "${subcmd}"
        --group-id "${GROUP_ID}"
        --protocol "${proto}"
        --cidr "${cidr}"
        --region "${REGION}"
    )
    if [[ "${proto}" != "-1" && -n "${port}" ]]; then
        cmd+=(--port "${port}")
    fi

    if [[ "${DRY_RUN}" == "true" ]]; then
        printf '[DRY-RUN] %s\n' "${cmd[*]}"
        return 0
    fi

    local output rc=0
    output="$("${cmd[@]}" 2>&1)" || rc=$?
    if [[ ${rc} -eq 0 ]]; then
        log_success "Applied ${dir}: proto=${proto} port=${port:-all} cidr=${cidr}"
    elif [[ "${output}" == *"InvalidPermission.Duplicate"* ]]; then
        log_info "Rule already exists (${dir}: proto=${proto} port=${port:-all} cidr=${cidr}); skipping."
    else
        log_error "AWS CLI failed: ${output}"
        return "${rc}"
    fi
}

apply_for_directions() {
    local proto="$1"
    local port="$2"
    local cidr="$3"

    case "${DIRECTION}" in
        ingress) apply_rule ingress "${proto}" "${port}" "${cidr}" ;;
        egress)  apply_rule egress  "${proto}" "${port}" "${cidr}" ;;
        both)
            apply_rule ingress "${proto}" "${port}" "${cidr}"
            apply_rule egress  "${proto}" "${port}" "${cidr}"
            ;;
        *)
            log_error "Invalid --direction '${DIRECTION}'. Use ingress, egress, or both."
            exit 1
            ;;
    esac
}

main() {
    parse_args "$@"

    if [[ -z "${GROUP_ID}" ]]; then
        log_error "--group-id is required (or set AWS_SG_ID)."
        usage
        exit 1
    fi

    if [[ "${DRY_RUN}" != "true" ]] && ! command -v aws >/dev/null 2>&1; then
        log_error "AWS CLI ('aws') is not installed."
        exit 1
    fi

    if [[ -z "${CIDR}" ]]; then
        CIDR="$(detect_public_cidr)"
        log_info "Auto-detected CIDR: ${CIDR}"
    fi

    if [[ "${ALLOW_ALL_DANGEROUS}" == "true" ]]; then
        log_warn "Opening ALL protocols and ports (-1) for CIDR ${CIDR} on ${GROUP_ID}!"
        apply_for_directions "-1" "" "${CIDR}"
        exit 0
    fi

    if [[ -n "${PRESET}" ]]; then
        case "${PRESET}" in
            ssh)
                apply_for_directions tcp 22 "${CIDR}"
                ;;
            k8s)
                apply_for_directions tcp 22 "${CIDR}"
                apply_for_directions tcp 6443 "${CIDR}"
                ;;
            web)
                apply_for_directions tcp 80 "${CIDR}"
                apply_for_directions tcp 443 "${CIDR}"
                ;;
            *)
                log_error "Unknown preset '${PRESET}'. Use ssh, k8s, or web."
                exit 1
                ;;
        esac
        exit 0
    fi

    if [[ -z "${PORT}" ]]; then
        log_error "Specify either --preset <ssh|k8s|web>, --port <PORT>, or --allow-all-dangerous."
        usage
        exit 1
    fi

    apply_for_directions "${PROTOCOL}" "${PORT}" "${CIDR}"
}

main "$@"
