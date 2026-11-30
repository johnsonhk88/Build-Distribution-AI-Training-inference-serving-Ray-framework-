"""Static checks for host-stack.sh replacing systemd."""

from __future__ import annotations

from pathlib import Path
import subprocess
import unittest

REPOSITORY_ROOT = Path(__file__).resolve().parents[1]


class HostStackTests(unittest.TestCase):
    def test_host_stack_help_and_dry_run(self) -> None:
        help_result = subprocess.run(
            ["bash", "scripts/host-stack.sh", "--help"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(help_result.returncode, 0, help_result.stderr)
        self.assertIn("rustfs", help_result.stdout)
        self.assertIn("sglang", help_result.stdout)
        self.assertIn("mlflow", help_result.stdout)
        self.assertNotIn("systemctl", help_result.stdout)

        dry = subprocess.run(
            ["bash", "scripts/host-stack.sh", "--dry-run", "up", "ray"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertIn("DRY RUN", dry.stdout)
        self.assertIn("dashboard-host=127.0.0.1", dry.stdout)
        self.assertNotIn("0.0.0.0", dry.stdout.split("dashboard-host=")[-1][:20])

    def test_host_stack_engine_dry_run(self) -> None:
        result = subprocess.run(
            ["bash", "scripts/host-stack.sh", "--dry-run", "engine", "sglang"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("sglang", result.stdout)
        self.assertIn("DRY RUN", result.stdout)

    def test_no_systemd_units(self) -> None:
        systemd = REPOSITORY_ROOT / "deploy/systemd"
        self.assertFalse(systemd.exists() or any(systemd.glob("*.service")))

    def test_wrapper_delegates(self) -> None:
        result = subprocess.run(
            ["bash", "scripts/service-control.sh", "--help"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("host-stack", result.stderr)
        self.assertIn("rustfs", result.stdout)

    def test_phase_scripts_do_not_install_units(self) -> None:
        for relative in (
            "setup/main-server/12-start-ray-head.sh",
            "setup/main-server/15-install-platform-api.sh",
            "setup/main-server/19-download-and-serve-model.sh",
        ):
            content = (REPOSITORY_ROOT / relative).read_text(encoding="utf-8")
            self.assertNotIn("systemctl", content)
            self.assertIn("host-stack.sh", content)


if __name__ == "__main__":
    unittest.main()
