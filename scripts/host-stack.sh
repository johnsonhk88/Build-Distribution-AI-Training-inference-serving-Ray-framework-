#!/usr/bin/env bash
# Host-process control plane. Replaces systemd units for the direct-install fallback.
# Kubernetes is the persistent primary path.

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_directory/.." && pwd)

if [ -f "$script_directory/../setup/shared/lib/common.sh" ]; then
    # shellcheck source=../setup/shared/lib/common.sh
    source "$script_directory/../setup/shared/lib/common.sh"
elif [ -f /opt/ai-platform/app/setup/shared/lib/common.sh ]; then
    # shellcheck source=/dev/null
    source /opt/ai-platform/app/setup/shared/lib/common.sh
else
    installer_error() { printf 'ERROR: %s\n' "$*" >&2; }
fi

RUN_DIR=${AI_PLATFORM_RUN_DIR:-/run/ai-platform}
LOG_DIR=${AI_PLATFORM_LOG_DIR:-/var/lib/ai-platform/logs}
ETC_DIR=${AI_PLATFORM_ETC_DIR:-/etc/ai-platform}
ROOT_DIR=${AI_PLATFORM_ROOT:-/opt/ai-platform}
VENV_BIN="$ROOT_DIR/venv/bin"
MAIN_ENV="$ETC_DIR/main-server.env"
DEFAULT_LOG_LINES=50

CORE_SERVICES=(ray api inference rustfs)
NAMED_SERVICES=(ray api vllm sglang rustfs monitoring mlflow ngrok cloudflared worker)

usage() {
    printf 'Usage: %s [--dry-run] <command> [service...]\n' "${0##*/}"
    printf '\n'
    printf 'Commands:\n'
    printf '  up         Start services (default: all-core)\n'
    printf '  down       Stop services (default: all)\n'
    printf '  restart    Restart services\n'
    printf '  status     Show PID/compose status\n'
    printf '  logs       Tail logs (last %d lines)\n' "$DEFAULT_LOG_LINES"
    printf '  engine     Switch inference engine: vllm | sglang [--profile P] [--model-id ORG/NAME]\n'
    printf '  list       List services\n'
    printf '\n'
    printf 'Services: ray, api, vllm, sglang, inference, rustfs, monitoring,\n'
    printf '          mlflow, ngrok, cloudflared, worker, all-core, all\n'
    printf 'all-core = ray api inference rustfs. Do not start both GPU engines.\n'
    printf 'No systemd; no boot autostart. Kubernetes is the persistent path.\n'
}

canonicalize() {
    case "$1" in
        ray-head) printf 'ray' ;;
        inference)
            local engine
            engine=$(current_engine)
            printf '%s' "$engine"
            ;;
        *) printf '%s' "$1" ;;
    esac
}

current_engine() {
    local engine=${INFERENCE_ENGINE:-vllm}
    if [ -f "$MAIN_ENV" ]; then
        engine=$(grep -E '^INFERENCE_ENGINE=' "$MAIN_ENV" | tail -n 1 | cut -d= -f2- || true)
        engine=${engine:-vllm}
    fi
    engine=$(printf '%s' "$engine" | tr '[:upper:]' '[:lower:]')
    case "$engine" in
        vllm|sglang) printf '%s' "$engine" ;;
        *) printf 'vllm' ;;
    esac
}

is_named_service() {
    local s=$1 item
    for item in "${NAMED_SERVICES[@]}"; do
        [ "$item" = "$s" ] && return 0
    done
    return 1
}

resolve_services() {
    local -n out=$1
    shift
    local default_set=$1
    shift || true
    out=()
    if [ "$#" -eq 0 ]; then
        if [ "$default_set" = core ]; then
            local svc
            for svc in "${CORE_SERVICES[@]}"; do
                out+=("$(canonicalize "$svc")")
            done
        else
            out=("${NAMED_SERVICES[@]}")
        fi
        return
    fi
    local raw mapped
    for raw in "$@"; do
        case "$raw" in
            all)
                out=("${NAMED_SERVICES[@]}")
                return
                ;;
            all-core)
                local svc
                for svc in "${CORE_SERVICES[@]}"; do
                    out+=("$(canonicalize "$svc")")
                done
                return
                ;;
            tunnels)
                out+=(ngrok cloudflared)
                continue
                ;;
        esac
        mapped=$(canonicalize "$raw")
        if ! is_named_service "$mapped" && [ "$raw" != inference ]; then
            installer_error "unknown service: $raw"
            return 1
        fi
        out+=("$mapped")
    done
}

