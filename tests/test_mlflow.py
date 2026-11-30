"""Static and dry-run checks for MLflow tracking."""

from __future__ import annotations

from pathlib import Path
import subprocess
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[1]


def read(relative: str) -> str:
    return (REPOSITORY_ROOT / relative).read_text(encoding="utf-8")


class MlflowTests(unittest.TestCase):
    def test_host_compose_is_private_and_uses_rustfs(self) -> None:
        content = read("deploy/mlflow/docker-compose.yml")
        self.assertIn("127.0.0.1:${MLFLOW_PORT:-5000}:5000", content)
        self.assertIn("sqlite:////mlflow/mlflow.db", content)
        self.assertIn("s3://${MLFLOW_ARTIFACT_BUCKET:-mlflow}", content)
        self.assertIn("--serve-artifacts", content)
        self.assertIn("MLFLOW_S3_ENDPOINT_URL", content)
        self.assertIn("RUSTFS_ACCESS_KEY", content)
        self.assertIn("ai-platform", content)
        self.assertNotIn('"0.0.0.0:5000:5000"', content)

    def test_mlflow_image_has_boto3(self) -> None:
        content = read("deploy/mlflow/Dockerfile")
        self.assertIn("ARG MLFLOW_VERSION", content)
        self.assertIn("boto3", content)
        self.assertIn("ghcr.io/mlflow/mlflow", content)

    def test_k8s_mlflow_is_cluster_ip_and_persistent(self) -> None:
        deployment = read("deploy/k8s/mlflow/deployment.yaml")
        service = read("deploy/k8s/mlflow/service.yaml")
        pvc = read("deploy/k8s/mlflow/pvc.yaml")
        self.assertIn("sqlite:////mlflow/mlflow.db", deployment)
        self.assertIn("s3://mlflow", deployment)
        self.assertIn("rustfs-credentials", deployment)
        self.assertIn("/health", deployment)
        self.assertIn("claimName: mlflow-data", deployment)
        self.assertNotIn("hostPort", deployment)
        self.assertNotIn("NodePort", service)
        self.assertNotIn("LoadBalancer", service)
        self.assertIn("ReadWriteOnce", pvc)
        self.assertIn("microk8s-hostpath", pvc)

    def test_bucket_lists_include_mlflow(self) -> None:
        self.assertIn("mlflow", read("scripts/ensure_s3_buckets.py"))
        self.assertIn("mlflow", read("deploy/k8s/rustfs/bucket-job.yaml"))

    def test_host_stack_lists_mlflow(self) -> None:
        result = subprocess.run(
            ["bash", "scripts/host-stack.sh", "--help"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("mlflow", result.stdout)

    def test_mlflow_installers_dry_run(self) -> None:
        scripts = (
            "setup/main-server/21-install-mlflow.sh",
            "setup/kubernetes/37-deploy-mlflow.sh",
        )
        for relative in scripts:
            path = REPOSITORY_ROOT / relative
            with self.subTest(script=relative):
                self.assertTrue(path.is_file())
                self.assertTrue(path.stat().st_mode & 0o111)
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
                self.assertEqual(dry.returncode, 0, dry.stderr + dry.stdout)
                self.assertIn("DRY RUN", dry.stdout)

    def test_k8s_control_supports_mlflow(self) -> None:
        content = read("scripts/k8s-control.sh")
        self.assertIn("mlflow", content)
        self.assertIn("port-forward svc/mlflow 5000:5000", content)


if __name__ == "__main__":
    unittest.main()
