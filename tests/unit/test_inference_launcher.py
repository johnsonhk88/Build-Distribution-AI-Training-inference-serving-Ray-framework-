"""Inference launcher argv construction tests."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import unittest

LAUNCHER = Path(__file__).resolve().parents[2] / "deploy/inference/launch.py"
spec = importlib.util.spec_from_file_location("ai_platform_inference_launch", LAUNCHER)
assert spec and spec.loader
launcher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(launcher)


class InferenceLauncherTests(unittest.TestCase):
    def test_vllm_defaults_are_model_agnostic(self) -> None:
        command = launcher.build_command(
            {
                "INFERENCE_ENGINE": "vllm",
                "MODEL_PATH": "/models/org/name",
                "MODEL_ID": "org/name",
            }
        )
        self.assertIn("vllm.entrypoints.openai.api_server", command)
        self.assertIn("/models/org/name", command)
        self.assertIn("--served-model-name", command)
        self.assertNotIn("--language-model-only", command)
        self.assertNotIn("--tool-call-parser", command)
        self.assertNotIn("--reasoning-parser", command)
        self.assertNotIn("--trust-remote-code", command)

    def test_vllm_profile_flags_are_opt_in(self) -> None:
        command = launcher.build_command(
            {
                "INFERENCE_ENGINE": "vllm",
                "MODEL_PATH": "/model",
                "MODEL_ID": "org/name",
                "MODEL_TRUST_REMOTE_CODE": "1",
                "VLLM_LANGUAGE_MODEL_ONLY": "1",
                "VLLM_TOOL_CALL_PARSER": "hermes",
                "VLLM_REASONING_PARSER": "qwen3",
                "VLLM_EXTRA_ARGS_JSON": '["--max-num-seqs","8"]',
            }
        )
        self.assertIn("--trust-remote-code", command)
        self.assertIn("--language-model-only", command)
        self.assertIn("--enable-auto-tool-choice", command)
        self.assertIn("hermes", command)
        self.assertIn("qwen3", command)
        self.assertIn("--max-num-seqs", command)
        self.assertIn("8", command)

    def test_sglang_command_uses_profile_context_and_metrics(self) -> None:
        command = launcher.build_command(
            {
                "INFERENCE_ENGINE": "sglang",
                "MODEL_PATH": "/models/org/name",
                "MODEL_ID": "org/name",
                "MAX_MODEL_LEN": "8192",
                "SGLANG_MEM_FRACTION_STATIC": "0.8",
                "SGLANG_TOOL_CALL_PARSER": "qwen25",
                "SGLANG_REASONING_PARSER": "qwen3",
            }
        )
        self.assertIn("sglang.launch_server", command)
        self.assertIn("--context-length", command)
        self.assertIn("8192", command)
        self.assertIn("--mem-fraction-static", command)
        self.assertIn("0.8", command)
        self.assertIn("--enable-metrics", command)
        self.assertIn("qwen25", command)
        self.assertIn("qwen3", command)

    def test_invalid_engine_is_rejected(self) -> None:
        with self.assertRaises(SystemExit):
            launcher.build_command({"INFERENCE_ENGINE": "other"})


if __name__ == "__main__":
    unittest.main()