require_root_for_state_change() {
    if [ "${DRY_RUN:-0}" != "1" ] && [ "${EUID}" -ne 0 ]; then
        installer_error "this command requires root (use sudo)"
        return 1
    fi
}

ensure_runtime_dirs() {
    if [ "${DRY_RUN:-0}" = "1" ]; then
        return 0
    fi
    mkdir -p "$RUN_DIR" "$LOG_DIR"
}

pid_file() { printf '%s/%s.pid' "$RUN_DIR" "$1"; }
log_file() { printf '%s/%s.log' "$LOG_DIR" "$1"; }

pid_alive() {
    local pf pid
    pf=$(pid_file "$1")
    [ -f "$pf" ] || return 1
    pid=$(cat "$pf" 2>/dev/null || true)
    [ -n "$pid" ] || return 1
    kill -0 "$pid" 2>/dev/null
}

kill_pid() {
    local name=$1 pf pid
    pf=$(pid_file "$name")
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: + kill %s (pidfile %s)\n' "$name" "$pf"
        return 0
    fi
    if [ -f "$pf" ]; then
        pid=$(cat "$pf" 2>/dev/null || true)
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
            sleep 1
            kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
        fi
        rm -f "$pf"
    fi
}

start_process() {
    local name=$1
    shift
    local pf lf
    pf=$(pid_file "$name")
    lf=$(log_file "$name")
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: + start %s:' "$name"
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    if pid_alive "$name"; then
        printf '%s already running (pid %s)\n' "$name" "$(cat "$pf")"
        return 0
    fi
    nohup "$@" >>"$lf" 2>&1 &
    echo $! >"$pf"
    printf 'started %s pid %s\n' "$name" "$(cat "$pf")"
}

compose_file_for() {
    case "$1" in
        rustfs)
            if [ -f "$ROOT_DIR/rustfs/docker-compose.yml" ]; then
                printf '%s' "$ROOT_DIR/rustfs/docker-compose.yml"
            else
                printf '%s' "$repo_root/deploy/rustfs/docker-compose.yml"
            fi
            ;;
        monitoring)
            if [ -f "$ROOT_DIR/monitoring/docker-compose.yml" ]; then
                printf '%s' "$ROOT_DIR/monitoring/docker-compose.yml"
            else
                printf '%s' "$repo_root/deploy/monitoring/docker-compose.yml"
            fi
            ;;
        mlflow)
            if [ -f "$ROOT_DIR/mlflow/docker-compose.yml" ]; then
                printf '%s' "$ROOT_DIR/mlflow/docker-compose.yml"
            else
                printf '%s' "$repo_root/deploy/mlflow/docker-compose.yml"
            fi
            ;;
        inference)
            if [ -f "$ROOT_DIR/inference/docker-compose.yml" ]; then
                printf '%s' "$ROOT_DIR/inference/docker-compose.yml"
            else
                printf '%s' "$repo_root/deploy/inference/docker-compose.yml"
            fi
            ;;
        *) return 1 ;;
    esac
}

compose_env_files_for() {
    case "$1" in
        rustfs) printf '%s\n' "$ETC_DIR/rustfs.env" ;;
        monitoring) printf '%s\n' "$ETC_DIR/monitoring.env" ;;
        mlflow) printf '%s\n%s\n' "$ETC_DIR/rustfs.env" "$ETC_DIR/mlflow.env" ;;
        inference) printf '%s\n' "$MAIN_ENV" ;;
        *) : ;;
    esac
}

append_compose_env_files() {
    local -n _compose_cmd=$1
    local service=$2
    local envf
    while IFS= read -r envf; do
        if [ -n "$envf" ] && [ -f "$envf" ]; then
            _compose_cmd+=(--env-file "$envf")
        fi
    done < <(compose_env_files_for "$service")
}

compose_up() {
    local service=$1
    local file
    local -a cmd
    file=$(compose_file_for "$service") || return 1
    cmd=(docker compose -f "$file")
    append_compose_env_files cmd "$service"
    cmd+=(up -d)
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: +'
        printf ' %q' "${cmd[@]}"
        printf '\n'
        return 0
    fi
    if [ ! -f "$file" ]; then
        installer_error "compose file not found: $file"
        return 1
    fi
    "${cmd[@]}"
}

