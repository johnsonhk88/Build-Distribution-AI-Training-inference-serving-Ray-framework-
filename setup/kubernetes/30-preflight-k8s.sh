#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"
source "$script_directory/lib.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Check MicroK8s/GPU, stop host-stack conflicts, create namespace and secrets.\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" != "1" ]; then
    require_root
fi

repo_root=$(cd -- "$script_directory/../.." && pwd)
host_stack="$repo_root/scripts/host-stack.sh"

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would verify microk8s, GPU allocatable, stop host-stack, apply namespace/secrets\n'
    exit 0
fi

command -v microk8s >/dev/null 2>&1 || {
    installer_error "microk8s is required"
    exit 1
}
microk8s status --wait-ready >/dev/null

gpu=$(k get node -o jsonpath='{.items[0].status.allocatable.nvidia\.com/gpu}' || true)
if [ "${gpu:-0}" = "0" ] || [ -z "$gpu" ]; then
    installer_error "no allocatable nvidia.com/gpu — enable the gpu/nvidia add-on"
    exit 1
fi
printf 'GPU allocatable: %s\n' "$gpu"

if [ -x "$host_stack" ]; then
    printf 'Stopping host-stack to free GPU and ports...\n'
    "$host_stack" down all || true
fi

k apply -k "$repo_root/deploy/k8s/base"

api_key=""
if [ -f "$AI_PLATFORM_ETC_DIR/main-server.env" ]; then
    api_key=$(grep -E '^REMOTE_API_KEY=' "$AI_PLATFORM_ETC_DIR/main-server.env" | tail -n 1 | cut -d= -f2- || true)
fi
if [ -z "$api_key" ]; then
    api_key=$(openssl rand -hex 32)
    printf 'Generated REMOTE_API_KEY for Kubernetes secret (not written to main-server.env).\n'
fi

rustfs_user=aiplatform
rustfs_secret=""
if [ -f "$AI_PLATFORM_ETC_DIR/rustfs.env" ]; then
    rustfs_user=$(grep -E '^RUSTFS_ACCESS_KEY=' "$AI_PLATFORM_ETC_DIR/rustfs.env" | tail -n 1 | cut -d= -f2- || true)
    rustfs_secret=$(grep -E '^RUSTFS_SECRET_KEY=' "$AI_PLATFORM_ETC_DIR/rustfs.env" | tail -n 1 | cut -d= -f2- || true)
    rustfs_user=${rustfs_user:-aiplatform}
fi
if [ -z "$rustfs_secret" ]; then
    rustfs_secret=$(openssl rand -hex 24)
    printf 'Generated RustFS secret for Kubernetes (host rustfs.env missing).\n'
fi

k -n "$AI_PLATFORM_NS" create secret generic api-credentials \
    --from-literal=remote-api-key="$api_key" \
    --dry-run=client -o yaml | k apply -f -
k -n "$AI_PLATFORM_NS" create secret generic rustfs-credentials \
    --from-literal=access-key="$rustfs_user" \
    --from-literal=secret-key="$rustfs_secret" \
    --dry-run=client -o yaml | k apply -f -

printf 'Preflight ok. Namespace %s ready.\n' "$AI_PLATFORM_NS"
