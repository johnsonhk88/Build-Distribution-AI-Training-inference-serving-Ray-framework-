#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Install LAN-only RustFS (S3) for datasets/runs/checkpoints/releases/benchmarks.\n'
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
compose_source="$repo_root/deploy/rustfs"
env_file="$AI_PLATFORM_ETC_DIR/rustfs.env"
data_dir="$AI_PLATFORM_DATA_DIR/rustfs"
log_dir="$AI_PLATFORM_LOG_DIR/rustfs"
install_dir="$AI_PLATFORM_ROOT/rustfs"
venv_dir="$AI_PLATFORM_ROOT/venv"
bucket_script="$repo_root/scripts/ensure_s3_buckets.py"
rustfs_uid=10001
rustfs_gid=10001

ensure_directory "$AI_PLATFORM_ETC_DIR" 0750
ensure_directory "$data_dir" 0750
ensure_directory "$log_dir" 0750
run install -d -m 0755 "$install_dir"
run rsync -a --delete "$compose_source/" "$install_dir/"

if [ "${DRY_RUN:-0}" != "1" ]; then
    chown -R "$rustfs_uid:$rustfs_gid" "$data_dir" "$log_dir"
fi

if [ ! -f "$env_file" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: would create %s with generated credentials\n' "$env_file"
    else
        umask 027
        cat >"$env_file" <<EOF
RUSTFS_ACCESS_KEY=aiplatform
RUSTFS_SECRET_KEY=$(openssl rand -hex 24)
RUSTFS_IMAGE=rustfs/rustfs:1.0.1
RUSTFS_DATA_DIR=$data_dir
RUSTFS_LOG_DIR=$log_dir
EOF
        chown "root:$AI_PLATFORM_GROUP" "$env_file"
        chmod 0640 "$env_file"
    fi
fi

run install -d -m 0755 "$AI_PLATFORM_ROOT/bin"
run install -m 0755 "$repo_root/scripts/host-stack.sh" "$AI_PLATFORM_ROOT/bin/host-stack.sh"
run "$repo_root/scripts/host-stack.sh" up rustfs

wait_for_health() {
    local i
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: + curl -fsS http://127.0.0.1:9000/health\n'
        return 0
    fi
    for i in $(seq 1 30); do
        if curl -fsS http://127.0.0.1:9000/health >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    installer_error "RustFS did not become healthy on http://127.0.0.1:9000/health"
    return 1
}

create_buckets() {
    local python_bin=$venv_dir/bin/python
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: + %s -m pip install boto3\n' "$python_bin"
        printf 'DRY RUN: + %s %s --endpoint http://127.0.0.1:9000\n' "$python_bin" "$bucket_script"
        return 0
    fi
    if [ ! -x "$python_bin" ]; then
        printf 'WARNING: %s missing; start RustFS without buckets. Re-run after phase 12.\n' "$python_bin"
        return 0
    fi
    "$python_bin" -m pip install --upgrade boto3 >/dev/null
    load_env_file "$env_file"
    "$python_bin" "$bucket_script" \
        --endpoint http://127.0.0.1:9000 \
        --access-key "$RUSTFS_ACCESS_KEY" \
        --secret-key "$RUSTFS_SECRET_KEY"
}

wait_for_health
create_buckets

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would start RustFS and create private buckets\n'
else
    printf 'RustFS installed. Credentials: %s\n' "$env_file"
    printf '  S3 API   http://127.0.0.1:9000  (LAN :9000)\n'
    printf '  Console  http://127.0.0.1:9001  (loopback only)\n'
    printf '  Health   curl -fsS http://127.0.0.1:9000/health\n'
fi
