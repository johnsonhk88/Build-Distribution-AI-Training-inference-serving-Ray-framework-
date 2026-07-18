"""Model admission checks."""

from __future__ import annotations

import unittest

from ray_ai_platform.model_profiles import (
    MAIN_SERVER_PROFILE,
    LAPTOP_WORKER_PROFILE,
    AdmissionDecision,
    evaluate_profile,
)


class ModelProfileTests(unittest.TestCase):
    def test_main_server_profile_accepted_with_enough_vram(self) -> None:
        decision = evaluate_profile(MAIN_SERVER_PROFILE, free_vram_gib=30.0, text_only=True)
        self.assertIsInstance(decision, AdmissionDecision)
        self.assertTrue(decision.allowed)
        self.assertEqual(decision.profile.model_id, "unsloth/Qwen3.5-9B")

    def test_main_server_profile_rejected_on_low_vram(self) -> None:
        decision = evaluate_profile(MAIN_SERVER_PROFILE, free_vram_gib=8.0, text_only=True)
        self.assertFalse(decision.allowed)
        self.assertIn("VRAM", decision.reason)

    def test_laptop_rejects_main_server_9b_bf16(self) -> None:
        decision = evaluate_profile(
            MAIN_SERVER_PROFILE,
            free_vram_gib=8.0,
            text_only=True,
            node_role="laptop-worker",
        )
        self.assertFalse(decision.allowed)
        self.assertIn("node_role", decision.reason)

    def test_laptop_profile_accepted_with_enough_vram(self) -> None:
        decision = evaluate_profile(
            LAPTOP_WORKER_PROFILE,
            free_vram_gib=7.0,
            text_only=True,
            node_role="laptop-worker",
        )
        self.assertTrue(decision.allowed)
        self.assertEqual(decision.profile.model_id, "cyankiwi/Qwen3.5-2B-AWQ-4bit")

    def test_rejects_when_text_only_required_but_disabled(self) -> None:
        decision = evaluate_profile(MAIN_SERVER_PROFILE, free_vram_gib=30.0, text_only=False)
        self.assertFalse(decision.allowed)
        self.assertIn("text-only", decision.reason)


if __name__ == "__main__":
    unittest.main()
