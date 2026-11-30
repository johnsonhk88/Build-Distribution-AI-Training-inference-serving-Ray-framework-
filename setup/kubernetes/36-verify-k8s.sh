#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/lib.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Verify ai-platform pods, API, inference, RustFS, and RayCluster.\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would list pods and curl /health /v1/models via port-forward\n'
    exit 0
fi

k -n "$AI_PLATFORM_NS" get pods -o wide
k -n "$RAY_SYSTEM_NS" get pods 2>/dev/null || true

if k -n "$AI_PLATFORM_NS" get deploy api >/dev/null 2>&1; then
    printf 'API deployment: present\n'
else
    printf 'API deployment: missing\n'
fi
if k -n "$AI_PLATFORM_NS" get deploy inference >/dev/null 2>&1; then
    printf 'Inference deployment: present\n'
else
    printf 'Inference deployment: missing\n'
fi
if k -n "$AI_PLATFORM_NS" get sts rustfs >/dev/null 2>&1; then
    printf 'RustFS statefulset: present\n'
else
    printf 'RustFS statefulset: missing\n'
fi
if k -n "$AI_PLATFORM_NS" get deploy mlflow >/dev/null 2>&1; then
    printf 'MLflow deployment: present (optional)\n'
else
    printf 'MLflow deployment: not installed (optional phase 37)\n'
fi

printf 'Verify locally after port-forward:\n'
printf '  kubectl -n %s port-forward svc/api 8088:8088\n' "$AI_PLATFORM_NS"
printf '  curl -sS http://127.0.0.1:8088/health\n'
printf 'Kubernetes verification completed.\n'
