#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run] [--profile P] [--model-id ORG/NAME] [--model-path PATH]\n' "${0##*/}"
    printf '       %s [--engine vllm|sglang] [--revision REV] [--download-only]\n' "${0##*/}"
    printf 'Download a model profile and start Docker vLLM or SGLang on 127.0.0.1:8000.\n'
}

DRY_RUN=${DRY_RUN:-0}
profile=""
model_id=""
model_path=""
revision=""
engine=""
download_only=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --profile)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            profile=$2
            shift 2
            ;;
        --profile=*) profile=${1#*=}; shift ;;
        --model-id)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            model_id=$2
            shift 2
            ;;
        --model-id=*) model_id=${1#*=}; shift ;;
        --model-path)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            model_path=$2
            shift 2
            ;;
        --model-path=*) model_path=${1#*=}; shift ;;
        --revision)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            revision=$2
            shift 2
            ;;
        --revision=*) revision=${1#*=}; shift ;;
        --engine)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            engine=$2
            shift 2
            ;;
        --engine=*) engine=${1#*=}; shift ;;
        --download-only|--no-serve) download_only=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *)
            printf 'ERROR: unknown argument: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [ "${DRY_RUN:-0}" != "1" ]; then
    require_root
fi

repo_root=$(cd -- "$script_directory/../.." && pwd)
venv_dir="$AI_PLATFORM_ROOT/venv"
app_dir="$AI_PLATFORM_ROOT/app"
inference_dir="$AI_PLATFORM_ROOT/inference"
env_file="$AI_PLATFORM_ETC_DIR/main-server.env"
host_stack="$repo_root/scripts/host-stack.sh"
modelctl="$repo_root/scripts/modelctl.sh"
models_config="$AI_PLATFORM_ETC_DIR/model-profiles.yaml"

read_env_value() {
    local key=$1
    local default=$2
    local line
    if [ ! -f "$env_file" ]; then
        printf '%s' "$default"
        return 0
    fi
    line=$(grep -E "^${key}=" "$env_file" | tail -n 1 || true)
    if [ -z "$line" ]; then
        printf '%s' "$default"
        return 0
    fi
    printf '%s' "${line#*=}"
}

load_model_env() {
    local key value
    for key in \
        MODEL_PROFILE MODEL_ID MODEL_REVISION MODEL_PATH MODEL_HOST_PATH SERVED_MODEL_NAME \
        MAX_MODEL_LEN GPU_MEMORY_UTILIZATION MODEL_DTYPE MODEL_TRUST_REMOTE_CODE \
        MODEL_TEXT_ONLY MINIMUM_FREE_VRAM_GIB INFERENCE_ENGINE VLLM_IMAGE SGLANG_IMAGE; do
        value=$(read_env_value "$key" "")
        if [ -n "$value" ]; then
            export "$key=$value"
        fi
    done
    if [ -z "${MODEL_HOST_PATH:-}" ] && [ -n "${MODEL_PATH:-}" ]; then
        export MODEL_HOST_PATH="$MODEL_PATH"
    fi
}

load_model_env

if [ ! -x "$venv_dir/bin/python" ]; then
    run python3 -m venv "$venv_dir"
fi
run "$venv_dir/bin/pip" install --upgrade pip
run "$venv_dir/bin/pip" install "huggingface_hub>=2.0.0" "PyYAML>=6.0"

# A single --model-id is an ad-hoc generic profile unless a profile was named.
if [ -n "$model_id" ] && [ -z "$profile" ]; then
    profile=generic
fi

[ -n "$profile" ] && export MODEL_PROFILE="$profile" || true
[ -n "$model_id" ] && export MODEL_ID="$model_id" || true
[ -n "$model_path" ] && export MODEL_HOST_PATH="$model_path" || true
[ -n "$revision" ] && export MODEL_REVISION="$revision" || true

engine=${engine:-${INFERENCE_ENGINE:-vllm}}
engine=$(printf '%s' "$engine" | tr '[:upper:]' '[:lower:]')
case "$engine" in
    vllm|sglang) ;;
    *)
        installer_error "INFERENCE_ENGINE must be vllm or sglang, got $engine"
        exit 2
        ;;
esac
export INFERENCE_ENGINE=$engine

model_args=(--engine "$engine")
if [ -n "$profile" ]; then model_args+=(--profile "$profile"); fi
if [ -n "$model_id" ]; then model_args+=(--model-id "$model_id"); fi
if [ -n "$model_path" ]; then model_args+=(--model-path "$model_path"); fi
if [ -n "$revision" ]; then model_args+=(--revision "$revision"); fi

if ! model_environment=$("$modelctl" env --format env "${model_args[@]}"); then
    exit 1
