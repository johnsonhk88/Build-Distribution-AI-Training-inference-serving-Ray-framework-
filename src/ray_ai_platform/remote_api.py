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
    model_id: str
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
        }

    @app.post("/v1/chat/completions")
    async def chat_completions(
        request: Request,
        _: None = Depends(require_auth),
    ) -> Any:
        payload = await request.json()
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
        for value in (body.model_id, body.dataset_id):
            if any(token in value for token in (";", "|", "`", "$(", "../", "\\")):
                raise HTTPException(status_code=422, detail="invalid identifier")

        job_id = f"job-{uuid.uuid4().hex[:12]}"
        record = {
            "job_id": job_id,
            "status": "queued",
            "request": body.model_dump(),
        }
        _JOBS[job_id] = record
        return {"status": "queued", "job_id": job_id}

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
