#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"
source "$script_directory/lib.sh"

mlflow_version=${MLFLOW_VERSION:-3.17.2}
mlflow_image=${MLFLOW_IMAGE:-ai-platform-mlflow:local}

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Build/import the MLflow image, ensure s3://mlflow, and deploy MLflow (ClusterIP :5000).\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

repo_root=$(cd -- "$script_directory/../.." && pwd)
mlflow_env="$AI_PLATFORM_ETC_DIR/mlflow.env"
if [ "${EUID}" -eq 0 ] && [ -f "$mlflow_env" ] && [ "${DRY_RUN:-0}" != "1" ]; then
    load_env_file "$mlflow_env" || true
fi
mlflow_version=${MLFLOW_VERSION:-$mlflow_version}
mlflow_image=${MLFLOW_IMAGE:-$mlflow_image}

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + docker build --build-arg MLFLOW_VERSION=%s -t %s -f deploy/mlflow/Dockerfile deploy/mlflow\n' \
        "$mlflow_version" "$mlflow_image"
    printf 'DRY RUN: + docker save | microk8s ctr image import\n'
    printf 'DRY RUN: + kubectl apply -f deploy/k8s/rustfs/bucket-job.yaml (includes s3://mlflow)\n'
    printf 'DRY RUN: + kubectl apply -k deploy/k8s/mlflow && wait for mlflow rollout\n'
    exit 0
fi

docker build \
    --build-arg "MLFLOW_VERSION=$mlflow_version" \
    -t "$mlflow_image" \
    -f "$repo_root/deploy/mlflow/Dockerfile" \
    "$repo_root/deploy/mlflow"
tmp=$(mktemp /tmp/ai-platform-mlflow.XXXXXX.tar)
trap 'rm -f "$tmp"' EXIT
docker save "$mlflow_image" -o "$tmp"
microk8s ctr image import "$tmp"

k -n "$AI_PLATFORM_NS" delete job rustfs-bucket-init --ignore-not-found
k apply -f "$repo_root/deploy/k8s/rustfs/bucket-job.yaml"
k -n "$AI_PLATFORM_NS" wait --for=condition=complete job/rustfs-bucket-init --timeout=180s || true

k apply -k "$repo_root/deploy/k8s/mlflow"
k -n "$AI_PLATFORM_NS" rollout status deployment/mlflow --timeout=300s
printf 'MLflow deployed (private ClusterIP). Port-forward:\n'
printf '  kubectl -n %s port-forward svc/mlflow 5000:5000\n' "$AI_PLATFORM_NS"
