#!/usr/bin/env bash

# Shared, side-effect-aware helpers for installer phases.

installer_error() {
    printf 'ERROR: %s\n' "$*" >&2
}

run() {
    if [ "$#" -eq 0 ]; then
        installer_error "run requires a command"
        return 2
    fi

    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf 'DRY RUN: +'
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi

    "$@"
}

require_root() {
    if [ "${EUID}" -ne 0 ]; then
        installer_error "this installer must run as root"
        return 1
    fi
}

load_env_file() {
    local environment_file
    local line
    local line_number=0
    local name
    local owner
    local permissions
    local value

    if [ "$#" -lt 1 ]; then
        installer_error "load_env_file requires an environment file"
        return 2
    fi
    environment_file=$1

    if [ ! -f "$environment_file" ]; then
        installer_error "environment file does not exist: $environment_file"
        return 1
    fi

    permissions=$(stat -c '%a' -- "$environment_file") || return 1
    if (( (8#$permissions & 8#022) != 0 )); then
        installer_error "refusing unsafe environment file: $environment_file"
        return 1
    fi

    owner=$(stat -c '%u' -- "$environment_file") || return 1
    if [ "$owner" -ne "${EUID}" ]; then
        installer_error "environment file owner must match the effective user: $environment_file"
        return 1
    fi

    while IFS= read -r line || [ -n "$line" ]; do
        line_number=$((line_number + 1))
        if [[ "$line" =~ ^[[:space:]]*($|#) ]]; then
            continue
        fi

        name=${line%%=*}
        value=${line#*=}
        if [ "$name" = "$line" ] || [[ ! "$name" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] \
            || [[ "$value" == *'$('* || "$value" == *'`'* ]]; then
            installer_error "invalid environment assignment at $environment_file:$line_number"
            return 1
        fi

        # Environment files are configuration, not arbitrary process environments.
        case "$name" in
            AI_PLATFORM_*|HF_*|MINIO_*|RUSTFS_*|REMOTE_*|NGROK_*|CLOUDFLARE_*|RAY_*|MODEL_*|MLFLOW_*|LAPTOP_*|TRUSTED_*|SSH_*|VLLM_*|SGLANG_*|INFERENCE_*|GRAFANA_*|PROMETHEUS_*|GPU_*|S3_*)
                ;;
            *)
                installer_error "environment variable is not allowed at $environment_file:$line_number"
                return 1
                ;;
        esac

        export "$name=$value"
    done < "$environment_file"
}

ensure_directory() {
    local directory
    local mode=${2:-0750}

    if [ "$#" -lt 1 ]; then
        installer_error "ensure_directory requires a directory"
        return 2
    fi
    directory=$1

    run mkdir -p -- "$directory"
    run chmod "$mode" -- "$directory"
}

write_file_if_changed() {
    local destination
    local mode=${2:-0640}
    local temporary_file

    if [ "$#" -lt 1 ]; then
        installer_error "write_file_if_changed requires a destination"
        return 2
    fi
    destination=$1

    if [ "${DRY_RUN:-0}" = "1" ]; then
        cat >/dev/null
        printf 'DRY RUN: + write file %q\n' "$destination"
        return 0
    fi

    temporary_file=$(mktemp "${destination}.tmp.XXXXXX") || return 1
    if ! cat > "$temporary_file"; then
        rm -f -- "$temporary_file"
        return 1
    fi
    if [ -f "$destination" ] && cmp -s -- "$temporary_file" "$destination"; then
        rm -f -- "$temporary_file"
        return 0
    fi

    chmod "$mode" -- "$temporary_file"
    mv -f -- "$temporary_file" "$destination"
}
