#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../setup/shared/lib/common.sh"

RUSTFS_COMPOSE_DIR=${RUSTFS_COMPOSE_DIR:-/opt/ai-platform/rustfs}
RUSTFS_COMPOSE_FILE="$RUSTFS_COMPOSE_DIR/docker-compose.yml"
MONITORING_COMPOSE_DIR=${MONITORING_COMPOSE_DIR:-/opt/ai-platform/monitoring}
MONITORING_COMPOSE_FILE="$MONITORING_COMPOSE_DIR/docker-compose.yml"
DEFAULT_LOG_LINES=50

CORE_SERVICES=(
    ray-head
    api
    vllm
    rustfs
)

OPTIONAL_SERVICES=(
    ngrok
    cloudflared
    worker
    sglang
    monitoring
)

ALL_SERVICES=("${CORE_SERVICES[@]}" "${OPTIONAL_SERVICES[@]}")

SYSTEMD_SERVICES=(
    ray-head
    api
    vllm
    sglang
    ngrok
    cloudflared
    worker
)

COMPOSE_SERVICES=(
    rustfs
    monitoring
)

declare -A SERVICE_UNIT=(
    [ray-head]="ai-platform-ray-head.service"
    [api]="ai-platform-api.service"
    [vllm]="ai-platform-vllm.service"
    [sglang]="ai-platform-sglang.service"
    [ngrok]="ai-platform-ngrok.service"
    [cloudflared]="ai-platform-cloudflared.service"
    [worker]="ai-platform-ray-worker.service"
)

usage() {
    printf 'Usage: %s [--dry-run] <command> [service...]\n' "${0##*/}"
    printf '\n'
    printf 'Commands:\n'
    printf '  start      Start services\n'
    printf '  stop       Stop services\n'
    printf '  restart    Restart services\n'
    printf '  enable     Enable auto-start on boot and start now\n'
    printf '  disable    Disable auto-start on boot and stop now\n'
    printf '  list       List all services with type, status, and auto-start\n'
    printf '  status     Show service status for specified services\n'
    printf '  logs       Show recent logs (last %d lines)\n' "$DEFAULT_LOG_LINES"
    printf '\n'
    printf 'Services:\n'
    printf '  all           All services (default for status/logs)\n'
    printf '  ray-head      Ray head node\n'
    printf '  api           FastAPI control API\n'
    printf '  vllm          vLLM inference (Docker, default engine)\n'
    printf '  sglang        SGLang inference (Docker, mutually exclusive with vllm)\n'
    printf '  rustfs        RustFS object storage (Docker, S3-compatible)\n'
    printf '  monitoring    Prometheus/Grafana/DCGM (Docker, optional)\n'
    printf '  ngrok         ngrok tunnel (optional, must enable explicitly)\n'
    printf '  cloudflared   Cloudflare tunnel (optional, must enable explicitly)\n'
    printf '  worker        Ray worker node\n'
    printf '\n'
    printf 'Note: "enable" with no args enables core services only (ray-head, api, vllm, rustfs).\n'
    printf '      sglang, monitoring, tunnels, and worker must be enabled explicitly by name.\n'
    printf '      vLLM and SGLang conflict; starting one stops the other.\n'
    printf '\n'
    printf 'Examples:\n'
    printf '  sudo %s stop all\n' "${0##*/}"
    printf '  sudo %s disable ray-head api vllm rustfs\n' "${0##*/}"
    printf '  sudo %s restart api\n' "${0##*/}"
    printf '  %s status\n' "${0##*/}"
    printf '  %s logs vllm\n' "${0##*/}"
    printf '  %s --dry-run stop all\n' "${0##*/}"
}

is_systemd_service() {
    local service=$1
    for s in "${SYSTEMD_SERVICES[@]}"; do
        if [ "$s" = "$service" ]; then
            return 0
        fi
    done
    return 1
}