compose_stop() {
    local service=$1
    local file
    local -a cmd
    file=$(compose_file_for "$service") || return 1
    cmd=(docker compose -f "$file")
    append_compose_env_files cmd "$service"
    cmd+=(stop)
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: +'
        printf ' %q' "${cmd[@]}"
        printf '\n'
        return 0
    fi
    if [ ! -f "$file" ]; then
        return 0
    fi
    "${cmd[@]}" || true
}

compose_running() {
    local service=$1 file
    file=$(compose_file_for "$service") || return 1
    [ -f "$file" ] || return 1
    docker compose -f "$file" ps --format '{{.Status}}' 2>/dev/null | grep -qi 'up'
}

load_main_env() {
    if [ -f "$MAIN_ENV" ] && [ "${EUID}" -eq 0 ]; then
        load_env_file "$MAIN_ENV" || true
    fi
}

modelctl_script() {
    if [ -x "$ROOT_DIR/bin/modelctl.sh" ]; then
        printf '%s' "$ROOT_DIR/bin/modelctl.sh"
    else
        printf '%s' "$repo_root/scripts/modelctl.sh"
    fi
}

load_model_environment() {
    local script model_environment
    script=$(modelctl_script)
    if [ ! -x "$script" ]; then
        return 0
    fi
    if model_environment=$("$script" env --format env 2>/dev/null); then
        # shellcheck disable=SC2046
        eval "$model_environment"
    fi
}

serve_inference_script() {
    if [ -x "$ROOT_DIR/app/scripts/serve_inference_docker.sh" ]; then
        printf '%s' "$ROOT_DIR/app/scripts/serve_inference_docker.sh"
    else
        printf '%s' "$repo_root/scripts/serve_inference_docker.sh"
    fi
}

start_inference_engine() {
    local engine=$1
    shift || true
    local script
    script=$(serve_inference_script)
    load_main_env
    export INFERENCE_ENGINE=$engine
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: + %s --engine %s' "$script" "$engine"
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    start_process "$engine" "$script" --engine "$engine" "$@"
}

stop_inference_engines() {
    local file
    kill_pid vllm
    kill_pid sglang
    file=$(compose_file_for inference)
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: + docker compose -f %s --profile vllm down\n' "$file"
        printf 'DRY RUN: + docker compose -f %s --profile sglang down\n' "$file"
        return 0
    fi
    if [ -f "$file" ]; then
        docker compose -f "$file" --profile vllm down >/dev/null 2>&1 || true
        docker compose -f "$file" --profile sglang down >/dev/null 2>&1 || true
    fi
}

handle_up() {
    local service=$1
    shift || true
    case "$service" in
        ray)
            load_main_env
            if [ "${DRY_RUN:-0}" != "1" ]; then
                "$VENV_BIN/ray" stop --force >/dev/null 2>&1 || true
            fi
            start_process ray env PATH="$VENV_BIN:/usr/sbin:/usr/bin" \
                "$VENV_BIN/ray" start --head --port=6379 \
                --dashboard-host=127.0.0.1 --dashboard-port=8265 --num-gpus=1 --block
            ;;
        api)
            load_main_env
            load_model_environment
            export REMOTE_API_HOST=${REMOTE_API_HOST:-127.0.0.1}
            export REMOTE_API_PORT=${REMOTE_API_PORT:-8088}
            start_process api env PATH="$VENV_BIN:/usr/sbin:/usr/bin" \
                "$VENV_BIN/python" -m ray_ai_platform.remote_api
            ;;
        vllm)
            stop_inference_engines
            start_inference_engine vllm "$@"
            ;;
        sglang)
            stop_inference_engines
            start_inference_engine sglang "$@"
            ;;
        rustfs)
            compose_up rustfs
            ;;
        monitoring)
            compose_up monitoring
            ;;
        mlflow)
            compose_up mlflow
            ;;
        ngrok)
            load_main_env
            start_process ngrok /usr/local/bin/ngrok start --config "$ETC_DIR/ngrok.yml" --all
            ;;
        cloudflared)
            start_process cloudflared /usr/bin/cloudflared --config /etc/cloudflared/config.yml tunnel run
            ;;
        worker)
            local address=${RAY_HEAD_ADDRESS:-}
            if [ -z "$address" ] && [ -f "$ETC_DIR/ray-worker.env" ]; then
                # shellcheck disable=SC1091
                address=$(grep -E '^RAY_HEAD_ADDRESS=' "$ETC_DIR/ray-worker.env" | tail -n 1 | cut -d= -f2-)
            fi
            if [ -z "$address" ] && [ -f "$ETC_DIR/laptop-worker.env" ]; then
                address=$(grep -E '^RAY_HEAD_ADDRESS=' "$ETC_DIR/laptop-worker.env" | tail -n 1 | cut -d= -f2-)
            fi
            if [ -z "$address" ]; then
                installer_error "RAY_HEAD_ADDRESS is required for worker"
                return 1
            fi
            if [ "${DRY_RUN:-0}" != "1" ]; then
                "$VENV_BIN/ray" stop --force >/dev/null 2>&1 || true
            fi
            start_process worker env PATH="$VENV_BIN:/usr/sbin:/usr/bin" \
                "$VENV_BIN/ray" start --address="$address" --num-gpus=1 --block
            ;;
        *)
            installer_error "cannot start unknown service: $service"
            return 1
            ;;
    esac
}

