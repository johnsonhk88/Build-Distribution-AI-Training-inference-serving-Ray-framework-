#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'rsync approved laptop model profiles from the main server.\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" != "1" ]; then
    require_root
fi

validate_platform_paths
ensure_directory "$AI_PLATFORM_MODELS_DIR" 0750

source_path=${MODEL_SYNC_SOURCE:-}
if [ -z "$source_path" ]; then
    installer_error "MODEL_SYNC_SOURCE is required (example: ai-sync@ray-head.local:)"
    exit 1
fi

# Laptop first-version approved model only.
model_name=${LAPTOP_MODEL_ID:-cyankiwi/Qwen3.5-2B-AWQ-4bit}
identity=${MODEL_SYNC_SSH_IDENTITY:-/etc/ai-platform/ssh/id_ed25519}

run mkdir -p -- "$AI_PLATFORM_MODELS_DIR/$model_name"
run rsync -az --delete \
    -e "ssh -i $identity -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new" \
    "$source_path$model_name/" \
    "$AI_PLATFORM_MODELS_DIR/$model_name/"

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would rsync model %s from %s into %s\n' "$model_name" "$source_path" "$AI_PLATFORM_MODELS_DIR"
else
    printf 'Model sync completed for %s\n' "$model_name"
fi
