#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Configure hostname ray-head and Avahi advertisement as ray-head.local\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" != "1" ]; then
    require_root
fi

run hostnamectl set-hostname ray-head
run apt-get update
run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends avahi-daemon libnss-mdns
run systemctl enable --now avahi-daemon
run bash -c 'grep -q "ray-head" /etc/hosts || echo "127.0.1.1 ray-head" >> /etc/hosts'

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would advertise ray-head.local via Avahi\n'
else
    printf 'Configured hostname ray-head for mDNS discovery.\n'
fi