fi
# shellcheck disable=SC2046
eval "$model_environment"
requested_model_path=$model_path
model_path=$MODEL_HOST_PATH

if [ -f "$env_file" ] && { [ -n "$profile" ] || [ -n "$model_id" ] || [ -n "$requested_model_path" ] || [ -n "$revision" ]; }; then
    run "$modelctl" select --env-file "$env_file" "${model_args[@]}"
fi

vllm_image=$(read_env_value VLLM_IMAGE "${VLLM_IMAGE:-vllm/vllm-openai:v0.34.0}")
sglang_image=$(read_env_value SGLANG_IMAGE "${SGLANG_IMAGE:-lmsysorg/sglang:latest}")
if [ "$engine" = sglang ]; then
    pull_image=$sglang_image
else
    pull_image=$vllm_image
fi

ensure_directory "$AI_PLATFORM_MODELS_DIR" 0750
ensure_directory "$AI_PLATFORM_ETC_DIR" 0750
ensure_directory "$(dirname "$models_config")" 0750
run install -d -m 0755 "$app_dir"
run install -d -m 0755 "$inference_dir"
run install -d -m 0755 "$AI_PLATFORM_ROOT/bin"
run rsync -a --delete "$repo_root/scripts/" "$app_dir/scripts/"
run rsync -a --delete "$repo_root/src/" "$app_dir/src/"
run rsync -a --delete "$repo_root/configs/" "$app_dir/configs/"
run rsync -a --delete "$repo_root/deploy/inference/" "$inference_dir/"
run chmod 0755 "$app_dir/scripts/serve_inference_docker.sh" "$app_dir/scripts/modelctl.sh"
run install -m 0755 "$modelctl" "$AI_PLATFORM_ROOT/bin/modelctl.sh"
if [ ! -f "$models_config" ]; then
    run install -m 0640 "$repo_root/configs/model-profiles.yaml" "$models_config"
fi

require_docker_gpu() {
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: + docker info (NVIDIA Container Toolkit required for inference)\n'
        return 0
    fi
    command -v docker >/dev/null 2>&1 || {
        installer_error "docker is required for inference (install Docker Engine)"
        return 1
    }
    docker info >/dev/null 2>&1 || {
        installer_error "docker daemon is not reachable"
        return 1
    }
    if ! docker info 2>/dev/null | grep -qiE 'nvidia|runtimes.*nvidia'; then
        installer_error "NVIDIA Container Toolkit is required so Docker can use --gpus all"
        printf 'Install: https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html\n' >&2
        return 1
    fi
}

if [ ! -f "$model_path/config.json" ]; then
    download_args=(--profile "$MODEL_PROFILE")
    if [ -n "$model_id" ]; then download_args+=(--model-id "$model_id"); fi
    if [ -n "$model_path" ]; then download_args+=(--destination "$model_path"); fi
    if [ -n "$revision" ]; then download_args+=(--revision "$revision"); fi
    run "$venv_dir/bin/python" "$app_dir/scripts/download_model.py" "${download_args[@]}"
else
    printf 'Model already present at %s\n' "$model_path"
fi

if [ "$download_only" = "1" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: downloaded model only; inference not started\n'
    else
        printf 'Model ready at %s (inference not started).\n' "$model_path"
    fi
    exit 0
fi

require_docker_gpu

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + docker network inspect ai-platform || docker network create ai-platform\n'
else
    docker network inspect ai-platform >/dev/null 2>&1 || \
        docker network create --label ai-platform.network=1 ai-platform
fi
run docker pull "$pull_image"

run install -d -m 0755 "$AI_PLATFORM_ROOT/bin"
run install -m 0755 "$host_stack" "$AI_PLATFORM_ROOT/bin/host-stack.sh"

engine_args=()
if [ -n "$profile" ]; then engine_args+=(--profile "$profile"); fi
if [ -n "$model_id" ]; then engine_args+=(--model-id "$model_id"); fi
if [ -n "$model_path" ]; then engine_args+=(--model-path "$model_path"); fi
if [ -n "$revision" ]; then engine_args+=(--revision "$revision"); fi
run "$host_stack" engine "$engine" "${engine_args[@]}"

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would download profile %s and start Docker %s on 127.0.0.1:8000\n' \
        "$MODEL_PROFILE" "$engine"
else
    printf '%s started via host-stack (profile %s, model %s). Wait for model load, then:\n' \
        "$engine" "$MODEL_PROFILE" "$MODEL_ID"
    printf '  curl -sS http://127.0.0.1:8000/v1/models\n'
    printf '  ./scripts/host-stack.sh logs %s\n' "$engine"
fi
