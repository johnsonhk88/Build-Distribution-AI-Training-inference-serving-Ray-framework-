#!/usr/bin/env bash

# Platform paths and ownership are fixed. Environment path overrides are
# ignored so an inherited root environment cannot redirect privileged actions.
readonly AI_PLATFORM_ROOT=/opt/ai-platform
readonly AI_PLATFORM_ETC_DIR=/etc/ai-platform
readonly AI_PLATFORM_DATA_DIR=/var/lib/ai-platform
readonly AI_PLATFORM_CACHE_DIR=/var/cache/ai-platform
readonly AI_PLATFORM_LOG_DIR=/var/lib/ai-platform/logs
readonly AI_PLATFORM_GROUP=ai-platform
readonly AI_PLATFORM_MODELS_DIR=/var/lib/ai-platform/models
readonly AI_PLATFORM_ARTIFACTS_DIR=/var/lib/ai-platform/artifacts

platform_paths_error() {
    printf 'ERROR: %s\n' "$*" >&2
}

validate_platform_path() {
    local path_name=${1:-}
    local path=${2:-}

    if [ "$#" -ne 2 ]; then
        platform_paths_error "validate_platform_path requires a name and path"
        return 2
    fi

    case "$path" in
        ""|/|/../*|/*/../*|*/..|*//*)
            platform_paths_error "unsafe platform path for $path_name: $path"
            return 1
            ;;
        /*)
            ;;
        *)
            platform_paths_error "unsafe platform path for $path_name: $path"
            return 1
            ;;
    esac

    case "$path" in
        /bin|/boot|/dev|/etc|/home|/lib|/lib64|/media|/mnt|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/var)
            platform_paths_error "unsafe platform path for $path_name: $path"
            return 1
            ;;
    esac
}

validate_platform_path_components() {
    local path_name=${1:-}
    local path=${2:-}
    local component
    local current_path=/
    local relative_path
    local -a components

    if [ "$#" -ne 2 ]; then
        platform_paths_error "validate_platform_path_components requires a name and path"
        return 2
    fi

    relative_path=${path#/}
    IFS=/ read -r -a components <<< "$relative_path"
    for component in "${components[@]}"; do
        current_path="${current_path%/}/$component"
        if [ -L "$current_path" ]; then
            platform_paths_error "platform path component is a symbolic link for $path_name: $current_path"
            return 1
        fi
        if [ ! -e "$current_path" ]; then
            break
        fi
    done
}

validate_platform_paths() {
    local path_name
    local path

    for path_name in \
        AI_PLATFORM_ROOT \
        AI_PLATFORM_ETC_DIR \
        AI_PLATFORM_DATA_DIR \
        AI_PLATFORM_CACHE_DIR; do
        path=${!path_name}
        validate_platform_path "$path_name" "$path" || return 1
        validate_platform_path_components "$path_name" "$path" || return 1
        case "$path" in
            */ai-platform)
                ;;
            *)
                platform_paths_error "$path_name must end with /ai-platform: $path"
                return 1
                ;;
        esac
    done

    for path_name in \
        AI_PLATFORM_MODELS_DIR \
        AI_PLATFORM_ARTIFACTS_DIR \
        AI_PLATFORM_LOG_DIR; do
        path=${!path_name}
        validate_platform_path "$path_name" "$path" || return 1
        validate_platform_path_components "$path_name" "$path" || return 1
        case "$path" in
            "$AI_PLATFORM_DATA_DIR"/*)
                ;;
            *)
                platform_paths_error "$path_name must be inside AI_PLATFORM_DATA_DIR: $path"
                return 1
                ;;
        esac
    done
}
