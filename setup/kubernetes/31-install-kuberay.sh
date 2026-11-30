#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/lib.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Install KubeRay operator %s into namespace %s.\n' "$KUBERAY_CHART_VERSION" "$RAY_SYSTEM_NS"
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + helm repo add kuberay && helm install kuberay-operator %s -n %s\n' \
        "$KUBERAY_CHART_VERSION" "$RAY_SYSTEM_NS"
    exit 0
fi

if [ "${EUID}" -ne 0 ]; then
    require_root
fi

h repo add kuberay https://ray-project.github.io/kuberay-helm/ >/dev/null 2>&1 || true
h repo update kuberay >/dev/null
k create namespace "$RAY_SYSTEM_NS" --dry-run=client -o yaml | k apply -f -
h upgrade --install kuberay-operator kuberay/kuberay-operator \
    --version "$KUBERAY_CHART_VERSION" \
    --namespace "$RAY_SYSTEM_NS" \
    --wait --timeout 180s

printf 'KubeRay operator %s installed in %s\n' "$KUBERAY_CHART_VERSION" "$RAY_SYSTEM_NS"
k -n "$RAY_SYSTEM_NS" get pods
