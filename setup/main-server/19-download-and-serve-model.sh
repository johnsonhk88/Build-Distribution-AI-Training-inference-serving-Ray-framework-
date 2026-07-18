#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Download unsloth/Qwen3.5-9B, install vLLM nightly if needed, enable local inference unit.\n'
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
unit_source="$repo_root/deploy/systemd/ai-platform-vllm.service"

ensure_directory "$AI_PLATFORM_MODELS_DIR" 0750
run install -d -m 0755 "$app_dir"
run rsync -a --delete "$repo_root/scripts/" "$app_dir/scripts/"
run rsync -a --delete "$repo_root/src/" "$app_dir/src/"

# Triton/vLLM compile Python.h + CUDA helpers at first Qwen3.5 load.
run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential \
    python3-dev \
    python3.12-dev \
    gcc \
    g++

run "$venv_dir/bin/pip" install --upgrade pip
run "$venv_dir/bin/pip" install "huggingface_hub>=0.24.0"
# Prefer current vLLM. Fall back to PyPI if nightly index flags are unsupported.
if ! run "$venv_dir/bin/pip" install "vllm" --extra-index-url https://wheels.vllm.ai/nightly; then
    run "$venv_dir/bin/pip" install "vllm"
fi

if [ ! -f "$model_path/config.json" ]; then
    run env MODEL_SOURCE=unsloth/Qwen3.5-9B MODEL_PATH="$model_path" \
        "$venv_dir/bin/python" "$app_dir/scripts/download_model.py"
else
    printf 'Model already present at %s\n' "$model_path"
fi

run install -m 0644 "$unit_source" /etc/systemd/system/ai-platform-vllm.service
run systemctl daemon-reload
run systemctl enable ai-platform-vllm.service
run systemctl restart ai-platform-vllm.service

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would download model and start vLLM on 127.0.0.1:8000\n'
else
    printf 'vLLM service enabled. Wait for model load, then:\n'
    printf '  curl -sS http://127.0.0.1:8000/v1/models\n'
    printf '  journalctl -u ai-platform-vllm.service -f\n'
fi
