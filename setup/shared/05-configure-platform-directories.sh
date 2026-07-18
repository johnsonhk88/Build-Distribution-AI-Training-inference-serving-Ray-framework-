#!/usr/bin/env bash

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$script_directory/lib/common.sh"
source "$script_directory/lib/platform-paths.sh"

usage() {
    printf 'Usage: %s [--dry-run]\n' "${0##*/}"
    printf 'Platform paths are fixed; AI_PLATFORM_* path overrides are ignored.\n'
}

case "${1:-}" in
    --dry-run)
        DRY_RUN=1
        shift
        ;;
    -h|--help)
        usage
        exit 0
        ;;
esac

if [ "$#" -ne 0 ]; then
    usage >&2
    exit 2
fi

validate_platform_paths

if [ "${DRY_RUN:-0}" != "1" ]; then
    require_root
fi

if ! getent group "$AI_PLATFORM_GROUP" >/dev/null 2>&1; then
    run groupadd --system "$AI_PLATFORM_GROUP"
fi

for directory in \
    "$AI_PLATFORM_ROOT" \
    "$AI_PLATFORM_ETC_DIR" \
    "$AI_PLATFORM_DATA_DIR" \
    "$AI_PLATFORM_MODELS_DIR" \
    "$AI_PLATFORM_ARTIFACTS_DIR" \
    "$AI_PLATFORM_CACHE_DIR" \
    "$AI_PLATFORM_LOG_DIR"; do
    ensure_directory "$directory" 0750
    run chown "root:$AI_PLATFORM_GROUP" -- "$directory"
done
