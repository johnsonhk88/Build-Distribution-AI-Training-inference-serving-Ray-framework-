#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/lib.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Deploy the FastAPI control plane (ClusterIP :8088).\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

repo_root=$(cd -- "$script_directory/../.." && pwd)

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + kubectl apply -k deploy/k8s/api && apply RayCluster\n'
    exit 0
fi

k apply -k "$repo_root/deploy/k8s/api"
k -n "$AI_PLATFORM_NS" rollout status deployment/api --timeout=180s
k apply -f "$repo_root/deploy/k8s/ray/raycluster.yaml" || true
printf 'API deployed. Port-forward: kubectl -n %s port-forward svc/api 8088:8088\n' "$AI_PLATFORM_NS"
