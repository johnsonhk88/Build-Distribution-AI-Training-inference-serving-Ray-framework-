"""Static checks for main-server installer templates and tunnel safety."""

from __future__ import annotations

from pathlib import Path
import re
import subprocess
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[1]


class MainServerTemplateTests(unittest.TestCase):
    def test_required_phase_scripts_exist_and_accept_dry_run(self) -> None:
        scripts = [
            "setup/main-server/10-configure-ray-head-mdns.sh",
            "setup/main-server/12-start-ray-head.sh",
            "setup/main-server/13-install-rustfs.sh",
            "setup/main-server/14-configure-model-rsync-source.sh",
            "setup/main-server/15-install-platform-api.sh",
            "setup/main-server/16-install-ngrok.sh",
            "setup/main-server/17-install-cloudflared.sh",
            "setup/main-server/18-verify-main-server.sh",
            "setup/main-server/19-download-and-serve-model.sh",
            "setup/main-server/20-install-monitoring.sh",
            "setup/main-server/21-install-mlflow.sh",
        ]
        for relative in scripts:
            path = REPOSITORY_ROOT / relative
            with self.subTest(script=relative):
                self.assertTrue(path.is_file(), f"missing {relative}")
                self.assertTrue(path.stat().st_mode & 0o111, f"not executable: {relative}")
                syntax = subprocess.run(
                    ["bash", "-n", str(path)],
                    cwd=REPOSITORY_ROOT,
                    text=True,
                    capture_output=True,
                    check=False,
                )
                self.assertEqual(syntax.returncode, 0, syntax.stderr)
                dry = subprocess.run(
                    ["bash", str(path), "--dry-run"],
                    cwd=REPOSITORY_ROOT,
                    text=True,
                    capture_output=True,
                    check=False,
                )
                self.assertEqual(dry.returncode, 0, dry.stderr)
                self.assertIn("DRY RUN", dry.stdout)

    def test_tunnel_examples_only_forward_local_api(self) -> None:
        ngrok = (REPOSITORY_ROOT / "examples/main-server/ngrok.yml.example").read_text(encoding="utf-8")
        cloudflared = (
            REPOSITORY_ROOT / "examples/main-server/cloudflared-config.yml.example"
        ).read_text(encoding="utf-8")
        for content, label in ((ngrok, "ngrok"), (cloudflared, "cloudflared")):
            with self.subTest(provider=label):
                self.assertIn("127.0.0.1:8088", content)
                self.assertNotIn(":6379", content)
                self.assertNotIn(":8265", content)
                self.assertNotIn(":8000", content)
                self.assertNotIn(":9000", content)
                self.assertNotIn(":9001", content)
                self.assertNotIn(":9090", content)
                self.assertNotIn(":3000", content)
                self.assertNotIn(":9100", content)
                self.assertNotIn(":9400", content)

    def test_host_stack_binds_private_ray_dashboard(self) -> None:
        host_stack = (REPOSITORY_ROOT / "scripts/host-stack.sh").read_text(encoding="utf-8")
        self.assertIn("start --head", host_stack)
        self.assertIn("--dashboard-host=127.0.0.1", host_stack)
        self.assertIn("8088", host_stack)
        self.assertNotRegex(host_stack, re.compile(r"--dashboard-host=0\.0\.0\.0"))

    def test_main_server_env_example_has_model_profiles_and_no_secrets(self) -> None:
        content = (REPOSITORY_ROOT / "examples/main-server/platform.env.example").read_text(
            encoding="utf-8"
        )
        self.assertIn("MODEL_PROFILE=main", content)
        self.assertIn("MODEL_ID=org/model-name", content)
        self.assertIn("INFERENCE_ENGINE=vllm", content)
        self.assertIn("VLLM_IMAGE=vllm/vllm-openai:v0.34.0", content)
        self.assertIn("SGLANG_IMAGE=lmsysorg/sglang:latest", content)
        self.assertIn("MLFLOW_TRACKING_URI=http://127.0.0.1:5000", content)
        self.assertIn("REMOTE_API_KEY=", content)
        self.assertNotRegex(content, re.compile(r"^REMOTE_API_KEY=\S+", re.M))
        self.assertNotIn("sk-", content)
        # Empty assignment placeholders are allowed; populated secret values are not.
        self.assertNotRegex(content, re.compile(r"PASSWORD=\S+", re.I))


if __name__ == "__main__":
    unittest.main()
