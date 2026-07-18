#!/usr/bin/env bash

# Resolve the Ray head address for laptop workers and clients.
# Order: RAY_HEAD_ADDRESS, RAY_HEAD_TAILSCALE_HOST, ray-head.local (mDNS).

readonly RAY_GCS_PORT=6379
readonly RAY_HEAD_MDNS_NAME=ray-head.local

discovery_error() {
    printf 'ERROR: %s\n' "$*" >&2
}

normalize_ray_address() {
    local candidate=${1:-}

    if [ -z "$candidate" ]; then
        discovery_error "normalize_ray_address requires a host or host:port"
        return 2
    fi

    case "$candidate" in
        *:*:*)
            # IPv6 is not supported in the first version.
            discovery_error "IPv6 Ray head addresses are not supported: $candidate"
            return 1
            ;;
        *:*)
            printf '%s\n' "$candidate"
            ;;
        *)
            printf '%s:%s\n' "$candidate" "$RAY_GCS_PORT"
            ;;
    esac
}

resolve_hostname_to_ipv4() {
    local hostname=${1:-}
    local resolved

    if [ -z "$hostname" ]; then
        discovery_error "resolve_hostname_to_ipv4 requires a hostname"
        return 2
    fi

    if command -v getent >/dev/null 2>&1; then
        resolved=$(getent ahostsv4 "$hostname" 2>/dev/null | awk 'NR==1 {print $1; exit}')
        if [ -n "$resolved" ]; then
            printf '%s\n' "$resolved"
            return 0
        fi
    fi

    if command -v avahi-resolve-host-name >/dev/null 2>&1; then
        resolved=$(avahi-resolve-host-name -4 "$hostname" 2>/dev/null | awk '{print $2; exit}')
        if [ -n "$resolved" ]; then
            printf '%s\n' "$resolved"
            return 0
        fi
    fi

    return 1
}

discover_ray_head() {
    local attempted=()
    local host
    local resolved

    if [ -n "${RAY_HEAD_ADDRESS:-}" ]; then
        normalize_ray_address "$RAY_HEAD_ADDRESS"
        return 0
    fi
    attempted+=("RAY_HEAD_ADDRESS")

    if [ -n "${RAY_HEAD_TAILSCALE_HOST:-}" ]; then
        attempted+=("RAY_HEAD_TAILSCALE_HOST=${RAY_HEAD_TAILSCALE_HOST}")
        if resolved=$(resolve_hostname_to_ipv4 "$RAY_HEAD_TAILSCALE_HOST"); then
            normalize_ray_address "$resolved"
            return 0
        fi
    else
        attempted+=("RAY_HEAD_TAILSCALE_HOST")
    fi

    attempted+=("$RAY_HEAD_MDNS_NAME")
    if resolved=$(resolve_hostname_to_ipv4 "$RAY_HEAD_MDNS_NAME"); then
        normalize_ray_address "$resolved"
        return 0
    fi

    discovery_error "unable to discover Ray head"
    discovery_error "attempted sources: ${attempted[*]}"
    discovery_error "set RAY_HEAD_ADDRESS=host:6379, configure RAY_HEAD_TAILSCALE_HOST, or advertise ray-head.local"
    return 1
}