is_compose_service() {
    local service=$1
    for s in "${COMPOSE_SERVICES[@]}"; do
        if [ "$s" = "$service" ]; then
            return 0
        fi
    done
    return 1
}

compose_file_for() {
    case "$1" in
        rustfs) printf '%s' "$RUSTFS_COMPOSE_FILE" ;;
        monitoring) printf '%s' "$MONITORING_COMPOSE_FILE" ;;
        *) return 1 ;;
    esac
}

compose_env_for() {
    case "$1" in
        rustfs) printf '%s' /etc/ai-platform/rustfs.env ;;
        monitoring) printf '%s' /etc/ai-platform/monitoring.env ;;
        *) printf '' ;;
    esac
}

unit_name() {
    local service=$1
    if is_systemd_service "$service"; then
        printf '%s' "${SERVICE_UNIT[$service]}"
    fi
}

validate_service() {
    local service=$1
    if [ "$service" = "all" ]; then
        return 0
    fi
    for s in "${ALL_SERVICES[@]}"; do
        if [ "$s" = "$service" ]; then
            return 0
        fi
    done
    installer_error "unknown service: $service"
    return 1
}

is_in_array() {
    local needle=$1
    shift
    local item
    for item in "$@"; do
        if [ "$item" = "$needle" ]; then
            return 0
        fi
    done
    return 1
}

require_root_for_state_change() {
    if [ "${DRY_RUN:-0}" != "1" ] && [ "${EUID}" -ne 0 ]; then
        installer_error "this command requires root (use sudo)"
        return 1
    fi
}

resolve_services() {
    local -n out=$1
    shift
    if [ "$#" -eq 0 ]; then
        out=("${ALL_SERVICES[@]}")
        return
    fi
    out=()
    for svc in "$@"; do
        validate_service "$svc" || return 1
        if [ "$svc" = "all" ]; then
            out=("${ALL_SERVICES[@]}")
            return
        fi
        out+=("$svc")
    done
}

systemctl_cmd() {
    local unit=$1
    shift
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: + systemctl %s %s\n' "$*" "$unit"
        return 0
    fi
    systemctl "$@" "$unit"
}

docker_compose_cmd() {
    local service=$1
    local action=$2
    shift 2
    local file envf
    local -a cmd

    file=$(compose_file_for "$service") || return 1
    envf=$(compose_env_for "$service")
    if [ ! -f "$file" ]; then
        installer_error "compose file not found: $file"
        return 1
    fi
    cmd=(docker compose -f "$file")
    if [ -n "$envf" ] && [ -f "$envf" ]; then
        cmd+=(--env-file "$envf")
    fi
    cmd+=("$action")
    if [ "$#" -gt 0 ]; then
        cmd+=("$@")
    fi
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: +'
        printf ' %q' "${cmd[@]}"
        printf '\n'
        return 0
    fi
    "${cmd[@]}"
}

##############################################################################
# Per-service action helpers
##############################################################################

handle_start() {
    local service=$1
    if is_systemd_service "$service"; then
        systemctl_cmd "$(unit_name "$service")" start
    elif is_compose_service "$service"; then
        docker_compose_cmd "$service" up -d
    fi
}

handle_stop() {
    local service=$1
    if is_systemd_service "$service"; then
        systemctl_cmd "$(unit_name "$service")" stop
    elif is_compose_service "$service"; then
        docker_compose_cmd "$service" stop
    fi
}

handle_restart() {
    local service=$1
    if is_systemd_service "$service"; then
        systemctl_cmd "$(unit_name "$service")" restart
    elif is_compose_service "$service"; then
        docker_compose_cmd "$service" stop
        docker_compose_cmd "$service" up -d
    fi
}

handle_enable() {
    local service=$1
    if is_systemd_service "$service"; then
        systemctl_cmd "$(unit_name "$service")" enable --now
    elif is_compose_service "$service"; then
        docker_compose_cmd "$service" up -d
    fi
}

