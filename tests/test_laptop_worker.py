"""Static and dry-run checks for laptop-worker installers."""

from __future__ import annotations

from pathlib import Path
import subprocess
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[1]


class LaptopWorkerTests(unittest.TestCase):
    def test_required_scripts_exist_and_accept_dry_run(self) -> None:
        scripts = [
            "setup/laptop-worker/21-configure-rustfs-client.sh",
            "setup/laptop-worker/22-sync-models.sh",
            "setup/laptop-worker/23-discover-and-join-ray.sh",
            "setup/laptop-worker/24-verify-laptop-worker.sh",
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
                    env={
                        **dict(**{k: v for k, v in __import__("os").environ.items()}),
                        "RAY_HEAD_ADDRESS": "10.0.0.5:6379",
                        "MODEL_SYNC_SOURCE": "ai-sync@10.0.0.5:/var/lib/ai-platform/models/",
                        "RUSTFS_ENDPOINT": "http://10.0.0.5:9000",
                    },
                )
                self.assertEqual(dry.returncode, 0, dry.stderr)
                self.assertIn("DRY RUN", dry.stdout)

    def test_worker_env_example_uses_small_model_profile(self) -> None:
        content = (REPOSITORY_ROOT / "examples/laptop-worker/worker.env.example").read_text(
            encoding="utf-8"
        )
        self.assertIn("cyankiwi/Qwen3.5-2B-AWQ-4bit", content)
        self.assertIn("RAY_HEAD_ADDRESS=", content)
        self.assertNotIn("unsloth/Qwen3.5-9B", content)

    def test_join_script_uses_discovery_and_worker_mode(self) -> None:
        content = (REPOSITORY_ROOT / "setup/laptop-worker/23-discover-and-join-ray.sh").read_text(
            encoding="utf-8"
        )
        self.assertIn("discover_ray_head", content)
        self.assertIn("ray start --address=", content)
        self.assertNotIn("ray start --head", content)


if __name__ == "__main__":
    unittest.main()
