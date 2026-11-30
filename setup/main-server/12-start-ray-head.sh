#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Create platform venv with Ray and start the private Ray head via host-stack.sh.\n'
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
ray_bin="$venv_dir/bin/ray"
host_stack="$repo_root/scripts/host-stack.sh"

ensure_directory "$AI_PLATFORM_ROOT" 0750
run chown "root:$AI_PLATFORM_GROUP" "$AI_PLATFORM_ROOT"

if [ ! -x "$venv_dir/bin/python" ]; then
    run python3 -m venv "$venv_dir"
fi

run "$venv_dir/bin/pip" install --upgrade pip
# Core Ray for head/worker control plane. Docker vLLM/SGLang come in the inference phase.
run "$venv_dir/bin/pip" install "ray[default]>=2.40.0"

if [ ! -x "$ray_bin" ]; then
    installer_error "ray binary missing after install: $ray_bin"
    exit 1
fi

run install -d -m 0755 "$AI_PLATFORM_ROOT/bin"
run install -m 0755 "$host_stack" "$AI_PLATFORM_ROOT/bin/host-stack.sh"
if [ -f "$repo_root/deploy/logrotate/ai-platform" ]; then
    run install -m 0644 "$repo_root/deploy/logrotate/ai-platform" /etc/logrotate.d/ai-platform
fi
run "$host_stack" up ray

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would install Ray into %s and start private Ray head via host-stack.sh\n' "$venv_dir"
else
    printf 'Ray head started using %s (host-stack, no systemd)\n' "$ray_bin"
    sleep 2
    "$host_stack" status ray || true
fi
