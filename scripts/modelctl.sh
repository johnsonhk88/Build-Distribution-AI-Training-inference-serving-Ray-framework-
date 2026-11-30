#!/usr/bin/env bash
# Resolve model profiles and delegate downloads. Used by installers and host/K8s controls.

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd -- "$script_directory/.." && pwd)

python_bin=${MODELCTL_PYTHON:-}
if [ -z "$python_bin" ]; then
    if [ -x /opt/ai-platform/venv/bin/python ]; then
        python_bin=/opt/ai-platform/venv/bin/python
    elif command -v python3 >/dev/null 2>&1; then
        python_bin=$(command -v python3)
    else
        printf 'ERROR: python3 is required for modelctl\n' >&2
        exit 2
    fi
fi

if [ -f "$repo_root/src/ray_ai_platform/model_config.py" ]; then
    src_dir="$repo_root/src"
elif [ -d /opt/ai-platform/app/src ]; then
    src_dir=/opt/ai-platform/app/src
else
    src_dir="$repo_root/src"
fi
export PYTHONPATH="$src_dir${PYTHONPATH:+:$PYTHONPATH}"

if ! "$python_bin" -c 'import yaml' >/dev/null 2>&1; then
    fallback_python=$(command -v python3 || true)
    if [ -n "$fallback_python" ] && "$fallback_python" -c 'import yaml' >/dev/null 2>&1; then
        python_bin=$fallback_python
    else
        printf 'ERROR: PyYAML is missing for %s\n' "$python_bin" >&2
        printf 'Install it with: %s -m pip install "PyYAML>=6.0"\n' "$python_bin" >&2
        exit 2
    fi
fi

if [ "${1:-}" = "download" ]; then
    shift
    download_script="$repo_root/scripts/download_model.py"
    if [ ! -f "$download_script" ]; then
        download_script="$repo_root/app/scripts/download_model.py"
    fi
    if [ ! -f "$download_script" ]; then
        printf 'ERROR: download_model.py not found under %s\n' "$repo_root" >&2
        exit 2
    fi
    exec "$python_bin" "$download_script" "$@"
fi

exec "$python_bin" -m ray_ai_platform.model_config "$@"
