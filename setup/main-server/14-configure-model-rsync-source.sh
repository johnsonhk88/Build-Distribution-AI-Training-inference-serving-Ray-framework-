#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Create read-only model sync user and authorized_keys path for laptop rsync.\n'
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

if ! getent passwd ai-sync >/dev/null 2>&1; then
    run useradd --system --home-dir /var/lib/ai-sync --create-home --shell /usr/sbin/nologin ai-sync
fi

run usermod -a -G "$AI_PLATFORM_GROUP" ai-sync
run install -d -m 0700 /var/lib/ai-sync/.ssh
run touch /var/lib/ai-sync/.ssh/authorized_keys
run chmod 0600 /var/lib/ai-sync/.ssh/authorized_keys
run chown -R ai-sync:ai-sync /var/lib/ai-sync/.ssh
run chmod 0750 "$AI_PLATFORM_MODELS_DIR"
run chown "root:$AI_PLATFORM_GROUP" "$AI_PLATFORM_MODELS_DIR"

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would create ai-sync user for read-only model rsync from %s\n' "$AI_PLATFORM_MODELS_DIR"
else
    printf 'Model rsync source ready. Append the laptop public key to /var/lib/ai-sync/.ssh/authorized_keys\n'
    printf 'Suggested forced command example:\n'
    printf '  command="rrsync -ro %s",no-agent-forwarding,no-port-forwarding,no-pty,no-user-rc ssh-ed25519 AAAA... laptop\n' "$AI_PLATFORM_MODELS_DIR"
fi
