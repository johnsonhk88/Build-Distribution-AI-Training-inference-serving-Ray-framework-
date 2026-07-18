#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/lib/common.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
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

if [ "${DRY_RUN:-0}" != "1" ]; then
    require_root
fi

run apt-get update
run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    python3 \
    python3-pip \
    python3-venv
