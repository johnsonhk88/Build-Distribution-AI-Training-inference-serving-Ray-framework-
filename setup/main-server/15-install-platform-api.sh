#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Install Python package and enable local FastAPI control API on 127.0.0.1:8088.\n'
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
unit_source="$repo_root/deploy/systemd/ai-platform-api.service"
venv_dir="$AI_PLATFORM_ROOT/venv"
env_file="$AI_PLATFORM_ETC_DIR/main-server.env"

ensure_directory "$AI_PLATFORM_ROOT" 0750
ensure_directory "$AI_PLATFORM_ETC_DIR" 0750

if [ ! -f "$env_file" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: would create %s from example template\n' "$env_file"
    else
        install -m 0640 "$repo_root/examples/main-server/platform.env.example" "$env_file"
        chown "root:$AI_PLATFORM_GROUP" "$env_file"
        printf 'Created %s — set REMOTE_API_KEY and model settings before enabling tunnels.\n' "$env_file"
    fi
fi

run python3 -m venv "$venv_dir"
run "$venv_dir/bin/pip" install --upgrade pip
run "$venv_dir/bin/pip" install -e "$repo_root[api]"
run install -m 0644 "$unit_source" /etc/systemd/system/ai-platform-api.service
run systemctl daemon-reload
run systemctl enable ai-platform-api.service
run systemctl restart ai-platform-api.service

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would install platform API bound to 127.0.0.1:8088\n'
else
    printf 'Platform API installed on 127.0.0.1:8088\n'
fi
