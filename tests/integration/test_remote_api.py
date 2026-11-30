"""HTTP-level tests for the control API foundation."""

from __future__ import annotations

import unittest

from ray_ai_platform.remote_api import create_app
from ray_ai_platform.settings import Settings


class RemoteApiTests(unittest.TestCase):
    def setUp(self) -> None:
        self.settings = Settings(
            remote_api_key="test-remote-key",
            inference_upstream="http://127.0.0.1:8000",
            host="127.0.0.1",
            port=0,
            model_id="unsloth/Qwen3.5-9B",
            model_profile="main",
            served_model_name="unsloth/Qwen3.5-9B",
            mlflow_tracking_uri="http://127.0.0.1:5000",
        )
        self.app = create_app(self.settings)
        self.client = self.app.test_client()

    def test_health_is_public(self) -> None:
        response = self.client.get("/health")
        self.assertEqual(response.status_code, 200)
        payload = response.json()
        self.assertEqual(payload["status"], "ok")
        self.assertEqual(payload["model_id"], "unsloth/Qwen3.5-9B")
        self.assertEqual(payload["model_profile"], "main")
        self.assertEqual(payload["training_runner"], "not_implemented")
        self.assertEqual(payload["mlflow_tracking_uri"], "http://127.0.0.1:5000")

    def test_chat_requires_auth(self) -> None:
        response = self.client.post(
            "/v1/chat/completions",
            json={"model": "unsloth/Qwen3.5-9B", "messages": [{"role": "user", "content": "hi"}]},
        )
        self.assertEqual(response.status_code, 401)

    def test_chat_with_valid_auth_is_proxied_or_unavailable(self) -> None:
        response = self.client.post(
            "/v1/chat/completions",
            headers={"Authorization": "Bearer test-remote-key"},
            json={"model": "unsloth/Qwen3.5-9B", "messages": [{"role": "user", "content": "hi"}]},
        )
        self.assertIn(response.status_code, {200, 502, 503})

    def test_training_job_requires_auth_and_schema(self) -> None:
        unauthorized = self.client.post("/v1/training-jobs", json={})
        self.assertEqual(unauthorized.status_code, 401)

        authorized = self.client.post(
            "/v1/training-jobs",
            headers={"Authorization": "Bearer test-remote-key"},
            json={
                "model_id": "unsloth/Qwen3.5-9B",
                "dataset_id": "demo-dataset",
                "learning_rate": 0.0002,
                "num_epochs": 1,
                "batch_size": 1,
                "max_seq_length": 512,
                "num_gpus": 1,
            },
        )
        self.assertEqual(authorized.status_code, 202)
        payload = authorized.json()
        self.assertEqual(payload["status"], "queued")
        self.assertIn("job_id", payload)
        self.assertEqual(payload["model_id"], "unsloth/Qwen3.5-9B")
        self.assertEqual(payload["mlflow_experiment"], "ai-platform-training")
        self.assertEqual(payload["training_runner"], "not_implemented")

    def test_training_job_accepts_model_profile(self) -> None:
        response = self.client.post(
            "/v1/training-jobs",
            headers={"Authorization": "Bearer test-remote-key"},
            json={
                "profile_id": "laptop",
                "dataset_id": "demo-dataset",
                "learning_rate": 0.0002,
                "num_epochs": 1,
                "batch_size": 1,
                "max_seq_length": 512,
                "num_gpus": 1,
            },
        )
        self.assertEqual(response.status_code, 202)
        payload = response.json()
        self.assertEqual(payload["model_profile"], "laptop")
        self.assertEqual(payload["model_id"], "cyankiwi/Qwen3.5-2B-AWQ-4bit")


if __name__ == "__main__":
    unittest.main()
