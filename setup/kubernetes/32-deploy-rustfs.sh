#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/lib.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Deploy RustFS StatefulSet and bucket-init Job.\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

repo_root=$(cd -- "$script_directory/../.." && pwd)

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + kubectl apply -k deploy/k8s/rustfs && wait for rustfs ready\n'
    exit 0
fi

k apply -k "$repo_root/deploy/k8s/rustfs"
k -n "$AI_PLATFORM_NS" rollout status statefulset/rustfs --timeout=180s
k -n "$AI_PLATFORM_NS" delete job rustfs-bucket-init --ignore-not-found
k apply -f "$repo_root/deploy/k8s/rustfs/bucket-job.yaml"
k -n "$AI_PLATFORM_NS" wait --for=condition=complete job/rustfs-bucket-init --timeout=180s || true
printf 'RustFS deployed. S3 hostPort 9000, console: kubectl -n %s port-forward svc/rustfs 9001:9001\n' \
    "$AI_PLATFORM_NS"
