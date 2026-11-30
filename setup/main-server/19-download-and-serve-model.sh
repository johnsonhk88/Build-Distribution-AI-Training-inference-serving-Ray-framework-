#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Download unsloth/Qwen3.5-9B and enable Docker vLLM or SGLang on 127.0.0.1:8000.\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" != "1" ]; then
    require_root
fi

repo_root=$(cd -- "$script_directory/../.." && pwd)
venv_dir="$AI_PLATFORM_ROOT/venv"
model_path="$AI_PLATFORM_MODELS_DIR/unsloth/Qwen3.5-9B"
app_dir="$AI_PLATFORM_ROOT/app"
inference_dir="$AI_PLATFORM_ROOT/inference"
env_file="$AI_PLATFORM_ETC_DIR/main-server.env"
vllm_unit="$repo_root/deploy/systemd/ai-platform-vllm.service"
sglang_unit="$repo_root/deploy/systemd/ai-platform-sglang.service"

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

engine=$(read_env_value INFERENCE_ENGINE "${INFERENCE_ENGINE:-vllm}")
engine=$(printf '%s' "$engine" | tr '[:upper:]' '[:lower:]')
case "$engine" in
    vllm|sglang) ;;
    *)
        installer_error "INFERENCE_ENGINE must be vllm or sglang, got $engine"
        exit 2
        ;;
esac

vllm_image=$(read_env_value VLLM_IMAGE "${VLLM_IMAGE:-vllm/vllm-openai:v0.34.0}")
sglang_image=$(read_env_value SGLANG_IMAGE "${SGLANG_IMAGE:-lmsysorg/sglang:latest}")
if [ "$engine" = sglang ]; then
    pull_image=$sglang_image
    enable_unit=ai-platform-sglang.service
    disable_unit=ai-platform-vllm.service
else
    pull_image=$vllm_image
    enable_unit=ai-platform-vllm.service
    disable_unit=ai-platform-sglang.service
fi

ensure_directory "$AI_PLATFORM_MODELS_DIR" 0750
run install -d -m 0755 "$app_dir"
run install -d -m 0755 "$inference_dir"
run rsync -a --delete "$repo_root/scripts/" "$app_dir/scripts/"
run rsync -a --delete "$repo_root/src/" "$app_dir/src/"
run rsync -a --delete "$repo_root/deploy/inference/" "$inference_dir/"
run chmod 0755 "$app_dir/scripts/serve_inference_docker.sh"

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

require_docker_gpu

run "$venv_dir/bin/pip" install --upgrade pip
run "$venv_dir/bin/pip" install "huggingface_hub>=2.0.0"

if [ ! -f "$model_path/config.json" ]; then
    run env MODEL_SOURCE=unsloth/Qwen3.5-9B MODEL_PATH="$model_path" \
        "$venv_dir/bin/python" "$app_dir/scripts/download_model.py"
else
    printf 'Model already present at %s\n' "$model_path"
fi

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + docker network inspect ai-platform || docker network create ai-platform\n'
else
    docker network inspect ai-platform >/dev/null 2>&1 || \
        docker network create --label ai-platform.network=1 ai-platform
fi
run docker pull "$pull_image"

run install -m 0644 "$vllm_unit" /etc/systemd/system/ai-platform-vllm.service
run install -m 0644 "$sglang_unit" /etc/systemd/system/ai-platform-sglang.service
run systemctl daemon-reload
run systemctl disable --now "$disable_unit" >/dev/null 2>&1 || true
run systemctl enable "$enable_unit"
run systemctl restart "$enable_unit"

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would download model and start Docker %s on 127.0.0.1:8000\n' "$engine"
else
    printf '%s service enabled. Wait for model load, then:\n' "$engine"
    printf '  curl -sS http://127.0.0.1:8000/v1/models\n'
    printf '  journalctl -u %s -f\n' "$enable_unit"
fi
