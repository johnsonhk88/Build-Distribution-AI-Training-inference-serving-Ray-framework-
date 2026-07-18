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

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: preflight would verify root access, Ubuntu 24.04, and apt-get\n'
    exit 0
fi

require_root

if [ ! -r /etc/os-release ]; then
    installer_error "cannot read /etc/os-release"
    exit 1
fi

. /etc/os-release
if [ "${ID:-}" != "ubuntu" ] || [ "${VERSION_ID%%.*}" != "24" ]; then
    installer_error "Ubuntu 24.04 is required"
    exit 1
fi

if ! command -v apt-get >/dev/null 2>&1; then
    installer_error "apt-get is required"
    exit 1
fi

printf 'Preflight checks passed for Ubuntu %s.\n' "$VERSION_ID"
