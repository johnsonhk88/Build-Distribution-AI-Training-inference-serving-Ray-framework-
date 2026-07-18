#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Install MinIO client config for the laptop worker (LAN-only).\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" != "1" ]; then
    require_root
fi

ensure_directory "$AI_PLATFORM_ETC_DIR" 0750
env_file="$AI_PLATFORM_ETC_DIR/minio-client.env"
example_repo=$(cd -- "$script_directory/../.." && pwd)/examples/laptop-worker/minio-client.env.example

if [ ! -f "$env_file" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: would copy %s to %s\n' "$example_repo" "$env_file"
    else
        install -m 0640 "$example_repo" "$env_file"
        chown "root:$AI_PLATFORM_GROUP" "$env_file"
    fi
fi

run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends curl ca-certificates
run bash -c 'command -v mc >/dev/null || curl -fsSL https://dl.min.io/client/mc/release/linux-amd64/mc -o /usr/local/bin/mc && chmod +x /usr/local/bin/mc'

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would configure MinIO client from %s\n' "$env_file"
else
    printf 'Edit %s with shared lab MinIO credentials, then test with: mc ls platform\n' "$env_file"
fi
