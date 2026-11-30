#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Verify main-server GPU, paths, host-stack, API health, and private bindings.\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would verify nvidia-smi, platform paths, host-stack, and http://127.0.0.1:8088/health\n'
    exit 0
fi

command -v nvidia-smi >/dev/null 2>&1 || { installer_error "nvidia-smi missing"; exit 1; }
nvidia-smi >/dev/null
validate_platform_paths
[ -d "$AI_PLATFORM_MODELS_DIR" ] || { installer_error "models directory missing"; exit 1; }

if [ -x /opt/ai-platform/bin/host-stack.sh ]; then
    /opt/ai-platform/bin/host-stack.sh status ray api rustfs mlflow || true
elif [ -x "$script_directory/../../scripts/host-stack.sh" ]; then
    "$script_directory/../../scripts/host-stack.sh" status ray api rustfs mlflow || true
fi

if [ -x /opt/ai-platform/bin/modelctl.sh ]; then
    printf 'Model profile: '
    /opt/ai-platform/bin/modelctl.sh show --profile "${MODEL_PROFILE:-main}" 2>/dev/null \
        | grep -E '"model_id"|"host_path"' | head -2 || true
fi

if curl -fsS http://127.0.0.1:8088/health >/dev/null 2>&1; then
    printf 'API health: ok\n'
else
    printf 'API health: not running yet (install phase 15 first)\n'
fi

if curl -fsS http://127.0.0.1:8000/v1/models >/dev/null 2>&1; then
    printf 'Inference /v1/models: ok\n'
else
    printf 'Inference: not running yet (install phase 19; INFERENCE_ENGINE=vllm|sglang)\n'
fi

if curl -fsS http://127.0.0.1:9000/health >/dev/null 2>&1; then
    printf 'RustFS health: ok\n'
else
    printf 'RustFS: not running yet (install phase 13)\n'
fi

if curl -fsS http://127.0.0.1:9090/-/ready >/dev/null 2>&1; then
    printf 'Prometheus ready: ok\n'
else
    printf 'Prometheus: not running (optional phase 20)\n'
fi

if curl -fsS http://127.0.0.1:5000/health >/dev/null 2>&1; then
    printf 'MLflow health: ok\n'
else
    printf 'MLflow: not running (optional phase 21)\n'
fi

printf 'Main-server verification completed.\n'
