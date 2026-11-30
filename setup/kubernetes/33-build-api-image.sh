#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/lib.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Build ai-platform-api:local and import it into MicroK8s containerd.\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

repo_root=$(cd -- "$script_directory/../.." && pwd)

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + docker build -t ai-platform-api:local -f deploy/k8s/api/Dockerfile .\n'
    printf 'DRY RUN: + docker save | microk8s ctr image import\n'
    exit 0
fi

docker build -t ai-platform-api:local -f "$repo_root/deploy/k8s/api/Dockerfile" "$repo_root"
tmp=$(mktemp /tmp/ai-platform-api.XXXXXX.tar)
docker save ai-platform-api:local -o "$tmp"
microk8s ctr image import "$tmp"
rm -f "$tmp"
printf 'Imported ai-platform-api:local into MicroK8s.\n'
