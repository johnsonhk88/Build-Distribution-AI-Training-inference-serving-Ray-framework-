#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/lib/discovery.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Discovery order: RAY_HEAD_ADDRESS, RAY_HEAD_TAILSCALE_HOST, ray-head.local\n'
}

case "${1:-}" in
    --dry-run)
        DRY_RUN=1
        shift
        ;;
    -h|--help)
        usage
        exit 0
        ;;
esac

if [ "$#" -ne 0 ]; then
    usage >&2
    exit 2
fi

if [ "${DRY_RUN:-0}" = "1" ]; then
    if address=$(discover_ray_head); then
        printf 'DRY RUN: would use Ray head %s\n' "$address"
        exit 0
    fi
    exit 1
fi

discover_ray_head
