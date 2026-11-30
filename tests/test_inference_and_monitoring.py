"""Static checks for selectable Docker inference and private monitoring."""

from __future__ import annotations

from pathlib import Path
import subprocess
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[1]


def read(relative: str) -> str:
    return (REPOSITORY_ROOT / relative).read_text(encoding="utf-8")


class InferenceAndMonitoringTests(unittest.TestCase):
    def test_serve_inference_docker_dry_run_default_vllm(self) -> None:
        result = subprocess.run(
            ["bash", "scripts/serve_inference_docker.sh", "--dry-run"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("DRY RUN", result.stdout)
        self.assertIn("engine=vllm", result.stdout)
        self.assertIn("--profile", result.stdout)
        self.assertIn("vllm", result.stdout)

    def test_serve_inference_docker_dry_run_sglang(self) -> None:
        result = subprocess.run(
            ["bash", "scripts/serve_inference_docker.sh", "--dry-run", "--engine", "sglang"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("engine=sglang", result.stdout)
        self.assertIn("sglang", result.stdout)

    def test_serve_inference_docker_rejects_unknown_engine(self) -> None:
        result = subprocess.run(
            ["bash", "scripts/serve_inference_docker.sh", "--dry-run", "--engine", "foo"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("vllm or sglang", result.stderr)

    def test_inference_compose_is_private_and_selectable(self) -> None:
        content = read("deploy/inference/docker-compose.yml")
        self.assertIn("127.0.0.1:8000:8000", content)
        self.assertIn("vllm/vllm-openai:v0.34.0", content)
        self.assertIn("lmsysorg/sglang:latest", content)
        self.assertIn("profiles: [\"vllm\"]", content)
        self.assertIn("profiles: [\"sglang\"]", content)
        self.assertIn("--enable-metrics", content)
        self.assertIn("--language-model-only", content)
        self.assertIn("name: ai-platform", content)
        self.assertNotIn("0.0.0.0:8000", content)

    def test_inference_units_conflict_and_use_docker_launcher(self) -> None:
        vllm = read("deploy/systemd/ai-platform-vllm.service")
        sglang = read("deploy/systemd/ai-platform-sglang.service")
        self.assertIn("Conflicts=ai-platform-sglang.service", vllm)
        self.assertIn("Conflicts=ai-platform-vllm.service", sglang)
        self.assertIn("INFERENCE_ENGINE=vllm", vllm)
        self.assertIn("INFERENCE_ENGINE=sglang", sglang)
        self.assertIn("serve_inference_docker.sh", vllm)
        self.assertIn("serve_inference_docker.sh", sglang)
        self.assertNotIn("serve_vllm_local.py", vllm)

    def test_monitoring_compose_binds_loopback_and_retains_tsdb(self) -> None:
        content = read("deploy/monitoring/docker-compose.yml")
        self.assertIn("127.0.0.1:9090:9090", content)
        self.assertIn("127.0.0.1:3000:3000", content)
        self.assertIn("127.0.0.1:9400:9400", content)
        self.assertIn("127.0.0.1:9100:9100", content)
        self.assertIn("storage.tsdb.retention.time", content)
        self.assertIn("30d", content)
        self.assertIn("/var/lib/ai-platform/monitoring/prometheus", content)
        self.assertNotIn("\"9090:9090\"", content)

    def test_prometheus_scrapes_both_engines_and_gpu(self) -> None:
        config = read("deploy/monitoring/prometheus/prometheus.yml")
        alerts = read("deploy/monitoring/prometheus/alerts.yml")
        self.assertIn("job_name: vllm", config)
        self.assertIn("job_name: sglang", config)
        self.assertIn("job_name: dcgm", config)
        self.assertIn("vllm:8000", config)
        self.assertIn("sglang:8000", config)
        self.assertIn("InferenceEngineDown", alerts)
        self.assertIn('job=~"vllm|sglang"', alerts)
        self.assertIn("GPUHighTemperature", alerts)

    def test_grafana_dashboards_are_provisioned(self) -> None:
        self.assertTrue(
            (REPOSITORY_ROOT / "deploy/monitoring/grafana/dashboards/vllm-capacity.json").is_file()
        )
        self.assertTrue(
            (REPOSITORY_ROOT / "deploy/monitoring/grafana/dashboards/sglang-capacity.json").is_file()
        )
        datasource = read("deploy/monitoring/grafana/provisioning/datasources/datasource.yml")
        self.assertIn("http://prometheus:9090", datasource)

    def test_phase_19_does_not_pip_install_vllm(self) -> None:
        content = read("setup/main-server/19-download-and-serve-model.sh")
        self.assertNotIn("pip\" install \"vllm", content)
        self.assertNotIn("wheels.vllm.ai/nightly", content)
        self.assertIn("docker pull", content)
        self.assertIn("huggingface_hub>=2.0.0", content)
        self.assertIn("ai-platform-sglang.service", content)

    def test_service_control_lists_sglang_and_monitoring(self) -> None:
        content = read("scripts/service-control.sh")
        self.assertIn("sglang", content)
        self.assertIn("monitoring", content)
        result = subprocess.run(
            ["bash", "scripts/service-control.sh", "--help"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("sglang", result.stdout)
        self.assertIn("monitoring", result.stdout)

    def test_native_vllm_launcher_removed(self) -> None:
        self.assertFalse((REPOSITORY_ROOT / "scripts/serve_vllm_local.py").exists())


if __name__ == "__main__":
    unittest.main()
