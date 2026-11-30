#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/discovery.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Verify laptop GPU, discovery, model path, and host-stack worker.\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would verify nvidia-smi, discover_ray_head, model profile path, and host-stack worker\n'
    exit 0
fi

command -v nvidia-smi >/dev/null 2>&1 || { installer_error "nvidia-smi missing"; exit 1; }
nvidia-smi >/dev/null
address=$(discover_ray_head)
printf 'Discovered Ray head: %s\n' "$address"

laptop_env="$AI_PLATFORM_ETC_DIR/laptop-worker.env"
if [ -f "$laptop_env" ] && [ "${EUID}" -eq 0 ]; then
    load_env_file "$laptop_env" || true
fi

model_name=${LAPTOP_MODEL_ID:-}
repo_root=$(cd -- "$script_directory/../.." && pwd)
modelctl="$repo_root/scripts/modelctl.sh"
model_args=(--profile "${MODEL_PROFILE:-laptop}")
if [ -n "$model_name" ]; then
    model_args+=(--model-id "$model_name")
fi
if ! model_environment=$("$modelctl" env --format env "${model_args[@]}"); then
    exit 1
fi
# shellcheck disable=SC2046
eval "$model_environment"
model_path="$MODEL_HOST_PATH"
if [ ! -d "$model_path" ]; then
    installer_error "approved laptop model missing at $model_path — run 22-sync-models.sh"
    exit 1
fi

if [ -x /opt/ai-platform/bin/host-stack.sh ]; then
    /opt/ai-platform/bin/host-stack.sh status worker || true
fi

printf 'Laptop-worker verification completed.\n'
