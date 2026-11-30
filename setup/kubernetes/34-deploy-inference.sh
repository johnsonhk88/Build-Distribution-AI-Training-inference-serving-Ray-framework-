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
    printf 'Deploy the GPU inference overlay with a model profile (nvidia.com/gpu=1).\n'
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

# A single --model-id is an ad-hoc generic profile unless a profile was named.
if [ -n "$model_id" ] && [ -z "$profile" ]; then
    profile=generic
fi

repo_root=$(cd -- "$script_directory/../.." && pwd)
modelctl="$repo_root/scripts/modelctl.sh"
overlay="$repo_root/deploy/k8s/inference/overlays/$engine"
launch_script="$repo_root/deploy/inference/launch.py"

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
    printf 'DRY RUN: + %s env --format k8s-env' "$modelctl"
    printf ' %q' "${model_args[@]}"
    printf '\n'
    printf 'DRY RUN: profile=%s model=%s engine=%s k8s_path=%s\n' \
        "$MODEL_PROFILE" "$MODEL_ID" "$engine" "/models/$MODEL_SUBPATH"
    printf 'DRY RUN: + kubectl create configmap inference-model --from-env-file=...\n'
    printf 'DRY RUN: + kubectl create configmap inference-launch --from-file=launch.py=%s\n' "$launch_script"
    printf 'DRY RUN: + kubectl apply -k %s\n' "$overlay"
    exit 0
fi

if [ ! -f "${MODEL_HOST_PATH:-}/config.json" ]; then
    installer_error "model path missing or incomplete: ${MODEL_HOST_PATH:-unset}"
    printf 'Download it first: sudo %s download --profile %s\n' "$modelctl" "$MODEL_PROFILE" >&2
    exit 1
fi

model_env_file=$(mktemp /tmp/ai-platform-model-env.XXXXXX)
trap 'rm -f "$model_env_file"' EXIT
"$modelctl" env --format k8s-env "${model_args[@]}" >"$model_env_file"

k -n "$AI_PLATFORM_NS" create configmap inference-model \
    --from-env-file="$model_env_file" \
    --dry-run=client -o yaml | k apply -f -
k -n "$AI_PLATFORM_NS" create configmap inference-launch \
    --from-file=launch.py="$launch_script" \
    --dry-run=client -o yaml | k apply -f -

k apply -k "$overlay"
k -n "$AI_PLATFORM_NS" rollout restart deployment/inference >/dev/null 2>&1 || true
k -n "$AI_PLATFORM_NS" rollout status deployment/inference --timeout=900s
printf 'Inference (%s) rolled out: profile=%s model=%s path=%s\n' \
    "$engine" "$MODEL_PROFILE" "$MODEL_ID" "/models/$MODEL_SUBPATH"