handle_down() {
    local service=$1
    case "$service" in
        ray)
            kill_pid ray
            if [ "${DRY_RUN:-0}" = "1" ]; then
                printf 'DRY RUN: + %s stop --force\n' "$VENV_BIN/ray"
            else
                "$VENV_BIN/ray" stop --force >/dev/null 2>&1 || true
            fi
            ;;
        api) kill_pid api ;;
        vllm|sglang) stop_inference_engines ;;
        rustfs) compose_stop rustfs ;;
        monitoring) compose_stop monitoring ;;
        mlflow) compose_stop mlflow ;;
        ngrok) kill_pid ngrok ;;
        cloudflared) kill_pid cloudflared ;;
        worker)
            kill_pid worker
            if [ "${DRY_RUN:-0}" = "1" ]; then
                printf 'DRY RUN: + %s stop --force\n' "$VENV_BIN/ray"
            else
                "$VENV_BIN/ray" stop --force >/dev/null 2>&1 || true
            fi
            ;;
        *)
            installer_error "cannot stop unknown service: $service"
            return 1
            ;;
    esac
}

status_one() {
    local service=$1 st
    case "$service" in
        rustfs|monitoring|mlflow)
            if [ "${DRY_RUN:-0}" = "1" ]; then
                printf '  %-13s  dry-run\n' "$service"
                return
            fi
            if compose_running "$service"; then
                st=running
            else
                st=stopped
            fi
            printf '  %-13s  %-9s  (docker)\n' "$service" "$st"
            ;;
        *)
            if [ "${DRY_RUN:-0}" = "1" ]; then
                printf '  %-13s  dry-run\n' "$service"
                return
            fi
            if pid_alive "$service"; then
                printf '  %-13s  %-9s  pid %s\n' "$service" "running" "$(cat "$(pid_file "$service")")"
            else
                printf '  %-13s  %-9s\n' "$service" "stopped"
            fi
            ;;
    esac
}

handle_logs() {
    local service=$1
    local lines=${2:-$DEFAULT_LOG_LINES}
    case "$service" in
        rustfs|monitoring|mlflow)
            local file
            local -a cmd
            file=$(compose_file_for "$service")
            cmd=(docker compose -f "$file")
            append_compose_env_files cmd "$service"
            if [ "${DRY_RUN:-0}" = "1" ]; then
                printf 'DRY RUN:'
                printf ' %q' "${cmd[@]}"
                printf ' logs --tail %s\n' "$lines"
                return 0
            fi
            "${cmd[@]}" logs --tail "$lines"
            ;;
        vllm|sglang)
            if [ "${DRY_RUN:-0}" = "1" ]; then
                printf 'DRY RUN: + docker compose logs %s\n' "$service"
                return 0
            fi
            local file
            file=$(compose_file_for inference)
            docker compose -f "$file" --profile "$service" logs --tail "$lines" 2>/dev/null \
                || tail -n "$lines" "$(log_file "$service")" 2>/dev/null || true
            ;;
        *)
            if [ "${DRY_RUN:-0}" = "1" ]; then
                printf 'DRY RUN: + tail -n %s %s\n' "$lines" "$(log_file "$service")"
                return 0
            fi
            if [ -f "$(log_file "$service")" ]; then
                tail -n "$lines" "$(log_file "$service")"
            else
                printf '(no log file for %s)\n' "$service"
            fi
            ;;
    esac
}