handle_disable() {
    local service=$1
    if is_systemd_service "$service"; then
        systemctl_cmd "$(unit_name "$service")" disable --now
    elif is_compose_service "$service"; then
        docker_compose_cmd "$service" stop
    fi
}

handle_status_one() {
    local service=$1
    local status_text
    local enabled_text

    if is_systemd_service "$service"; then
        local unit
        unit=$(unit_name "$service")
        if [ "${DRY_RUN:-0}" = "1" ]; then
            printf '  %-13s   dry-run\n' "$service"
            return
        fi
        if systemctl is-active --quiet "$unit" 2>/dev/null; then
            status_text="active"
        else
            status_text="inactive"
        fi
        if systemctl is-enabled --quiet "$unit" 2>/dev/null; then
            enabled_text="enabled"
        elif systemctl is-enabled "$unit" 2>/dev/null | grep -q 'static'; then
            enabled_text="static"
        else
            enabled_text="disabled"
        fi
        printf '  %-13s  %-9s  %s\n' "$service" "$status_text" "$enabled_text"
    elif is_compose_service "$service"; then
        local file
        file=$(compose_file_for "$service")
        if [ "${DRY_RUN:-0}" = "1" ]; then
            printf '  %-13s   dry-run\n' "$service"
            return
        fi
        if [ ! -f "$file" ]; then
            printf '  %-13s  %-9s  (no compose file)\n' "$service" "missing"
            return
        fi
        if docker compose -f "$file" ps --format '{{.Status}}' 2>/dev/null | grep -qi 'up'; then
            status_text="running"
        else
            status_text="stopped"
        fi
        printf '  %-13s  %-9s  (docker)\n' "$service" "$status_text"
    fi
}

handle_logs() {
    local service=$1
    local lines=${2:-$DEFAULT_LOG_LINES}

    if is_systemd_service "$service"; then
        local unit
        unit=$(unit_name "$service")
        journalctl -u "$unit" --no-pager -n "$lines" --output=short-iso
    elif is_compose_service "$service"; then
        docker_compose_cmd "$service" logs --tail "$lines"
    fi
}

##############################################################################
# Top-level commands
##############################################################################

cmd_start() {
    require_root_for_state_change || return 1
    local -a services
    resolve_services services "$@" || return 1
    for svc in "${services[@]}"; do
        printf 'Starting %s ...\n' "$svc"
        handle_start "$svc"
    done
    printf '\n'
    cmd_status "${services[@]}"
}

cmd_stop() {
    require_root_for_state_change || return 1
    local -a services
    resolve_services services "$@" || return 1
    for svc in "${services[@]}"; do
        printf 'Stopping %s ...\n' "$svc"
        handle_stop "$svc"
    done
    printf '\n'
    cmd_status "${services[@]}"
}

cmd_restart() {
    require_root_for_state_change || return 1
    local -a services
    resolve_services services "$@" || return 1
    for svc in "${services[@]}"; do
        printf 'Restarting %s ...\n' "$svc"
        handle_restart "$svc"
    done
    printf '\n'
    cmd_status "${services[@]}"
}

cmd_enable() {
    require_root_for_state_change || return 1
    local -a services
    if [ "$#" -eq 0 ] || [ "$1" = "all" ]; then
        services=("${CORE_SERVICES[@]}")
    else
        for svc in "$@"; do
            validate_service "$svc" || return 1
            services+=("$svc")
        done
    fi
    for svc in "${services[@]}"; do
        printf 'Enabling %s ...\n' "$svc"
        handle_enable "$svc"
    done
    printf '\n'
    cmd_status "${services[@]}"
}

cmd_disable() {
    require_root_for_state_change || return 1
    local -a services
    resolve_services services "$@" || return 1
    for svc in "${services[@]}"; do
        printf 'Disabling %s ...\n' "$svc"
        handle_disable "$svc"
    done
    printf '\n'
    cmd_status "${services[@]}"
}

