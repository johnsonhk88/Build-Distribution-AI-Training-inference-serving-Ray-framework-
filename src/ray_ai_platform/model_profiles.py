from __future__ import annotations

from dataclasses import dataclass

from ray_ai_platform.model_config import ModelProfile, load_registry

# Compatibility aliases for callers that used the old hardcoded profiles.
# The registry in configs/model-profiles.yaml is the source of truth.
_REGISTRY = load_registry()
MAIN_SERVER_PROFILE = _REGISTRY.profiles.get("main") or _REGISTRY.get()
LAPTOP_WORKER_PROFILE = _REGISTRY.profiles.get("laptop") or _REGISTRY.get()


@dataclass(frozen=True)
class AdmissionDecision:
    allowed: bool
    reason: str
    profile: ModelProfile


def evaluate_profile(
    profile: ModelProfile,
    free_vram_gib: float,
    text_only: bool,
    node_role: str | None = None,
) -> AdmissionDecision:
    if node_role is not None and node_role != profile.node_role:
        return AdmissionDecision(
            allowed=False,
            reason=f"node_role {node_role!r} cannot host profile role {profile.node_role!r}",
            profile=profile,
        )

    if profile.text_only and not text_only:
        return AdmissionDecision(
            allowed=False,
            reason="profile requires text-only mode for the first deployment",
            profile=profile,
        )

    if free_vram_gib < profile.minimum_free_vram_gib:
        return AdmissionDecision(
            allowed=False,
            reason=(
                f"insufficient free VRAM: have {free_vram_gib:.1f} GiB, "
                f"need {profile.minimum_free_vram_gib:.1f} GiB"
            ),
            profile=profile,
        )

    return AdmissionDecision(allowed=True, reason="admitted", profile=profile)
