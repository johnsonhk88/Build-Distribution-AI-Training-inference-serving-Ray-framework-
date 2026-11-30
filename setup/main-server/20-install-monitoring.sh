#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Install private Prometheus/Grafana/DCGM/node-exporter with 30-day retention.\n'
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
compose_source="$repo_root/deploy/monitoring"
monitoring_dir="$AI_PLATFORM_ROOT/monitoring"
env_file="$AI_PLATFORM_ETC_DIR/monitoring.env"
prom_data="$AI_PLATFORM_DATA_DIR/monitoring/prometheus"
grafana_data="$AI_PLATFORM_DATA_DIR/monitoring/grafana"

ensure_directory "$AI_PLATFORM_ETC_DIR" 0750
ensure_directory "$AI_PLATFORM_DATA_DIR/monitoring" 0750
ensure_directory "$prom_data" 0750
ensure_directory "$grafana_data" 0750
run install -d -m 0755 "$monitoring_dir"
run rsync -a --delete "$compose_source/" "$monitoring_dir/"

if [ "${DRY_RUN:-0}" != "1" ]; then
    # Prometheus nobody (65534) and Grafana (472) must own their data dirs.
    chown -R 65534:65534 "$prom_data"
    chown -R 472:472 "$grafana_data"
fi

if [ ! -f "$env_file" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: would create %s with generated Grafana password\n' "$env_file"
    else
        umask 027
        cat >"$env_file" <<EOF
GRAFANA_ADMIN_USER=admin
GRAFANA_ADMIN_PASSWORD=$(openssl rand -hex 24)
PROMETHEUS_RETENTION=30d
PROMETHEUS_RETENTION_SIZE=20GB
EOF
        chown "root:$AI_PLATFORM_GROUP" "$env_file"
        chmod 0640 "$env_file"
        printf 'Created %s — Grafana password is stored there (localhost only).\n' "$env_file"
    fi
elif [ "${DRY_RUN:-0}" != "1" ] && grep -q '^GRAFANA_ADMIN_PASSWORD=$' "$env_file"; then
    password=$(openssl rand -hex 24)
    sed -i "s/^GRAFANA_ADMIN_PASSWORD=$/GRAFANA_ADMIN_PASSWORD=${password}/" "$env_file"
    printf 'Generated Grafana password in %s\n' "$env_file"
fi

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + docker network inspect ai-platform || docker network create ai-platform\n'
else
    docker network inspect ai-platform >/dev/null 2>&1 || \
        docker network create --label ai-platform.network=1 ai-platform
fi

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: + docker compose -f %q --env-file %q up -d\n' \
        "$monitoring_dir/docker-compose.yml" "$env_file"
    printf 'DRY RUN: would start Prometheus/Grafana/DCGM/node-exporter on loopback\n'
else
    docker compose -f "$monitoring_dir/docker-compose.yml" --env-file "$env_file" up -d
    printf 'Monitoring started (private):\n'
    printf '  Prometheus  http://127.0.0.1:9090\n'
    printf '  Grafana     http://127.0.0.1:3000  (admin / password in %s)\n' "$env_file"
    printf '  vLLM dash   http://127.0.0.1:3000/d/vllm-capacity\n'
    printf '  SGLang dash http://127.0.0.1:3000/d/sglang-capacity\n'
fi
