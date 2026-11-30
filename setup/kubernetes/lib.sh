#!/usr/bin/env bash
# kubectl / helm wrappers. Prefer MicroK8s when present.

k() {
    if command -v microk8s >/dev/null 2>&1; then
        microk8s kubectl "$@"
    else
        kubectl "$@"
    fi
}

h() {
    if command -v microk8s >/dev/null 2>&1; then
        microk8s helm3 "$@"
    else
        helm "$@"
    fi
}

AI_PLATFORM_NS=${AI_PLATFORM_NS:-ai-platform}
RAY_SYSTEM_NS=${RAY_SYSTEM_NS:-ray-system}
KUBERAY_CHART_VERSION=${KUBERAY_CHART_VERSION:-1.7.0}