dedupe() {
    local -n arr=$1
    local -a seen=() item skip
    local -a result=()
    for item in "${arr[@]}"; do
        skip=0
        for s in "${seen[@]+"${seen[@]}"}"; do
            if [ "$s" = "$item" ]; then
                skip=1
                break
            fi
        done
        if [ "$skip" -eq 0 ]; then
            seen+=("$item")
            result+=("$item")
        fi
    done
    arr=("${result[@]}")
}

cmd_up() {
    require_root_for_state_change || return 1
    ensure_runtime_dirs
    local -a services
    resolve_services services core "$@" || return 1
    dedupe services
    local svc
    for svc in "${services[@]}"; do
        printf 'Starting %s ...\n' "$svc"
        handle_up "$svc"
    done
    printf '\n'
    cmd_status "${services[@]}"
}

cmd_down() {
    require_root_for_state_change || return 1
    local -a services
    resolve_services services all "$@" || return 1
    dedupe services
    local svc
    for svc in "${services[@]}"; do
        printf 'Stopping %s ...\n' "$svc"
        handle_down "$svc"
    done
    printf '\n'
    cmd_status "${services[@]}"
}

cmd_restart() {
    require_root_for_state_change || return 1
    local -a services
    resolve_services services core "$@" || return 1
    dedupe services
    local svc
    for svc in "${services[@]}"; do
        handle_down "$svc"
        handle_up "$svc"
    done
    cmd_status "${services[@]}"
}

cmd_status() {
    local -a services
    resolve_services services all "$@" || return 1
    dedupe services
    printf '%-15s  %s\n' 'SERVICE' 'STATUS'
    printf '%-15s  %s\n' '-------' '------'
    local svc
    for svc in "${services[@]}"; do
        status_one "$svc"
    done
}

cmd_list() {
    cmd_status all
    printf '\nCore (up with no args): ray, api, inference, rustfs\n'
    printf 'Opt-in: vllm, sglang, monitoring, mlflow, ngrok, cloudflared, worker\n'
    printf 'Current inference engine: %s\n' "$(current_engine)"
}

cmd_logs() {
    local -a services
    resolve_services services all "$@" || return 1
    dedupe services
    local svc
    for svc in "${services[@]}"; do
        printf '\n=== %s ===\n\n' "$svc"
        handle_logs "$svc"
    done
}

set_engine_in_env() {
    local engine=$1
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: would set INFERENCE_ENGINE=%s in %s\n' "$engine" "$MAIN_ENV"
        return 0
    fi
    if [ ! -f "$MAIN_ENV" ]; then
        return 0
    fi
    if grep -qE '^INFERENCE_ENGINE=' "$MAIN_ENV"; then
        sed -i "s/^INFERENCE_ENGINE=.*/INFERENCE_ENGINE=${engine}/" "$MAIN_ENV"
    else
        printf 'INFERENCE_ENGINE=%s\n' "$engine" >>"$MAIN_ENV"
    fi
}

cmd_engine() {
    require_root_for_state_change || return 1
    local engine=${1:-}
    if [ "$#" -gt 0 ]; then shift; fi
    engine=$(printf '%s' "$engine" | tr '[:upper:]' '[:lower:]')
    case "$engine" in
        vllm|sglang) ;;
        *)
            installer_error "engine must be vllm or sglang"
            return 2
            ;;
    esac
    ensure_runtime_dirs
    set_engine_in_env "$engine"
    handle_up "$engine" "$@"
    if pid_alive api || [ "${DRY_RUN:-0}" = "1" ]; then
        handle_down api
        handle_up api
    fi
    cmd_status "$engine" api
}

main() {
    DRY_RUN=${DRY_RUN:-0}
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
        up|start) cmd_up "$@" ;;
        down|stop) cmd_down "$@" ;;
        restart) cmd_restart "$@" ;;
        status) cmd_status "$@" ;;
        list) cmd_list ;;
        logs) cmd_logs "$@" ;;
        engine) cmd_engine "$@" ;;
        enable)
            printf 'NOTICE: no systemd; "enable" starts services now (no boot autostart)\n' >&2
            cmd_up "$@"
            ;;
        disable)
            printf 'NOTICE: no systemd; "disable" stops services\n' >&2
            cmd_down "$@"
            ;;
        *)
            installer_error "unknown command: $command"
            usage >&2
            exit 2
            ;;
    esac
}

main "$@"
