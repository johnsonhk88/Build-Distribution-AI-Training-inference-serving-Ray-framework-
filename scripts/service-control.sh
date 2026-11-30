#!/usr/bin/env bash
# Compatibility wrapper. Direct-install control is scripts/host-stack.sh
# (no systemd). Prefer host-stack.sh for new scripts.

set -euo pipefail

script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
printf 'NOTICE: service-control.sh is replaced by host-stack.sh (no systemd).\n' >&2
exec "$script_directory/host-stack.sh" "$@"
