"""Zero-dependency behavioral tests for shared installer shell scripts."""

from __future__ import annotations

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[1]
COMMON_LIBRARY = REPOSITORY_ROOT / "setup/shared/lib/common.sh"
PLATFORM_PATHS_LIBRARY = REPOSITORY_ROOT / "setup/shared/lib/platform-paths.sh"
DIRECTORY_PHASE = REPOSITORY_ROOT / "setup/shared/05-configure-platform-directories.sh"
PHASE_SCRIPTS = (
    "setup/shared/00-preflight.sh",
    "setup/shared/01-install-base-tools.sh",
    "setup/shared/03-install-python-runtime.sh",
    "setup/shared/05-configure-platform-directories.sh",
)


def run_bash(script: str, *, environment: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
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


class SharedInstallerTests(unittest.TestCase):
    def test_run_renders_dry_run_command_without_executing_it(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory) / "must-not-exist"
            result = run_bash(
                f'source "{COMMON_LIBRARY}"; DRY_RUN=1; run touch "{marker}"'
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("+ touch", result.stdout)
            self.assertIn(str(marker), result.stdout)
            self.assertFalse(marker.exists())

    def test_load_env_file_rejects_group_or_world_writable_files(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            environment_file = Path(directory) / "platform.env"
            environment_file.write_text("REMOTE_API_KEY=not-a-real-secret\n", encoding="utf-8")
            environment_file.chmod(0o666)

            result = run_bash(
                f'source "{COMMON_LIBRARY}"; load_env_file "{environment_file}"'
            )

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("refusing unsafe environment file", result.stderr)

    def test_load_env_file_rejects_non_assignment_content_without_evaluating_it(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            environment_file = Path(directory) / "platform.env"
            marker = Path(directory) / "must-not-exist"
            environment_file.write_text(
                f"REMOTE_API_KEY=$(touch {marker})\n", encoding="utf-8"
            )
            environment_file.chmod(0o640)

            result = run_bash(
                f'source "{COMMON_LIBRARY}"; load_env_file "{environment_file}"'
            )

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("invalid environment assignment", result.stderr)
            self.assertFalse(marker.exists())

    def test_load_env_file_rejects_names_outside_the_platform_allowlist(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            environment_file = Path(directory) / "platform.env"
            environment_file.write_text("PATH=/unsafe/bin\n", encoding="utf-8")
            environment_file.chmod(0o640)

            result = run_bash(
                f'source "{COMMON_LIBRARY}"; load_env_file "{environment_file}"'
            )

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("not allowed", result.stderr)

    def test_load_env_file_accepts_documented_platform_variable_prefixes(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            environment_file = Path(directory) / "platform.env"
            environment_file.write_text(
                "AI_PLATFORM_NAME=local\nHF_TOKEN=token\nMINIO_ENDPOINT=endpoint\n"
                "RUSTFS_ACCESS_KEY=aiplatform\nS3_ENDPOINT=http://127.0.0.1:9000\n"
                "REMOTE_API_KEY=key\nNGROK_AUTHTOKEN=token\nCLOUDFLARE_TUNNEL=tunnel\n"
                "RAY_ADDRESS=address\nMODEL_NAME=model\nTRUSTED_HOST=host\n"
                "MLFLOW_TRACKING_URI=http://127.0.0.1:5000\nLAPTOP_MODEL_ID=org/small\n"
                "SSH_PORT=22\nVLLM_HOST=host\nINFERENCE_ENGINE=vllm\n"
                "SGLANG_IMAGE=lmsysorg/sglang:latest\nGPU_MEMORY_UTILIZATION=0.90\n"
                "GRAFANA_ADMIN_USER=admin\nPROMETHEUS_RETENTION=30d\n",
                encoding="utf-8",
            )
            environment_file.chmod(0o640)

            result = run_bash(
                f'''source "{COMMON_LIBRARY}"
load_env_file "{environment_file}"
test "$AI_PLATFORM_NAME" = local
test "$VLLM_HOST" = host
test "$INFERENCE_ENGINE" = vllm
test "$GPU_MEMORY_UTILIZATION" = 0.90'''
            )

            self.assertEqual(result.returncode, 0, result.stderr)

    def test_load_env_file_rejects_a_file_not_owned_by_the_effective_user(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            environment_file = Path(directory) / "platform.env"
            environment_file.write_text("AI_PLATFORM_NAME=local\n", encoding="utf-8")
            environment_file.chmod(0o640)

            result = run_bash(
                f'''source "{COMMON_LIBRARY}"
stat() {{ command stat "$@" | sed "s/^$(id -u)$/99999/"; }}
load_env_file "{environment_file}"'''
            )

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("environment file owner", result.stderr)

    def test_helpers_report_missing_required_arguments(self) -> None:
        for function_call, expected_error in (
            ("load_env_file", "load_env_file requires an environment file"),
            ("ensure_directory", "ensure_directory requires a directory"),
            ("write_file_if_changed", "write_file_if_changed requires a destination"),
        ):
            with self.subTest(function_call=function_call):
                result = run_bash(
                    f'set -u; source "{COMMON_LIBRARY}"; {function_call}'
                )

                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn(expected_error, result.stderr)

    def test_directory_and_file_helpers_are_idempotent(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            target_directory = Path(directory) / "nested/platform"
            target_file = target_directory / "config.env"
            result = run_bash(
                f'''source "{COMMON_LIBRARY}"
ensure_directory "{target_directory}" 0750
printf 'MODE=private\\n' | write_file_if_changed "{target_file}" 0640
before=$(stat -c %i "{target_file}")
printf 'MODE=private\\n' | write_file_if_changed "{target_file}" 0640
after=$(stat -c %i "{target_file}")
test "$before" = "$after"
test "$(stat -c %a "{target_directory}")" = 750
test "$(stat -c %a "{target_file}")" = 640'''
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(target_file.read_text(encoding="utf-8"), "MODE=private\n")

    def test_write_file_if_changed_preserves_metadata_when_content_is_unchanged(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            target_file = Path(directory) / "config.env"
            target_file.write_text("MODE=private\n", encoding="utf-8")
            target_file.chmod(0o600)
            before = target_file.stat()

            result = run_bash(
                f'''source "{COMMON_LIBRARY}"
printf 'MODE=private\\n' | write_file_if_changed "{target_file}" 0640'''
            )
            after = target_file.stat()

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(after.st_ino, before.st_ino)
            self.assertEqual(after.st_mode, before.st_mode)

    def test_validate_platform_path_rejects_unsafe_base_directories(self) -> None:
        unsafe_paths = (
            "/",
            "/etc",
            "relative/ai-platform",
            "/../etc/ai-platform",
            "/opt/../etc/ai-platform",
        )
        for unsafe_path in unsafe_paths:
            with self.subTest(path=unsafe_path):
                result = run_bash(
                    f'''source "{PLATFORM_PATHS_LIBRARY}"
validate_platform_path AI_PLATFORM_ROOT "{unsafe_path}"'''
                )

                self.assertNotEqual(result.returncode, 0)
                self.assertIn("unsafe platform path", result.stderr)

    def test_validate_platform_paths_accepts_fixed_private_log_directory_despite_inherited_root(self) -> None:
        result = run_bash(
            f'''set -e
source "{PLATFORM_PATHS_LIBRARY}"
validate_platform_paths
test "$AI_PLATFORM_ROOT" = /opt/ai-platform
test "$AI_PLATFORM_ETC_DIR" = /etc/ai-platform
test "$AI_PLATFORM_DATA_DIR" = /var/lib/ai-platform
test "$AI_PLATFORM_CACHE_DIR" = /var/cache/ai-platform
 test "$AI_PLATFORM_LOG_DIR" = /var/lib/ai-platform/logs
test "$AI_PLATFORM_MODELS_DIR" = /var/lib/ai-platform/models
test "$AI_PLATFORM_ARTIFACTS_DIR" = /var/lib/ai-platform/artifacts
test "$AI_PLATFORM_GROUP" = ai-platform''',
            environment={
                "AI_PLATFORM_ROOT": "/etc/sudoers.d/ai-platform",
                "AI_PLATFORM_ETC_DIR": "/tmp/etc/ai-platform",
                "AI_PLATFORM_DATA_DIR": "/tmp/data/ai-platform",
                "AI_PLATFORM_CACHE_DIR": "/tmp/cache/ai-platform",
                "AI_PLATFORM_LOG_DIR": "/tmp/log/ai-platform",
                "AI_PLATFORM_MODELS_DIR": "/tmp/models",
                "AI_PLATFORM_ARTIFACTS_DIR": "/tmp/artifacts",
                "AI_PLATFORM_GROUP": "untrusted-group",
            },
        )

        self.assertEqual(result.returncode, 0, result.stderr)

    def test_directory_phase_dry_run_ignores_inherited_platform_root(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory) / "arbitrary" / "ai-platform"
            result = subprocess.run(
                ["bash", str(DIRECTORY_PHASE), "--dry-run"],
                cwd=REPOSITORY_ROOT,
                env={**os.environ, "AI_PLATFORM_ROOT": str(marker)},
                text=True,
                capture_output=True,
                check=False,
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("/opt/ai-platform", result.stdout)
            self.assertNotIn(str(marker), result.stdout)
            self.assertFalse(marker.exists())

    def test_validate_platform_path_components_rejects_symbolic_links(self) -> None:
        for symlink_location in ("parent", "leaf"):
            with self.subTest(symlink_location=symlink_location), tempfile.TemporaryDirectory() as directory:
                temporary_root = Path(directory)
                platform_root = temporary_root / "opt" / "ai-platform"

                if symlink_location == "parent":
                    target = temporary_root / "real-opt"
                    target.mkdir()
                    platform_root.parent.symlink_to(target, target_is_directory=True)
                else:
                    platform_root.parent.mkdir()
                    target = temporary_root / "real-platform"
                    target.mkdir()
                    platform_root.symlink_to(target, target_is_directory=True)

                result = subprocess.run(
                    [
                        "bash",
                        "-c",
                        f'''source "{PLATFORM_PATHS_LIBRARY}"
validate_platform_path_components AI_PLATFORM_ROOT "{platform_root}"''',
                    ],
                    cwd=REPOSITORY_ROOT,
                    text=True,
                    capture_output=True,
                    check=False,
                )

                self.assertNotEqual(result.returncode, 0)
                self.assertIn("symbolic link", result.stderr)

    def test_every_phase_supports_non_mutating_dry_run(self) -> None:
        for relative_script in PHASE_SCRIPTS:
            with self.subTest(script=relative_script):
                result = subprocess.run(
                    ["bash", str(REPOSITORY_ROOT / relative_script), "--dry-run"],
                    cwd=REPOSITORY_ROOT,
                    text=True,
                    capture_output=True,
                    check=False,
                )

                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("DRY RUN", result.stdout)


if __name__ == "__main__":
    unittest.main()
