#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../setup/kubernetes/lib.sh
source "$script_directory/../setup/kubernetes/lib.sh"

repo_root=$(cd -- "$script_directory/.." && pwd)

usage() {
    printf 'Usage: %s [--dry-run] <command> [args]\n' "${0##*/}"
    printf '  status\n'
    printf '  logs <api|inference|rustfs|ray|mlflow>\n'
    printf '  restart <api|inference|rustfs|mlflow>\n'
    printf '  engine vllm|sglang\n'
    printf '  model <profile|--model-id ORG/NAME> [--engine vllm|sglang]\n'
    printf '  port-forward [api|inference|rustfs|mlflow|ray-dashboard]\n'
}

DRY_RUN=${DRY_RUN:-0}
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) break ;;
    esac
done

if [ "$#" -eq 0 ]; then
    usage >&2
    exit 2
fi

cmd=$1
shift

if [ "$DRY_RUN" = "1" ]; then
    printf 'DRY RUN: k8s-control %s %s\n' "$cmd" "$*"
    exit 0
fi

case "$cmd" in
    status)
        k -n "$AI_PLATFORM_NS" get pods,svc,deploy,sts 2>/dev/null || true
        k -n "$RAY_SYSTEM_NS" get pods 2>/dev/null || true
        ;;
    logs)
        target=${1:-api}
        case "$target" in
            api) k -n "$AI_PLATFORM_NS" logs deploy/api --tail=50 ;;
            inference) k -n "$AI_PLATFORM_NS" logs deploy/inference --tail=50 ;;
            rustfs) k -n "$AI_PLATFORM_NS" logs sts/rustfs --tail=50 ;;
            mlflow) k -n "$AI_PLATFORM_NS" logs deploy/mlflow --tail=50 ;;
            ray) k -n "$AI_PLATFORM_NS" logs -l ray.io/node-type=head --tail=50 ;;
            *) printf 'unknown logs target\n' >&2; exit 2 ;;
        esac
        ;;
    restart)
        target=${1:-api}
        case "$target" in
            api) k -n "$AI_PLATFORM_NS" rollout restart deploy/api ;;
            inference) k -n "$AI_PLATFORM_NS" rollout restart deploy/inference ;;
            rustfs) k -n "$AI_PLATFORM_NS" rollout restart sts/rustfs ;;
            mlflow) k -n "$AI_PLATFORM_NS" rollout restart deploy/mlflow ;;
            *) printf 'unknown restart target\n' >&2; exit 2 ;;
        esac
        ;;
    engine)
        engine=${1:-}
        engine=$(printf '%s' "$engine" | tr '[:upper:]' '[:lower:]')
        case "$engine" in
            vllm|sglang)
                k apply -k "$repo_root/deploy/k8s/inference/overlays/$engine"
                k -n "$AI_PLATFORM_NS" rollout status deploy/inference --timeout=900s
                k -n "$AI_PLATFORM_NS" patch configmap api-model --type merge \
                    -p "{\"data\":{\"INFERENCE_ENGINE\":\"$engine\"}}" >/dev/null 2>&1 || true
                k -n "$AI_PLATFORM_NS" rollout restart deploy/api >/dev/null 2>&1 || true
                ;;
            *)
                printf 'engine must be vllm or sglang\n' >&2
                exit 2
                ;;
        esac
        ;;
    model)
        if [ "$#" -eq 0 ]; then
            printf 'model requires a profile or --model-id\n' >&2
            exit 2
        fi
        case "$1" in
            -*) ;;
            *) set -- --profile "$@" ;;
        esac
        "$repo_root/setup/kubernetes/34-deploy-inference.sh" "$@"
        "$repo_root/setup/kubernetes/35-deploy-api.sh" "$@"
        ;;
    port-forward)
        target=${1:-api}
        case "$target" in
            api) k -n "$AI_PLATFORM_NS" port-forward svc/api 8088:8088 ;;
            inference) k -n "$AI_PLATFORM_NS" port-forward svc/inference 8000:8000 ;;
            rustfs) k -n "$AI_PLATFORM_NS" port-forward svc/rustfs 9001:9001 ;;
            mlflow) k -n "$AI_PLATFORM_NS" port-forward svc/mlflow 5000:5000 ;;
            ray-dashboard) k -n "$AI_PLATFORM_NS" port-forward svc/ai-platform-ray-head-svc 8265:8265 ;;
            *) printf 'unknown port-forward target\n' >&2; exit 2 ;;
        esac
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac
