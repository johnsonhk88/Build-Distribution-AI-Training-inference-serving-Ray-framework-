#!/usr/bin/env python3
"""Evaluate a model through the inference endpoint and log the run to MLflow."""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path

import httpx

_REPO_SRC = Path(__file__).resolve().parents[1] / "src"
if _REPO_SRC.is_dir() and str(_REPO_SRC) not in sys.path:
    sys.path.insert(0, str(_REPO_SRC))

from ray_ai_platform.evaluation import (  # noqa: E402
    EvalResult,
    build_chat_payload,
    load_jsonl,
    summarize,
)
from ray_ai_platform.model_config import ModelConfigError, resolve_profile  # noqa: E402


def _git_commit() -> str:
    try:
        result = subprocess.run(
            ["git", "rev-parse", "--short", "HEAD"],
            cwd=Path(__file__).resolve().parents[1],
            text=True,
            capture_output=True,
            check=False,
        )
    except OSError:
        return ""
    return result.stdout.strip() if result.returncode == 0 else ""


def _content_from_response(payload: dict) -> str:
    choices = payload.get("choices") or []
    if not choices:
        return ""
    message = choices[0].get("message") or {}
    content = message.get("content")
    if isinstance(content, str):
        return content
    if content is None:
        return ""
    return json.dumps(content, ensure_ascii=False)


def run_eval(
    *,
    items: list[dict],
    endpoint: str,
    model: str,
    max_tokens: int,
    timeout: float,
) -> list[EvalResult]:
    results: list[EvalResult] = []
    url = endpoint.rstrip("/") + "/v1/chat/completions"
    with httpx.Client(timeout=timeout) as client:
        for index, item in enumerate(items, 1):
            item_id = str(item.get("id") or f"item-{index}")
            expected = str(item.get("expected") or item.get("answer") or "")
            payload = build_chat_payload(item, model=model, max_tokens=max_tokens)
            started = time.perf_counter()
            try:
                response = client.post(url, json=payload)
                latency_ms = (time.perf_counter() - started) * 1000
                if response.status_code >= 400:
                    results.append(
                        EvalResult(
                            item_id=item_id,
                            latency_ms=latency_ms,
                            output="",
                            expected=expected,
                            error=f"HTTP {response.status_code}: {response.text[:500]}",
                        )
                    )
                    continue
                body = response.json()
                usage = body.get("usage") or {}
                results.append(
                    EvalResult(
                        item_id=item_id,
                        latency_ms=latency_ms,
                        output=_content_from_response(body),
                        expected=expected,
                        prompt_tokens=int(usage.get("prompt_tokens") or 0),
                        completion_tokens=int(usage.get("completion_tokens") or 0),
                    )
                )
            except (httpx.HTTPError, ValueError) as exc:
                results.append(
                    EvalResult(
                        item_id=item_id,
                        latency_ms=(time.perf_counter() - started) * 1000,
                        output="",
                        expected=expected,
                        error=str(exc),
                    )
                )
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", help="model profile")
    parser.add_argument("--model-id", help="override served model name")
    parser.add_argument("--endpoint", default=os.environ.get("INFERENCE_ENDPOINT", "http://127.0.0.1:8000"))
    parser.add_argument("--dataset", help="JSONL prompts (messages + optional expected)")
    parser.add_argument("--max-samples", type=int)
    parser.add_argument("--max-tokens", type=int, default=128)
    parser.add_argument("--timeout", type=float, default=120.0)
    parser.add_argument("--tracking-uri", default=os.environ.get("MLFLOW_TRACKING_URI", "http://127.0.0.1:5000"))
    parser.add_argument("--experiment")
    parser.add_argument("--run-name")
    parser.add_argument("--output", help="directory for predictions.jsonl and summary.json")
    parser.add_argument("--no-mlflow", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    try:
        resolved = resolve_profile(
            profile_id=args.profile,
            overrides={"model_id": args.model_id},
            ignore_env_model_id=bool(args.profile and not args.model_id),
            ignore_env_model_path=bool(args.profile),
        )
    except ModelConfigError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    dataset = args.dataset or resolved.profile.evaluation.dataset
    if not dataset:
        print("ERROR: --dataset is required (or set evaluation.dataset in the profile)", file=sys.stderr)
        return 2
    if dataset.startswith("s3://"):
        print(
            "ERROR: S3 datasets are not downloaded automatically yet; copy the JSONL locally first",
            file=sys.stderr,
        )
        return 2
    try:
        items = load_jsonl(dataset)
    except (OSError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    if args.max_samples is not None:
        items = items[: args.max_samples]

    model = resolved.served_model_name
    experiment = args.experiment or resolved.profile.training.mlflow_experiment
    run_name = args.run_name or f"eval-{resolved.profile.profile_id}-{datetime.now(timezone.utc):%Y%m%dT%H%M%SZ}"
    print(f"Profile:    {resolved.profile.profile_id}")
    print(f"Model:      {model}")
    print(f"Endpoint:   {args.endpoint}")
    print(f"Dataset:    {dataset} ({len(items)} items)")
    print(f"Experiment: {experiment}")
    print(f"Run:        {run_name}")

    if args.dry_run:
        return 0

    results = run_eval(
        items=items,
        endpoint=args.endpoint,
        model=model,
        max_tokens=args.max_tokens,
        timeout=args.timeout,
    )
    metrics = summarize(results)
    print(json.dumps(metrics, indent=2))

    output_dir = Path(args.output).expanduser() if args.output else None
    cleanup = None
    if output_dir is None:
        cleanup = tempfile.TemporaryDirectory(prefix="ai-platform-eval-")
        output_dir = Path(cleanup.name)
    output_dir.mkdir(parents=True, exist_ok=True)
    predictions_path = output_dir / "predictions.jsonl"
    with predictions_path.open("w", encoding="utf-8") as handle:
        for result in results:
            handle.write(json.dumps(result.__dict__, ensure_ascii=False) + "\n")
    summary_path = output_dir / "summary.json"
    summary_path.write_text(json.dumps(metrics, indent=2) + "\n", encoding="utf-8")

    if not args.no_mlflow:
        try:
            import mlflow
        except ImportError:
            print("ERROR: mlflow is not installed; use --no-mlflow or install the mlflow extra", file=sys.stderr)
            return 1
        mlflow.set_tracking_uri(args.tracking_uri)
        mlflow.set_experiment(experiment)
        with mlflow.start_run(run_name=run_name):
            mlflow.log_params(
                {
                    "model_id": resolved.profile.model_id,
                    "model_profile": resolved.profile.profile_id,
                    "engine": resolved.engine,
                    "endpoint": args.endpoint,
                    "dataset": str(dataset),
                    "max_tokens": args.max_tokens,
                    "items": len(items),
                    "git_commit": _git_commit(),
                }
            )
            mlflow.log_metrics({key: float(value) for key, value in metrics.items()})
            mlflow.log_artifact(str(predictions_path))
            mlflow.log_artifact(str(summary_path))
            print(f"MLflow run logged: {mlflow.active_run().info.run_id}")
    if cleanup is not None:
        cleanup.cleanup()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
