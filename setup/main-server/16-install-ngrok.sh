#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Install optional ngrok tunnel forwarding only to 127.0.0.1:8088\n'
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
config_dir="$AI_PLATFORM_ETC_DIR"
example="$repo_root/examples/main-server/ngrok.yml.example"
unit_source="$repo_root/deploy/systemd/ai-platform-ngrok.service"

ensure_directory "$config_dir" 0750
run install -m 0640 "$example" "$config_dir/ngrok.yml"
run chown "root:$AI_PLATFORM_GROUP" "$config_dir/ngrok.yml"
run install -m 0644 "$unit_source" /etc/systemd/system/ai-platform-ngrok.service
run systemctl daemon-reload

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would install ngrok unit targeting 127.0.0.1:8088 only\n'
else
    printf 'ngrok unit installed but not started. Set NGROK_AUTHTOKEN, edit %s/ngrok.yml, then: systemctl enable --now ai-platform-ngrok\n' "$config_dir"
fi
