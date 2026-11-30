"""Model registry and profile resolver tests."""

from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from ray_ai_platform.model_config import (
    ModelConfigError,
    format_env,
    format_k8s_env,
    load_registry,
    resolve_profile,
)

REPOSITORY_ROOT = Path(__file__).resolve().parents[2]
CONFIG = REPOSITORY_ROOT / "configs/model-profiles.yaml"


class ModelConfigTests(unittest.TestCase):
    def test_registry_loads_profiles_and_default(self) -> None:
        registry = load_registry(CONFIG)
        self.assertEqual(registry.default_profile, "main")
        self.assertEqual(registry.get().model_id, "unsloth/Qwen3.5-9B")
        self.assertEqual(registry.get("laptop").model_id, "cyankiwi/Qwen3.5-2B-AWQ-4bit")
        self.assertEqual(registry.get("generic").model_id, "")

    def test_default_profile_resolves_expected_path(self) -> None:
        with patch.dict(os.environ, {}, clear=True):
            resolved = resolve_profile(config_path=CONFIG, models_dir="/srv/models")
        self.assertEqual(resolved.profile.profile_id, "main")
        self.assertEqual(resolved.subpath, "unsloth/Qwen3.5-9B")
        self.assertEqual(str(resolved.host_path), "/srv/models/unsloth/Qwen3.5-9B")
        self.assertEqual(resolved.served_model_name, "unsloth/Qwen3.5-9B")
        self.assertEqual(resolved.to_env()["MODEL_PATH"], "/model")
        self.assertEqual(resolved.to_env(k8s=True)["MODEL_PATH"], "/models/unsloth/Qwen3.5-9B")

    def test_arbitrary_model_id_uses_generic_profile_and_no_qwen_parsers(self) -> None:
        with patch.dict(os.environ, {"MODEL_ID": "mistralai/Mistral-7B-Instruct-v0.3"}, clear=True):
            resolved = resolve_profile(config_path=CONFIG, models_dir="/srv/models")
        self.assertEqual(resolved.profile.profile_id, "generic")
        self.assertEqual(resolved.profile.model_id, "mistralai/Mistral-7B-Instruct-v0.3")
        self.assertEqual(resolved.profile.vllm.tool_call_parser, "")
        self.assertEqual(resolved.profile.sglang.reasoning_parser, "")
        self.assertEqual(resolved.subpath, "mistralai/Mistral-7B-Instruct-v0.3")

    def test_explicit_profile_with_model_override_clears_parsers(self) -> None:
        with patch.dict(os.environ, {}, clear=True):
            resolved = resolve_profile(
                profile_id="main",
                config_path=CONFIG,
                models_dir="/srv/models",
                overrides={"model_id": "meta-llama/Llama-3.1-8B-Instruct"},
            )
        self.assertEqual(resolved.profile.profile_id, "main")
        self.assertEqual(resolved.profile.vllm.tool_call_parser, "")
        self.assertEqual(resolved.profile.vllm.reasoning_parser, "")
        self.assertFalse(resolved.profile.vllm.language_model_only)

    def test_engine_and_context_overrides(self) -> None:
        with patch.dict(
            os.environ,
            {
                "INFERENCE_ENGINE": "sglang",
                "MAX_MODEL_LEN": "8192",
                "GPU_MEMORY_UTILIZATION": "0.75",
            },
            clear=True,
        ):
            resolved = resolve_profile(config_path=CONFIG, models_dir="/srv/models")
        self.assertEqual(resolved.engine, "sglang")
        self.assertEqual(resolved.profile.max_model_len, 8192)
        self.assertEqual(resolved.profile.gpu_memory_utilization, 0.75)
        self.assertEqual(resolved.to_env()["SGLANG_TOOL_CALL_PARSER"], "qwen25")

    def test_path_must_stay_inside_models_root(self) -> None:
        with patch.dict(os.environ, {}, clear=True):
            with self.assertRaises(ModelConfigError):
                resolve_profile(
                    config_path=CONFIG,
                    models_dir="/srv/models",
                    overrides={"model_path": "../../etc/passwd"},
                )

    def test_new_model_id_does_not_reuse_stale_host_path(self) -> None:
        with patch.dict(
            os.environ,
            {
                "MODEL_PROFILE": "main",
                "MODEL_ID": "mistralai/Mistral-7B-Instruct-v0.3",
                "MODEL_HOST_PATH": "/srv/models/unsloth/Qwen3.5-9B",
            },
            clear=True,
        ):
            resolved = resolve_profile(config_path=CONFIG, models_dir="/srv/models")
        self.assertEqual(
            resolved.host_path,
            Path("/srv/models/mistralai/Mistral-7B-Instruct-v0.3"),
        )

    def test_unknown_profile_is_rejected(self) -> None:
        with self.assertRaises(ModelConfigError):
            load_registry(CONFIG).get("does-not-exist")

    def test_env_formats_are_shell_and_configmap_safe(self) -> None:
        with patch.dict(os.environ, {}, clear=True):
            resolved = resolve_profile(config_path=CONFIG, models_dir="/srv/models")
        shell_env = format_env(resolved)
        self.assertIn("export MODEL_PROFILE=main", shell_env)
        self.assertIn("export MODEL_HOST_PATH=/srv/models/unsloth/Qwen3.5-9B", shell_env)
        k8s_env = format_k8s_env(resolved)
        self.assertIn("MODEL_PATH=/models/unsloth/Qwen3.5-9B", k8s_env)
        self.assertNotIn("MODEL_HOST_PATH", k8s_env)

    def test_profile_path_can_be_relative(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / "profiles.yaml"
            config.write_text(
                """
default_profile: custom
profiles:
  - profile_id: custom
    model_id: org/name
    path: local/name
""",
                encoding="utf-8",
            )
            with patch.dict(os.environ, {}, clear=True):
                resolved = resolve_profile(config_path=config, models_dir=directory)
            self.assertEqual(str(resolved.host_path), f"{directory}/local/name")

    def test_select_writes_profile_and_clears_stale_overrides(self) -> None:
        from ray_ai_platform.model_config import main as model_main

        with tempfile.TemporaryDirectory() as directory:
            env_file = Path(directory) / "main-server.env"
            env_file.write_text(
                "REMOTE_API_KEY=test\nMODEL_PROFILE=old\nMODEL_ID=old/model\n"
                "MODEL_HOST_PATH=/srv/models/old/model\n",
                encoding="utf-8",
            )
            with patch.dict(os.environ, {}, clear=True):
                code = model_main(
                    [
                        "select",
                        "--config-file",
                        str(CONFIG),
                        "--models-dir",
                        str(Path(directory) / "models"),
                        "--profile",
                        "main",
                        "--env-file",
                        str(env_file),
                    ]
                )
            self.assertEqual(code, 0)
            content = env_file.read_text(encoding="utf-8")
            self.assertIn("MODEL_PROFILE=main", content)
            self.assertIn("MODEL_ID=", content)
            self.assertIn("MODEL_HOST_PATH=", content)
            self.assertIn("MODEL_PATH=", content)
            self.assertIn("REMOTE_API_KEY=test", content)


if __name__ == "__main__":
    unittest.main()