cmd_status() {
    local -a services
    resolve_services services "$@" || return 1
    printf '%-15s  %-9s  %s\n' 'SERVICE' 'STATUS' 'AUTO-START'
    printf '%-15s  %-9s  %s\n' '-------' '------' '----------'
    for svc in "${services[@]}"; do
        handle_status_one "$svc"
    done
}

cmd_list() {
    printf '%-13s  %-8s  %-9s  %s\n' 'SERVICE' 'TYPE' 'STATUS' 'AUTO-START'
    printf '%-13s  %-8s  %-9s  %s\n' '-------' '----' '------' '----------'
    for svc in "${ALL_SERVICES[@]}"; do
        local stype="systemd"
        local status_text
        local enabled_text

        if is_systemd_service "$svc"; then
            stype="systemd"
            local unit
            unit=$(unit_name "$svc")
            if [ "${DRY_RUN:-0}" = "1" ]; then
                status_text="dry-run"
                enabled_text="dry-run"
            else
                if systemctl is-active --quiet "$unit" 2>/dev/null; then
                    status_text="active"
                else
                    status_text="inactive"
                fi
                if systemctl is-enabled --quiet "$unit" 2>/dev/null; then
                    enabled_text="enabled"
                elif systemctl is-enabled "$unit" 2>/dev/null | grep -q 'static'; then
                    enabled_text="static"
                else
                    enabled_text="disabled"
                fi
            fi
        elif is_compose_service "$svc"; then
            stype="docker"
            local file
            file=$(compose_file_for "$svc")
            if [ "${DRY_RUN:-0}" = "1" ]; then
                status_text="dry-run"
                enabled_text="dry-run"
            elif [ ! -f "$file" ]; then
                status_text="missing"
                enabled_text="-"
            else
                if docker compose -f "$file" ps --format '{{.Status}}' 2>/dev/null | grep -qi 'up'; then
                    status_text="running"
                else
                    status_text="stopped"
                fi
                enabled_text="(docker)"
            fi
        fi

        printf '%-13s  %-8s  %-9s  %s\n' "$svc" "$stype" "$status_text" "$enabled_text"
    done
    printf '\nCore services (auto-enabled by "enable"): '
    local first=1
    for svc in "${CORE_SERVICES[@]}"; do
        if [ "$first" -eq 1 ]; then
            first=0
        else
            printf ', '
        fi
        printf '%s' "$svc"
    done
    printf '\nOpt-in only (require explicit "enable <name>"): '
    first=1
    for svc in "${OPTIONAL_SERVICES[@]}"; do
        if [ "$first" -eq 1 ]; then
            first=0
        else
            printf ', '
        fi
        printf '%s' "$svc"
    done
    printf '\n'
}

cmd_logs() {
    local -a services
    resolve_services services "$@" || return 1
    for svc in "${services[@]}"; do
        printf '\n=== %s ===\n\n' "$svc"
        handle_logs "$svc"
    done
}

##############################################################################
# Main
##############################################################################

main() {
    DRY_RUN=0

    while [ "$#" -gt 0 ]; do
        case "$1" in
            --dry-run) DRY_RUN=1; shift ;;
            -h|--help) usage; exit 0 ;;
            *) break ;;
        esac
    done

    if [ "$#" -eq 0 ]; then
        usage >&2
        exit 2
    fi

    local command=$1
    shift

    case "$command" in
        start)    cmd_start "$@" ;;
        stop)     cmd_stop "$@" ;;
        restart)  cmd_restart "$@" ;;
        enable)   cmd_enable "$@" ;;
        disable)  cmd_disable "$@" ;;
        list)     cmd_list ;;
        status)   cmd_status "$@" ;;
        logs)     cmd_logs "$@" ;;
        *)
            installer_error "unknown command: $command"
            usage >&2
            exit 2
            ;;
    esac
}

main "$@"
