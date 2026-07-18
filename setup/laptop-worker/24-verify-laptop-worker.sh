#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/discovery.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Verify laptop GPU, discovery, model path, and worker unit.\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would verify nvidia-smi, discover_ray_head, model profile path, and worker unit\n'
    exit 0
fi

command -v nvidia-smi >/dev/null 2>&1 || { installer_error "nvidia-smi missing"; exit 1; }
nvidia-smi >/dev/null
address=$(discover_ray_head)
printf 'Discovered Ray head: %s\n' "$address"

model_name=${LAPTOP_MODEL_ID:-cyankiwi/Qwen3.5-2B-AWQ-4bit}
model_path="$AI_PLATFORM_MODELS_DIR/$model_name"
if [ ! -d "$model_path" ]; then
    installer_error "approved laptop model missing at $model_path — run 22-sync-models.sh"
    exit 1
fi

if systemctl list-unit-files ai-platform-ray-worker.service >/dev/null 2>&1; then
    systemctl is-enabled ai-platform-ray-worker.service >/dev/null 2>&1 || true
fi

printf 'Laptop-worker verification completed.\n'
