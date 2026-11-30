"""Regression checks that model selection is data-driven, not hardcoded."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[1]
MODEL_LITERALS = ("unsloth/Qwen3.5-9B", "cyankiwi/Qwen3.5-2B-AWQ-4bit")
CODE_PATHS = (
    "scripts/download_model.py",
    "scripts/serve_inference_docker.sh",
    "scripts/host-stack.sh",
    "scripts/modelctl.sh",
    "scripts/evaluate_model.py",
    "setup/main-server/19-download-and-serve-model.sh",
    "setup/kubernetes/34-deploy-inference.sh",
    "setup/kubernetes/35-deploy-api.sh",
    "deploy/inference/docker-compose.yml",
    "deploy/inference/launch.py",
    "deploy/k8s/inference/base/deployment.yaml",
    "deploy/k8s/inference/overlays/vllm/kustomization.yaml",
    "deploy/k8s/inference/overlays/sglang/kustomization.yaml",
    "deploy/k8s/api/deployment.yaml",
    "src/ray_ai_platform/model_profiles.py",
    "src/ray_ai_platform/settings.py",
)


class ModelConfigurabilityTests(unittest.TestCase):
    def test_code_and_manifests_do_not_pin_a_model(self) -> None:
        for relative in CODE_PATHS:
            content = (REPOSITORY_ROOT / relative).read_text(encoding="utf-8")
            for literal in MODEL_LITERALS:
                with self.subTest(path=relative, literal=literal):
                    self.assertNotIn(literal, content)

    def test_modelctl_lists_profiles_as_json(self) -> None:
        result = subprocess.run(
            ["bash", "scripts/modelctl.sh", "list", "--json"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["default_profile"], "main")
        profile_ids = {item["profile_id"] for item in payload["profiles"]}
        self.assertEqual(profile_ids, {"main", "laptop", "generic"})

    def test_modelctl_ad_hoc_model_uses_generic_profile(self) -> None:
        result = subprocess.run(
            [
                "bash",
                "scripts/modelctl.sh",
                "env",
                "--model-id",
                "mistralai/Mistral-7B-Instruct-v0.3",
            ],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("MODEL_PROFILE=generic", result.stdout)
        self.assertIn("MODEL_ID=mistralai/Mistral-7B-Instruct-v0.3", result.stdout)
        self.assertIn("VLLM_TOOL_CALL_PARSER=''", result.stdout)

    def test_cli_model_id_beats_exported_profile(self) -> None:
        result = subprocess.run(
            [
                "bash",
                "scripts/modelctl.sh",
                "env",
                "--model-id",
                "mistralai/Mistral-7B-Instruct-v0.3",
            ],
            cwd=REPOSITORY_ROOT,
            env={**__import__("os").environ, "MODEL_PROFILE": "main"},
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("MODEL_PROFILE=generic", result.stdout)
        self.assertIn("VLLM_TOOL_CALL_PARSER=''", result.stdout)


if __name__ == "__main__":
    unittest.main()
