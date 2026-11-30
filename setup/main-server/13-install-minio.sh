#!/usr/bin/env bash

# MinIO Docker images are no longer used. RustFS is the S3 artifact store.
printf 'NOTICE: MinIO was replaced by RustFS. Delegating to 13-install-rustfs.sh\n' >&2
exec "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/13-install-rustfs.sh" "$@"
