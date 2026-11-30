"""Static checks for RustFS replacing MinIO as the lab S3 store."""

from __future__ import annotations

from pathlib import Path
import subprocess
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[1]


def read(relative: str) -> str:
    return (REPOSITORY_ROOT / relative).read_text(encoding="utf-8")


class RustfsReplacementTests(unittest.TestCase):
    def test_rustfs_compose_is_private_and_not_minio(self) -> None:
        content = read("deploy/rustfs/docker-compose.yml")
        self.assertIn("rustfs/rustfs:1.0.1", content)
        self.assertIn("127.0.0.1:9001:9001", content)
        self.assertIn("9000:9000", content)
        self.assertIn("/health", content)
        self.assertIn("/var/lib/ai-platform/rustfs", content)
        self.assertIn("ai-platform", content)
        self.assertNotIn("minio/minio", content)
        self.assertNotIn("0.0.0.0:9001", content)

    def test_phase_13_uses_rustfs_not_minio_images(self) -> None:
        content = read("setup/main-server/13-install-rustfs.sh")
        self.assertIn("deploy/rustfs", content)
        self.assertIn("ensure_s3_buckets.py", content)
        self.assertIn("10001", content)
        self.assertNotIn("minio/minio", content)
        self.assertNotIn("minio/mc", content)
        self.assertNotIn("MINIO_ROOT_PASSWORD", content)

    def test_phase_13_dry_run(self) -> None:
        result = subprocess.run(
            ["bash", "setup/main-server/13-install-rustfs.sh", "--dry-run"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("DRY RUN", result.stdout)
        self.assertIn("RustFS", result.stdout)

    def test_legacy_minio_installer_delegates(self) -> None:
        result = subprocess.run(
            ["bash", "setup/main-server/13-install-minio.sh", "--dry-run"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("RustFS", result.stderr)
        self.assertIn("DRY RUN", result.stdout)

    def test_host_stack_lists_rustfs_not_minio(self) -> None:
        content = read("scripts/host-stack.sh")
        self.assertIn("rustfs", content)
        self.assertNotIn("minio", content.lower())
        result = subprocess.run(
            ["bash", "scripts/host-stack.sh", "--help"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rustfs", result.stdout)
        self.assertNotIn("minio", result.stdout.lower())

    def test_env_examples_have_no_secrets(self) -> None:
        server = read("examples/main-server/rustfs.env.example")
        client = read("examples/laptop-worker/rustfs-client.env.example")
        self.assertIn("RUSTFS_ACCESS_KEY=aiplatform", server)
        self.assertIn("RUSTFS_SECRET_KEY=", server)
        self.assertNotRegex(server, r"^RUSTFS_SECRET_KEY=\S+")
        self.assertIn("RUSTFS_ENDPOINT=http://ray-head.local:9000", client)
        self.assertNotIn("minio/minio", server)
        self.assertFalse((REPOSITORY_ROOT / "deploy/minio/docker-compose.yml").exists())

    def test_ensure_s3_buckets_script_exists(self) -> None:
        path = REPOSITORY_ROOT / "scripts/ensure_s3_buckets.py"
        self.assertTrue(path.is_file())
        self.assertIn("datasets", path.read_text(encoding="utf-8"))
        self.assertIn("mlflow", path.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
