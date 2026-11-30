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
venv_dir="$AI_PLATFORM_ROOT/venv"
env_file="$AI_PLATFORM_ETC_DIR/main-server.env"
host_stack="$repo_root/scripts/host-stack.sh"
modelctl="$repo_root/scripts/modelctl.sh"
app_dir="$AI_PLATFORM_ROOT/app"
models_config="$AI_PLATFORM_ETC_DIR/model-profiles.yaml"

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

if [ ! -f "$models_config" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: would create %s from configs/model-profiles.yaml\n' "$models_config"
    else
        install -m 0640 "$repo_root/configs/model-profiles.yaml" "$models_config"
        chown "root:$AI_PLATFORM_GROUP" "$models_config"
    fi
fi

run python3 -m venv "$venv_dir"
run "$venv_dir/bin/pip" install --upgrade pip
run "$venv_dir/bin/pip" install -e "$repo_root[api,download]"
run install -d -m 0755 "$AI_PLATFORM_ROOT/bin"
run install -m 0755 "$host_stack" "$AI_PLATFORM_ROOT/bin/host-stack.sh"
run install -m 0755 "$modelctl" "$AI_PLATFORM_ROOT/bin/modelctl.sh"
run install -d -m 0755 "$app_dir"
run rsync -a --delete "$repo_root/configs/" "$app_dir/configs/"
run rsync -a --delete "$repo_root/src/" "$app_dir/src/"
run install -d -m 0755 "$app_dir/scripts"
run rsync -a --delete "$repo_root/scripts/" "$app_dir/scripts/"
run "$host_stack" up api

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would install platform API bound to 127.0.0.1:8088 via host-stack.sh\n'
else
    printf 'Platform API started on 127.0.0.1:8088 (host-stack, no systemd)\n'
fi
