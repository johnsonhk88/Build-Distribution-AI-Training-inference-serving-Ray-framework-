"""Static checks for MicroK8s / KubeRay manifests and installers."""

from __future__ import annotations

from pathlib import Path
import subprocess
import unittest

REPOSITORY_ROOT = Path(__file__).resolve().parents[1]


def read(relative: str) -> str:
    return (REPOSITORY_ROOT / relative).read_text(encoding="utf-8")


class KubernetesManifestTests(unittest.TestCase):
    def test_inference_requests_one_gpu_and_readonly_model(self) -> None:
        content = read("deploy/k8s/inference/base/deployment.yaml")
        self.assertIn("nvidia.com/gpu", content)
        self.assertIn('nvidia.com/gpu: "1"', content)
        self.assertIn("readOnly: true", content)
        self.assertIn("path: /var/lib/ai-platform/models", content)
        self.assertIn("mountPath: /models", content)
        self.assertIn("name: inference-model", content)
        self.assertIn("name: inference-launch", content)
        self.assertIn("/opt/launch/launch.py", content)
        self.assertNotIn("unsloth/Qwen3.5-9B", content)
        self.assertNotIn("hostNetwork: true", content)
        self.assertNotIn("privileged: true", content)

    def test_overlays_select_engine(self) -> None:
        vllm = read("deploy/k8s/inference/overlays/vllm/kustomization.yaml")
        sglang = read("deploy/k8s/inference/overlays/sglang/kustomization.yaml")
        self.assertIn("vllm/vllm-openai:v0.34.0", vllm)
        self.assertIn("lmsysorg/sglang:latest", sglang)
        self.assertIn("INFERENCE_ENGINE", sglang)
        self.assertIn("value: sglang", sglang)
        self.assertNotIn("unsloth/Qwen3.5-9B", sglang)

    def test_api_listens_in_cluster_and_uses_secret(self) -> None:
        content = read("deploy/k8s/api/deployment.yaml")
        self.assertIn("secretKeyRef", content)
        self.assertIn("api-credentials", content)
        self.assertIn("http://inference:8000", content)
        self.assertIn("name: api-model", content)
        self.assertNotIn("value: vllm", content)
        self.assertNotIn("REMOTE_API_KEY: ", content.split("secretKeyRef")[0][-80:])

    def test_rustfs_not_privileged(self) -> None:
        content = read("deploy/k8s/rustfs/statefulset.yaml")
        self.assertIn("runAsUser: 10001", content)
        self.assertIn("hostPort: 9000", content)
        self.assertIn("/health", content)
        self.assertNotIn("privileged: true", content)

    def test_raycluster_is_cpu_only(self) -> None:
        content = read("deploy/k8s/ray/raycluster.yaml")
        self.assertIn("num-gpus: \"0\"", content)
        self.assertNotIn("nvidia.com/gpu", content)

    def test_no_committed_secret_values(self) -> None:
        for path in (REPOSITORY_ROOT / "deploy/k8s").rglob("*"):
            if path.is_file() and path.suffix in {".yaml", ".yml"}:
                text = path.read_text(encoding="utf-8")
                self.assertNotRegex(text, r"REMOTE_API_KEY:\s+\S+")
                self.assertNotIn("sk-", text)

    def test_k8s_installers_dry_run(self) -> None:
        scripts = [
            "setup/kubernetes/30-preflight-k8s.sh",
            "setup/kubernetes/31-install-kuberay.sh",
            "setup/kubernetes/32-deploy-rustfs.sh",
            "setup/kubernetes/33-build-api-image.sh",
            "setup/kubernetes/34-deploy-inference.sh",
            "setup/kubernetes/35-deploy-api.sh",
            "setup/kubernetes/36-verify-k8s.sh",
            "setup/kubernetes/37-deploy-mlflow.sh",
        ]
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

    def test_k8s_control_help(self) -> None:
        result = subprocess.run(
            ["bash", "scripts/k8s-control.sh", "--help"],
            cwd=REPOSITORY_ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("engine", result.stdout)
        self.assertIn("port-forward", result.stdout)


if __name__ == "__main__":
    unittest.main()
