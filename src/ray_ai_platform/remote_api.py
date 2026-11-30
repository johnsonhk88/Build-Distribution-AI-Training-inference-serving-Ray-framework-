from __future__ import annotations

import uuid
from typing import Any

import httpx
from fastapi import Depends, FastAPI, Header, HTTPException, Request
from fastapi.testclient import TestClient
from pydantic import BaseModel, Field

from ray_ai_platform.auth import AuthError, require_remote_api_key
from ray_ai_platform.settings import Settings

# In-memory queue for the first foundation version.
_JOBS: dict[str, dict[str, Any]] = {}


class TrainingJobRequest(BaseModel):
    model_id: str = ""
    profile_id: str | None = None
    dataset_id: str
    learning_rate: float = Field(gt=0, le=1)
    num_epochs: int = Field(ge=1, le=100)
    batch_size: int = Field(ge=1, le=1024)
    max_seq_length: int = Field(ge=32, le=8192)
    num_gpus: int = Field(ge=1, le=2)
    lora_r: int = Field(default=8, ge=1, le=256)
    lora_alpha: int = Field(default=16, ge=1, le=512)


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or Settings()
    app = FastAPI(title="Ray AI Platform Control API", version="0.1.0")
    app.state.settings = settings

    def require_auth(authorization: str | None = Header(default=None)) -> None:
        try:
            require_remote_api_key(authorization, settings.remote_api_key)
        except AuthError as exc:
            raise HTTPException(status_code=exc.status_code, detail=exc.message) from exc

    @app.get("/health")
    def health() -> dict[str, str]:
        return {
            "status": "ok",
            "inference_engine": settings.inference_engine,
            "model_id": settings.model_id,
            "model_profile": settings.model_profile,
            "served_model_name": settings.served_model_name,
            "mlflow_tracking_uri": settings.mlflow_tracking_uri,
            "training_runner": "not_implemented",
        }

    @app.get("/v1/models")
    async def list_models(_: None = Depends(require_auth)) -> Any:
        upstream = settings.inference_upstream.rstrip("/") + "/v1/models"
        try:
            async with httpx.AsyncClient(timeout=30.0) as client:
                response = await client.get(upstream)
        except httpx.HTTPError as exc:
            raise HTTPException(status_code=503, detail=f"inference upstream unavailable: {exc}") from exc
        if response.status_code >= 400:
            raise HTTPException(status_code=response.status_code, detail=response.text)
        return response.json()

    @app.get("/v1/model-profiles")
    def list_model_profiles(_: None = Depends(require_auth)) -> dict[str, Any]:
        try:
            from ray_ai_platform.model_config import load_registry

            registry = load_registry()
            profiles = [
                {
                    "profile_id": profile.profile_id,
                    "model_id": profile.model_id,
                    "node_role": profile.node_role,
                    "engine": profile.engine,
                    "text_only": profile.text_only,
                    "max_model_len": profile.max_model_len,
                    "minimum_free_vram_gib": profile.minimum_free_vram_gib,
                    "mlflow_experiment": profile.training.mlflow_experiment,
                }
                for profile in registry.profiles.values()
            ]
            return {"default_profile": registry.default_profile, "profiles": profiles}
        except Exception:
            # The API remains usable when the registry is not mounted.
            return {
                "default_profile": settings.model_profile,
                "profiles": [
                    {
                        "profile_id": settings.model_profile,
                        "model_id": settings.model_id,
                        "engine": settings.inference_engine,
                    }
                ],
            }

    @app.post("/v1/chat/completions")
    async def chat_completions(
        request: Request,
        _: None = Depends(require_auth),
    ) -> Any:
        payload = await request.json()
        if not isinstance(payload, dict):
            raise HTTPException(status_code=422, detail="request body must be a JSON object")
        requested_model = payload.get("model")
        if requested_model in (None, "", "default", "auto"):
            configured_model = settings.served_model_name or settings.model_id
            if configured_model:
                payload["model"] = configured_model
        upstream = settings.inference_upstream.rstrip("/") + "/v1/chat/completions"
        try:
            async with httpx.AsyncClient(timeout=120.0) as client:
                response = await client.post(upstream, json=payload)
        except httpx.HTTPError as exc:
            raise HTTPException(status_code=503, detail=f"inference upstream unavailable: {exc}") from exc

        if response.status_code >= 500:
            raise HTTPException(status_code=502, detail="inference upstream error")
        if response.status_code >= 400:
            raise HTTPException(status_code=response.status_code, detail=response.text)
        return response.json()

    @app.post("/v1/datasets/uploads", status_code=202)
    async def upload_dataset(_: None = Depends(require_auth)) -> dict[str, str]:
        dataset_id = f"upload-{uuid.uuid4().hex[:12]}"
        return {"status": "accepted", "dataset_id": dataset_id}

    @app.post("/v1/datasets/huggingface", status_code=202)
    async def register_hf_dataset(
        request: Request,
        _: None = Depends(require_auth),
    ) -> dict[str, str]:
        body = await request.json()
        repo = body.get("dataset_repo")
        if not repo or not isinstance(repo, str):
            raise HTTPException(status_code=422, detail="dataset_repo is required")
        dataset_id = f"hf-{uuid.uuid4().hex[:12]}"
        return {"status": "accepted", "dataset_id": dataset_id, "dataset_repo": repo}

    @app.post("/v1/training-jobs", status_code=202)
    def create_training_job(
        body: TrainingJobRequest,
        _: None = Depends(require_auth),
    ) -> dict[str, Any]:
        # Reject obvious path/command injection attempts in free-form fields.
        for value in (body.model_id, body.dataset_id, body.profile_id or ""):
            if any(token in value for token in (";", "|", "`", "$(", "../", "\\")):
                raise HTTPException(status_code=422, detail="invalid identifier")

        try:
            from ray_ai_platform.model_config import ModelConfigError, resolve_profile

            resolved = resolve_profile(
                profile_id=body.profile_id,
                overrides={
                    "model_id": body.model_id
                    or (None if body.profile_id else settings.model_id or None)
                },
                ignore_env_model_id=bool(body.profile_id and not body.model_id),
                ignore_env_model_path=bool(body.profile_id),
            )
            model_id = resolved.profile.model_id
            model_profile = resolved.profile.profile_id
            experiment = resolved.profile.training.mlflow_experiment
            training = {
                "method": resolved.profile.training.method,
                "lora_r": resolved.profile.training.lora_r,
                "lora_alpha": resolved.profile.training.lora_alpha,
                "max_seq_length": resolved.profile.training.max_seq_length,
                "target_modules": resolved.profile.training.target_modules,
            }
        except ImportError:
            model_id = body.model_id or settings.model_id
            model_profile = settings.model_profile
            experiment = "ai-platform-training"
            training = {"method": "lora"}
        except ModelConfigError as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc

        if not model_id:
            raise HTTPException(status_code=422, detail="model_id or profile_id is required")

        job_id = f"job-{uuid.uuid4().hex[:12]}"
        record = {
            "job_id": job_id,
            "status": "queued",
            "training_runner": "not_implemented",
            "model_id": model_id,
            "model_profile": model_profile,
            "mlflow_experiment": experiment,
            "training": training,
            "request": body.model_dump(),
        }
        _JOBS[job_id] = record
        return {
            "status": "queued",
            "job_id": job_id,
            "model_id": model_id,
            "model_profile": model_profile,
            "mlflow_experiment": experiment,
            "training_runner": "not_implemented",
        }

    @app.get("/v1/training-jobs/{job_id}")
    def get_training_job(job_id: str, _: None = Depends(require_auth)) -> dict[str, Any]:
        job = _JOBS.get(job_id)
        if job is None:
            raise HTTPException(status_code=404, detail="job not found")
        return job

    @app.post("/v1/training-jobs/{job_id}/cancel", status_code=202)
    def cancel_training_job(job_id: str, _: None = Depends(require_auth)) -> dict[str, str]:
        job = _JOBS.get(job_id)
        if job is None:
            raise HTTPException(status_code=404, detail="job not found")
        job["status"] = "cancelled"
        return {"status": "cancelled", "job_id": job_id}

    @app.post("/v1/releases/{run_id}/promote", status_code=202)
    def promote_release(run_id: str, _: None = Depends(require_auth)) -> dict[str, str]:
        if any(token in run_id for token in (";", "|", "`", "../")):
            raise HTTPException(status_code=422, detail="invalid run_id")
        return {"status": "accepted", "run_id": run_id}

    # Expose a tiny test client helper without importing starlette TestClient in callers.
    app.test_client = lambda: TestClient(app)  # type: ignore[method-assign]
    return app


def main() -> None:
    import uvicorn

    settings = Settings()
    app = create_app(settings)
    uvicorn.run(app, host=settings.host, port=settings.port, log_level="info")


if __name__ == "__main__":
    main()
