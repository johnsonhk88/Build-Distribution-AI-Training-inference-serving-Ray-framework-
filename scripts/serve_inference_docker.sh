#!/usr/bin/env bash

if [ -z "${BASH_VERSION:-}" ]; then
    exec bash "$0" "$@"
fi

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_directory/.." && pwd)
installed_compose=/opt/ai-platform/inference/docker-compose.yml
repo_compose="$repo_root/deploy/inference/docker-compose.yml"

usage() {
    printf 'Usage: %s [--dry-run] [--engine vllm|sglang]\n' "${0##*/}"
    printf 'Start the selected Docker LLM engine on 127.0.0.1:8000.\n'
}

DRY_RUN=${DRY_RUN:-0}
engine=${INFERENCE_ENGINE:-vllm}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --engine)
            [ "$#" -ge 2 ] || { printf 'ERROR: --engine requires a value\n' >&2; exit 2; }
            engine=$2
            shift 2
            ;;
        --engine=*)
            engine=${1#*=}
            shift
            ;;
        -h|--help) usage; exit 0 ;;
        *)
            printf 'ERROR: unknown argument: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

engine=$(printf '%s' "$engine" | tr '[:upper:]' '[:lower:]')
case "$engine" in
    vllm|sglang) ;;
    *)
        printf 'ERROR: INFERENCE_ENGINE must be vllm or sglang, got %q\n' "$engine" >&2
        exit 2
        ;;
esac

if [ -n "${INFERENCE_COMPOSE_FILE:-}" ]; then
    compose_file=$INFERENCE_COMPOSE_FILE
elif [ -f "$installed_compose" ]; then
    compose_file=$installed_compose
else
    compose_file=$repo_compose
fi

if [ ! -f "$compose_file" ]; then
    printf 'ERROR: inference compose file missing: %s\n' "$compose_file" >&2
    exit 1
fi

export VLLM_IMAGE=${VLLM_IMAGE:-vllm/vllm-openai:v0.34.0}
export SGLANG_IMAGE=${SGLANG_IMAGE:-lmsysorg/sglang:latest}
export MODEL_PATH=${MODEL_PATH:-/var/lib/ai-platform/models/unsloth/Qwen3.5-9B}
export MODEL_ID=${MODEL_ID:-unsloth/Qwen3.5-9B}
export MAX_MODEL_LEN=${MAX_MODEL_LEN:-4096}
export GPU_MEMORY_UTILIZATION=${GPU_MEMORY_UTILIZATION:-0.90}
export MEM_FRACTION_STATIC=${SGLANG_MEM_FRACTION_STATIC:-${MEM_FRACTION_STATIC:-$GPU_MEMORY_UTILIZATION}}
export HF_TOKEN=${HF_TOKEN:-}
export INFERENCE_ENGINE=$engine

ensure_network() {
    if docker network inspect ai-platform >/dev/null 2>&1; then
        return 0
    fi
    docker network create --label ai-platform.network=1 ai-platform >/dev/null
}

compose_cmd=(
    docker compose
    -f "$compose_file"
    --profile "$engine"
    up
    --abort-on-container-exit
    --no-build
)

if [ "$DRY_RUN" = "1" ]; then
    printf 'DRY RUN: engine=%s compose=%s\n' "$engine" "$compose_file"
    printf 'DRY RUN: + docker network inspect ai-platform || docker network create ai-platform\n'
    printf 'DRY RUN: +'
    printf ' %q' "${compose_cmd[@]}"
    printf '\n'
    exit 0
fi

if [ ! -d "$MODEL_PATH" ]; then
    printf 'ERROR: model path missing: %s\n' "$MODEL_PATH" >&2
    exit 1
fi
if [ ! -f "$MODEL_PATH/config.json" ]; then
    printf 'ERROR: config.json missing under %s\n' "$MODEL_PATH" >&2
    exit 1
fi

ensure_network
printf 'Starting %s inference via %s\n' "$engine" "$compose_file"
exec "${compose_cmd[@]}"
