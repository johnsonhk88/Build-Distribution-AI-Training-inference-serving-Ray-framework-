#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Install optional Cloudflare Tunnel config targeting 127.0.0.1:8088 only\n'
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
example="$repo_root/examples/main-server/cloudflared-config.yml.example"
unit_source="$repo_root/deploy/systemd/ai-platform-cloudflared.service"
config_dir=/etc/cloudflared

run install -d -m 0750 "$config_dir"
run install -m 0640 "$example" "$config_dir/config.yml"
run install -m 0644 "$unit_source" /etc/systemd/system/ai-platform-cloudflared.service
run systemctl daemon-reload

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would install cloudflared unit targeting 127.0.0.1:8088 only\n'
else
    printf 'cloudflared unit installed but not started.\n'
    printf 'Place tunnel credentials under /etc/cloudflared/, enable Cloudflare Access, then: systemctl enable --now ai-platform-cloudflared\n'
fi
