#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/lib.sh"

engine=${INFERENCE_ENGINE:-vllm}

usage() {
    printf 'Usage: %s [--dry-run] [--engine vllm|sglang]\n' "${0##*/}"
    printf 'Deploy the GPU inference overlay (one engine, nvidia.com/gpu=1).\n'
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --engine)
            engine=$2
            shift 2
            ;;
        --engine=*)
            engine=${1#*=}
            shift
            ;;
        -h|--help) usage; exit 0 ;;
        *)
            usage >&2
            exit 2
            ;;
    esac
done

engine=$(printf '%s' "$engine" | tr '[:upper:]' '[:lower:]')
case "$engine" in
    vllm|sglang) ;;
    *)
        installer_error "engine must be vllm or sglang"
        exit 2
        ;;
esac

repo_root=$(cd -- "$script_directory/../.." && pwd)
overlay="$repo_root/deploy/k8s/inference/overlays/$engine"

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + kubectl apply -k %s\n' "$overlay"
    exit 0
fi

if [ ! -d /var/lib/ai-platform/models/unsloth/Qwen3.5-9B ]; then
    installer_error "model path missing; run host phase 19 or download the weights first"
    exit 1
fi

k apply -k "$overlay"
k -n "$AI_PLATFORM_NS" rollout status deployment/inference --timeout=900s
printf 'Inference (%s) rolled out.\n' "$engine"
