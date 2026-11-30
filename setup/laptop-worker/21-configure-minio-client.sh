#!/usr/bin/env bash

# MinIO client (mc) is no longer used. RustFS rc is the S3 client.
printf 'NOTICE: MinIO client was replaced by RustFS. Delegating to 21-configure-rustfs-client.sh\n' >&2
exec "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/21-configure-rustfs-client.sh" "$@"
