#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/../shared/lib/common.sh"
source "$script_directory/../shared/lib/platform-paths.sh"

RC_VERSION=${RC_VERSION:-0.1.30}

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Install RustFS client config for the laptop worker (LAN-only).\n'
}

case "${1:-}" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac
[ "$#" -eq 0 ] || { usage >&2; exit 2; }

if [ "${DRY_RUN:-0}" != "1" ]; then
    require_root
fi

ensure_directory "$AI_PLATFORM_ETC_DIR" 0750
env_file="$AI_PLATFORM_ETC_DIR/rustfs-client.env"
example_repo=$(cd -- "$script_directory/../.." && pwd)/examples/laptop-worker/rustfs-client.env.example

if [ ! -f "$env_file" ]; then
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: would copy %s to %s\n' "$example_repo" "$env_file"
    else
        install -m 0640 "$example_repo" "$env_file"
        chown "root:$AI_PLATFORM_GROUP" "$env_file"
    fi
fi

run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends curl ca-certificates tar

install_rc() {
    local arch asset url tmp
    arch=$(uname -m)
    case "$arch" in
        x86_64) asset="rustfs-cli-linux-amd64-v${RC_VERSION}.tar.gz" ;;
        aarch64) asset="rustfs-cli-linux-arm64-v${RC_VERSION}.tar.gz" ;;
        *)
            installer_error "unsupported architecture for rustfs rc: $arch"
            return 1
            ;;
    esac
    url="https://github.com/rustfs/cli/releases/download/v${RC_VERSION}/${asset}"
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: + curl -fsSL %s\n' "$url"
        printf 'DRY RUN: + install -m 0755 rc /usr/local/bin/rc\n'
        return 0
    fi
    if command -v rc >/dev/null 2>&1; then
        return 0
    fi
    tmp=$(mktemp -d)
    curl -fsSL "$url" -o "$tmp/$asset"
    tar -xzf "$tmp/$asset" -C "$tmp"
    install -m 0755 "$tmp/rc" /usr/local/bin/rc
    rm -rf "$tmp"
}

install_rc

if [ "${DRY_RUN:-0}" = "1" ]; then
    printf 'DRY RUN: would configure RustFS client from %s\n' "$env_file"
else
    printf 'Edit %s with shared lab RustFS credentials, then test with:\n' "$env_file"
    printf '  set -a; source %s; set +a\n' "$env_file"
    printf '  rc alias set platform "$RUSTFS_ENDPOINT" "$RUSTFS_ACCESS_KEY" "$RUSTFS_SECRET_KEY"\n'
    printf '  rc bucket list platform/\n'
fi
