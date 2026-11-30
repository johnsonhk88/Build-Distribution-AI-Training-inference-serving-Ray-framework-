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
    printf 'Usage: %s [--dry-run] [--engine vllm|sglang] [--profile P] [--model-id ORG/NAME]\n' "${0##*/}"
    printf 'Start the selected Docker LLM engine on 127.0.0.1:8000 using a model profile.\n'
}

DRY_RUN=${DRY_RUN:-0}
engine=${INFERENCE_ENGINE:-vllm}
profile=""
model_id=""
model_path=""
revision=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --engine)
            [ "$#" -ge 2 ] || { printf 'ERROR: --engine requires a value\n' >&2; exit 2; }
            engine=$2
            shift 2
            ;;
        --engine=*) engine=${1#*=}; shift ;;
        --profile)
            [ "$#" -ge 2 ] || { printf 'ERROR: --profile requires a value\n' >&2; exit 2; }
            profile=$2
            shift 2
            ;;
        --profile=*) profile=${1#*=}; shift ;;
        --model-id)
            [ "$#" -ge 2 ] || { printf 'ERROR: --model-id requires a value\n' >&2; exit 2; }
            model_id=$2
            shift 2
            ;;
        --model-id=*) model_id=${1#*=}; shift ;;
        --model-path)
            [ "$#" -ge 2 ] || { printf 'ERROR: --model-path requires a value\n' >&2; exit 2; }
            model_path=$2
            shift 2
            ;;
        --model-path=*) model_path=${1#*=}; shift ;;
        --revision)
            [ "$#" -ge 2 ] || { printf 'ERROR: --revision requires a value\n' >&2; exit 2; }
            revision=$2
            shift 2
            ;;
        --revision=*) revision=${1#*=}; shift ;;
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

modelctl=/opt/ai-platform/bin/modelctl.sh
if [ ! -x "$modelctl" ]; then
    modelctl="$repo_root/scripts/modelctl.sh"
fi

model_args=(--engine "$engine")
if [ -n "$profile" ]; then model_args+=(--profile "$profile"); fi
if [ -n "$model_id" ]; then model_args+=(--model-id "$model_id"); fi
if [ -n "$model_path" ]; then model_args+=(--model-path "$model_path"); fi
if [ -n "$revision" ]; then model_args+=(--revision "$revision"); fi

if [ -n "${INFERENCE_COMPOSE_FILE:-}" ]; then
    compose_file=$INFERENCE_COMPOSE_FILE
elif [ -f "$installed_compose" ] && [ -f "$(dirname "$installed_compose")/launch.py" ]; then
    compose_file=$installed_compose
else
    compose_file=$repo_compose
fi

if [ ! -f "$compose_file" ]; then
    printf 'ERROR: inference compose file missing: %s\n' "$compose_file" >&2
    exit 1
fi

# shellcheck disable=SC2046
if ! model_environment=$("$modelctl" env --format env "${model_args[@]}"); then
    exit 1
fi
eval "$model_environment"
export MODEL_PATH=/model
export INFERENCE_ENGINE=$engine
export VLLM_IMAGE=${VLLM_IMAGE:-vllm/vllm-openai:v0.34.0}
export SGLANG_IMAGE=${SGLANG_IMAGE:-lmsysorg/sglang:latest}
export HF_TOKEN=${HF_TOKEN:-}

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
    printf 'DRY RUN: model=%s profile=%s host_path=%s\n' \
        "$MODEL_ID" "$MODEL_PROFILE" "$MODEL_HOST_PATH"
    printf 'DRY RUN: +'
    printf ' %q' "${compose_cmd[@]}"
    printf '\n'
    exit 0
fi

if [ ! -d "$MODEL_HOST_PATH" ]; then
    printf 'ERROR: model path missing: %s\n' "$MODEL_HOST_PATH" >&2
    printf 'Download it with: sudo %s download --profile %s\n' "$modelctl" "$MODEL_PROFILE" >&2
    exit 1
fi
if [ ! -f "$MODEL_HOST_PATH/config.json" ]; then
    printf 'ERROR: config.json missing under %s\n' "$MODEL_HOST_PATH" >&2
    exit 1
fi

if ! docker network inspect ai-platform >/dev/null 2>&1; then
    docker network create --label ai-platform.network=1 ai-platform >/dev/null
fi

printf 'Starting %s inference via %s (profile %s, model %s)\n' \
    "$engine" "$compose_file" "$MODEL_PROFILE" "$MODEL_ID"
exec "${compose_cmd[@]}"
