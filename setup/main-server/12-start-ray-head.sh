#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Create platform venv with Ray, install and enable private Ray head unit.\n'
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
unit_source="$repo_root/deploy/systemd/ai-platform-ray-head.service"
venv_dir="$AI_PLATFORM_ROOT/venv"
ray_bin="$venv_dir/bin/ray"

ensure_directory "$AI_PLATFORM_ROOT" 0750
run chown "root:$AI_PLATFORM_GROUP" "$AI_PLATFORM_ROOT"

if [ ! -x "$venv_dir/bin/python" ]; then
    run python3 -m venv "$venv_dir"
fi

run "$venv_dir/bin/pip" install --upgrade pip
# Core Ray for head/worker control plane. vLLM/serve extras come in later inference phase.
run "$venv_dir/bin/pip" install "ray[default]>=2.40.0"

if [ ! -x "$ray_bin" ]; then
    installer_error "ray binary missing after install: $ray_bin"
    exit 1
fi

run install -d -m 0755 /etc/systemd/system
run install -m 0644 "$unit_source" /etc/systemd/system/ai-platform-ray-head.service
run systemctl daemon-reload
run systemctl enable ai-platform-ray-head.service
run systemctl restart ai-platform-ray-head.service

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would install Ray into %s and start private Ray head\n' "$venv_dir"
else
    printf 'Ray head service enabled using %s\n' "$ray_bin"
    sleep 2
    systemctl --no-pager --full status ai-platform-ray-head.service || true
fi
