"""Zero-dependency tests for Ray head discovery."""

from __future__ import annotations

import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[1]
DISCOVERY_LIBRARY = REPOSITORY_ROOT / "setup/shared/lib/discovery.sh"
DISCOVERY_SCRIPT = REPOSITORY_ROOT / "setup/shared/discover-ray-head.sh"


def run_bash(script: str, *, environment: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    # Clear discovery-related vars unless the test supplies them.
    for key in list(env):
        if key.startswith(("RAY_HEAD_", "RAY_")):
            env.pop(key, None)
    if environment:
        env.update(environment)
    return subprocess.run(
        ["bash", "-c", script],
        cwd=REPOSITORY_ROOT,
        env=env,
        text=True,
        capture_output=True,
        check=False,
    )


class DiscoveryTests(unittest.TestCase):
    def test_explicit_address_wins(self) -> None:
        result = run_bash(
            f'source "{DISCOVERY_LIBRARY}"; discover_ray_head',
            environment={"RAY_HEAD_ADDRESS": "10.0.0.5:6379"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "10.0.0.5:6379")

    def test_explicit_host_gets_default_port(self) -> None:
        result = run_bash(
            f'source "{DISCOVERY_LIBRARY}"; discover_ray_head',
            environment={"RAY_HEAD_ADDRESS": "10.0.0.5"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "10.0.0.5:6379")

    def test_tailscale_before_mdns(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            bin_dir = Path(directory) / "bin"
            bin_dir.mkdir()
            getent = bin_dir / "getent"
            getent.write_text(
                textwrap.dedent(
                    """\
                    #!/usr/bin/env bash
                    if [ "$1" = ahostsv4 ] && [ "$2" = "ray-head.tailnet.ts.net" ]; then
                        printf '100.64.0.2 STREAM ray-head.tailnet.ts.net\\n'
                        exit 0
                    fi
                    exit 1
                    """
                ),
                encoding="utf-8",
            )
            getent.chmod(0o755)
            avahi = bin_dir / "avahi-resolve-host-name"
            avahi.write_text("#!/usr/bin/env bash\nexit 1\n", encoding="utf-8")
            avahi.chmod(0o755)

            result = run_bash(
                f'export PATH="{bin_dir}:$PATH"; source "{DISCOVERY_LIBRARY}"; discover_ray_head',
                environment={"RAY_HEAD_TAILSCALE_HOST": "ray-head.tailnet.ts.net"},
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "100.64.0.2:6379")

    def test_mdns_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            bin_dir = Path(directory) / "bin"
            bin_dir.mkdir()
            getent = bin_dir / "getent"
            getent.write_text("#!/usr/bin/env bash\nexit 1\n", encoding="utf-8")
            getent.chmod(0o755)
            avahi = bin_dir / "avahi-resolve-host-name"
            avahi.write_text(
                textwrap.dedent(
                    """\
                    #!/usr/bin/env bash
                    if [ "$1" = "-4" ] && [ "$2" = "ray-head.local" ]; then
                        printf 'ray-head.local\\t192.168.1.20\\n'
                        exit 0
                    fi
                    exit 1
                    """
                ),
                encoding="utf-8",
            )
            avahi.chmod(0o755)

            result = run_bash(
                f'export PATH="{bin_dir}:$PATH"; source "{DISCOVERY_LIBRARY}"; discover_ray_head',
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "192.168.1.20:6379")

    def test_failure_lists_attempted_sources(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            bin_dir = Path(directory) / "bin"
            bin_dir.mkdir()
            for name in ("getent", "avahi-resolve-host-name"):
                path = bin_dir / name
                path.write_text("#!/usr/bin/env bash\nexit 1\n", encoding="utf-8")
                path.chmod(0o755)

            result = run_bash(
                f'export PATH="{bin_dir}:$PATH"; source "{DISCOVERY_LIBRARY}"; discover_ray_head',
                environment={"RAY_HEAD_TAILSCALE_HOST": "missing.tailnet.ts.net"},
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("RAY_HEAD_ADDRESS", result.stderr)
            self.assertIn("RAY_HEAD_TAILSCALE_HOST", result.stderr)
            self.assertIn("ray-head.local", result.stderr)

    def test_cli_supports_dry_run(self) -> None:
        result = subprocess.run(
            ["bash", str(DISCOVERY_SCRIPT), "--dry-run"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
            env={**os.environ, "RAY_HEAD_ADDRESS": "10.0.0.8:6379"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("DRY RUN", result.stdout)
        self.assertIn("10.0.0.8:6379", result.stdout)


if __name__ == "__main__":
    unittest.main()
