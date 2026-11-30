#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Build and start private MLflow tracking on 127.0.0.1:5000 (SQLite + RustFS artifacts).\n'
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
compose_source="$repo_root/deploy/mlflow"
install_dir="$AI_PLATFORM_ROOT/mlflow"
env_file="$AI_PLATFORM_ETC_DIR/mlflow.env"
main_env="$AI_PLATFORM_ETC_DIR/main-server.env"
rustfs_env="$AI_PLATFORM_ETC_DIR/rustfs.env"
data_dir="$AI_PLATFORM_DATA_DIR/mlflow"
venv_dir="$AI_PLATFORM_ROOT/venv"
bucket_script="$repo_root/scripts/ensure_s3_buckets.py"
host_stack="$repo_root/scripts/host-stack.sh"
mlflow_version=${MLFLOW_VERSION:-3.17.2}
mlflow_image=${MLFLOW_IMAGE:-ai-platform-mlflow:local}

ensure_directory "$AI_PLATFORM_ETC_DIR" 0750
ensure_directory "$AI_PLATFORM_DATA_DIR" 0750
ensure_directory "$data_dir" 0750
run install -d -m 0755 "$install_dir"
run rsync -a --delete "$compose_source/" "$install_dir/"

if [ "${DRY_RUN:-0}" != "1" ]; then
    chown -R 1000:1000 "$data_dir"
fi

if [ ! -f "$env_file" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: would create %s\n' "$env_file"
    else
        umask 027
        cat >"$env_file" <<EOF
MLFLOW_IMAGE=$mlflow_image
MLFLOW_VERSION=$mlflow_version
MLFLOW_PORT=5000
MLFLOW_BACKEND_STORE_URI=sqlite:////mlflow/mlflow.db
MLFLOW_ARTIFACT_BUCKET=mlflow
RUSTFS_ENDPOINT=http://rustfs:9000
MLFLOW_TRACKING_URI=http://127.0.0.1:5000
EOF
        chown "root:$AI_PLATFORM_GROUP" "$env_file"
        chmod 0640 "$env_file"
    fi
else
    configured_version=$(grep -E '^MLFLOW_VERSION=' "$env_file" | tail -n 1 | cut -d= -f2- || true)
    configured_image=$(grep -E '^MLFLOW_IMAGE=' "$env_file" | tail -n 1 | cut -d= -f2- || true)
    mlflow_version=${configured_version:-$mlflow_version}
    mlflow_image=${configured_image:-$mlflow_image}
fi

run docker build \
    --build-arg "MLFLOW_VERSION=$mlflow_version" \
    -t "$mlflow_image" \
    "$install_dir"

if [ ! -f "$rustfs_env" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: would require %s (phase 13)\n' "$rustfs_env"
    else
        installer_error "RustFS env missing: $rustfs_env (run setup/main-server/13-install-rustfs.sh first)"
        exit 1
    fi
fi

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + %s up rustfs\n' "$host_stack"
    printf 'DRY RUN: + %s %s --endpoint http://127.0.0.1:9000 --bucket mlflow\n' \
        "$venv_dir/bin/python" "$bucket_script"
else
    "$host_stack" up rustfs
    load_env_file "$rustfs_env"
    if [ -x "$venv_dir/bin/python" ]; then
        "$venv_dir/bin/python" -m pip install --upgrade boto3 >/dev/null
        "$venv_dir/bin/python" "$bucket_script" \
            --endpoint http://127.0.0.1:9000 \
            --bucket mlflow \
            --access-key "$RUSTFS_ACCESS_KEY" \
            --secret-key "$RUSTFS_SECRET_KEY"
    else
        installer_error "platform venv missing; create it with phase 12/15 before MLflow"
        exit 1
    fi
fi

run "$host_stack" up mlflow

wait_for_health() {
    local i
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: + curl -fsS http://127.0.0.1:5000/health\n'
        return 0
    fi
    for i in $(seq 1 60); do
        if curl -fsS http://127.0.0.1:5000/health >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    installer_error "MLflow did not become healthy on http://127.0.0.1:5000/health"
    return 1
}

wait_for_health

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + %s/bin/pip install mlflow==%s\n' "$venv_dir" "$mlflow_version"
else
    "$venv_dir/bin/pip" install "mlflow==$mlflow_version"
    if [ -f "$main_env" ] && ! grep -q '^MLFLOW_TRACKING_URI=' "$main_env"; then
        printf 'MLFLOW_TRACKING_URI=http://127.0.0.1:5000\n' >>"$main_env"
        printf 'Added MLFLOW_TRACKING_URI to %s\n' "$main_env"
    fi
    if curl -fsS http://127.0.0.1:8088/health >/dev/null 2>&1; then
        "$host_stack" restart api >/dev/null
    fi
fi

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would start MLflow at http://127.0.0.1:5000 and install the client\n'
else
    printf 'MLflow started (loopback only):\n'
    printf '  UI/API   http://127.0.0.1:5000\n'
    printf '  Health   curl -fsS http://127.0.0.1:5000/health\n'
    printf '  Data     %s\n' "$data_dir"
    printf '  Artifacts s3://mlflow (RustFS)\n'
    printf '  Client   %s/bin/pip install mlflow==%s\n' "$venv_dir" "$mlflow_version"
fi
