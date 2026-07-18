from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class ModelProfile:
    profile_id: str
    model_id: str
    node_role: str
    precision: str
    text_only: bool
    max_model_len: int
    minimum_free_vram_gib: float


@dataclass(frozen=True)
class AdmissionDecision:
    allowed: bool
    reason: str
    profile: ModelProfile


MAIN_SERVER_PROFILE = ModelProfile(
    profile_id="qwen35-9b-main",
    model_id="unsloth/Qwen3.5-9B",
    node_role="main-server",
    precision="bf16",
    text_only=True,
    max_model_len=4096,
    minimum_free_vram_gib=27.0,
)

LAPTOP_WORKER_PROFILE = ModelProfile(
    profile_id="qwen35-2b-laptop",
    model_id="cyankiwi/Qwen3.5-2B-AWQ-4bit",
    node_role="laptop-worker",
    precision="awq-4bit",
    text_only=True,
    max_model_len=4096,
    minimum_free_vram_gib=6.0,
)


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
