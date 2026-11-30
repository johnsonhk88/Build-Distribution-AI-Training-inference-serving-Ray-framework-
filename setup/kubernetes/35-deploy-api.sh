#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"
source "$script_directory/lib.sh"

engine=""
profile=""
model_id=""
model_path=""
revision=""

usage() {
    printf 'Usage: %s [--dry-run] [--profile P] [--model-id ORG/NAME]\n' "${0##*/}"
    printf '       %s [--model-path PATH] [--revision REV] [--engine vllm|sglang]\n' "${0##*/}"
    printf 'Deploy the FastAPI control plane with the selected model profile (ClusterIP :8088).\n'
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --engine)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            engine=$2
            shift 2
            ;;
        --engine=*) engine=${1#*=}; shift ;;
        --profile)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            profile=$2
            shift 2
            ;;
        --profile=*) profile=${1#*=}; shift ;;
        --model-id)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            model_id=$2
            shift 2
            ;;
        --model-id=*) model_id=${1#*=}; shift ;;
        --model-path)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            model_path=$2
            shift 2
            ;;
        --model-path=*) model_path=${1#*=}; shift ;;
        --revision)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            revision=$2
            shift 2
            ;;
        --revision=*) revision=${1#*=}; shift ;;
        -h|--help) usage; exit 0 ;;
        *)
            usage >&2
            exit 2
            ;;
    esac
done

# Load host configuration when present, then let CLI flags win.
if [ "${EUID}" -eq 0 ] && [ -f "$AI_PLATFORM_ETC_DIR/main-server.env" ]; then
    load_env_file "$AI_PLATFORM_ETC_DIR/main-server.env" || true
fi
engine=${engine:-${INFERENCE_ENGINE:-vllm}}

engine=$(printf '%s' "$engine" | tr '[:upper:]' '[:lower:]')
case "$engine" in
    vllm|sglang) ;;
    *)
        installer_error "engine must be vllm or sglang"
        exit 2
        ;;
esac

if [ -n "$model_id" ] && [ -z "$profile" ]; then
    profile=generic
fi

repo_root=$(cd -- "$script_directory/../.." && pwd)
modelctl="$repo_root/scripts/modelctl.sh"
api_kustomization="$repo_root/deploy/k8s/api"
mlflow_tracking_uri=${MLFLOW_TRACKING_URI_K8S:-${MLFLOW_TRACKING_URI:-http://mlflow:5000}}
case "$mlflow_tracking_uri" in
    *127.0.0.1*|*localhost*) mlflow_tracking_uri=http://mlflow:5000 ;;
esac

model_args=(--engine "$engine")
if [ -n "$profile" ]; then model_args+=(--profile "$profile"); fi
if [ -n "$model_id" ]; then model_args+=(--model-id "$model_id"); fi
if [ -n "$model_path" ]; then model_args+=(--model-path "$model_path"); fi
if [ -n "$revision" ]; then model_args+=(--revision "$revision"); fi

if ! model_environment=$("$modelctl" env --format env "${model_args[@]}"); then
    exit 1
fi
# shellcheck disable=SC2046
eval "$model_environment"

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + modelctl env --format env'
    printf ' %q' "${model_args[@]}"
    printf '\n'
    printf 'DRY RUN: profile=%s model=%s engine=%s mlflow=%s\n' \
        "$MODEL_PROFILE" "$MODEL_ID" "$engine" "$mlflow_tracking_uri"
    printf 'DRY RUN: + kubectl apply -k %s\n' "$api_kustomization"
    exit 0
fi

k -n "$AI_PLATFORM_NS" create configmap api-model \
    --from-literal=MODEL_ID="$MODEL_ID" \
    --from-literal=MODEL_PROFILE="$MODEL_PROFILE" \
    --from-literal=SERVED_MODEL_NAME="$SERVED_MODEL_NAME" \
    --from-literal=INFERENCE_ENGINE="$engine" \
    --from-literal=MLFLOW_TRACKING_URI="$mlflow_tracking_uri" \
    --dry-run=client -o yaml | k apply -f -

k apply -k "$api_kustomization"
k -n "$AI_PLATFORM_NS" rollout restart deployment/api >/dev/null 2>&1 || true
k -n "$AI_PLATFORM_NS" rollout status deployment/api --timeout=180s
k apply -f "$repo_root/deploy/k8s/ray/raycluster.yaml" || true
printf 'API deployed for profile %s. Port-forward: kubectl -n %s port-forward svc/api 8088:8088\n' \
    "$MODEL_PROFILE" "$AI_PLATFORM_NS"
