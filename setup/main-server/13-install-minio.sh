#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Install LAN-only MinIO for datasets/runs/checkpoints/releases/benchmarks.\n'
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
compose_source="$repo_root/deploy/minio/docker-compose.yml"
env_file="$AI_PLATFORM_ETC_DIR/minio.env"

ensure_directory "$AI_PLATFORM_ETC_DIR" 0750
ensure_directory "$AI_PLATFORM_DATA_DIR/minio" 0750
run install -d -m 0755 /opt/ai-platform/minio
run install -m 0644 "$compose_source" /opt/ai-platform/minio/docker-compose.yml

if [ ! -f "$env_file" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: would create %s with generated credentials\n' "$env_file"
    else
        umask 027
        cat >"$env_file" <<EOF
MINIO_ROOT_USER=aiplatform
MINIO_ROOT_PASSWORD=$(openssl rand -hex 24)
MINIO_ADDRESS=0.0.0.0:9000
MINIO_CONSOLE_ADDRESS=127.0.0.1:9001
EOF
        chown "root:$AI_PLATFORM_GROUP" "$env_file"
        chmod 0640 "$env_file"
    fi
fi

run bash -c "cd /opt/ai-platform/minio && docker compose --env-file '$env_file' up -d"
run bash -c "source '$env_file'; docker run --rm --network host -e MC_HOST_local=http://\${MINIO_ROOT_USER}:\${MINIO_ROOT_PASSWORD}@127.0.0.1:9000 minio/mc mb -p local/datasets local/runs local/checkpoints local/releases local/benchmarks || true"

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would start MinIO and create private buckets\n'
else
    printf 'MinIO installed. Credentials: %s\n' "$env_file"
fi
