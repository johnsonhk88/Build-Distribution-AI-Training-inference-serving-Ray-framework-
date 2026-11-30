#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/discovery.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Discover the Ray head and start this node as a private worker.\n'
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
host_stack="$repo_root/scripts/host-stack.sh"
address=$(discover_ray_head)

run bash -c "printf 'RAY_HEAD_ADDRESS=%s\n' '$address' > '$AI_PLATFORM_ETC_DIR/ray-worker.env'"
run chmod 0640 "$AI_PLATFORM_ETC_DIR/ray-worker.env"
run install -d -m 0755 "$AI_PLATFORM_ROOT/bin"
run install -m 0755 "$host_stack" "$AI_PLATFORM_ROOT/bin/host-stack.sh"
run env RAY_HEAD_ADDRESS="$address" "$host_stack" up worker

# Explicit worker join command for dry-run visibility and manual recovery.
run "$AI_PLATFORM_ROOT/venv/bin/ray" start --address="$address" --num-gpus=1 --block=false || true

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would join Ray worker to %s via host-stack.sh\n' "$address"
else
    printf 'Laptop worker joined Ray head at %s (host-stack, no systemd)\n' "$address"
fi
