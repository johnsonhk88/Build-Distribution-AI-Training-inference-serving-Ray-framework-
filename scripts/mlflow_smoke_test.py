#!/usr/bin/env python3
"""Log a small MLflow run to verify tracking and artifact upload."""

from __future__ import annotations

import argparse
import os
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--tracking-uri",
        default=os.environ.get("MLFLOW_TRACKING_URI", "http://127.0.0.1:5000"),
    )
    parser.add_argument("--experiment", default="ai-platform-smoke")
    parser.add_argument("--run-name")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    run_name = args.run_name or f"smoke-{datetime.now(timezone.utc):%Y%m%dT%H%M%SZ}"
    print(f"Tracking URI: {args.tracking_uri}")
    print(f"Experiment:   {args.experiment}")
    print(f"Run:          {run_name}")
    if args.dry_run:
        return 0

    try:
        import mlflow
    except ImportError:
        print("ERROR: mlflow is required (pip install mlflow)", file=sys.stderr)
        return 1

    mlflow.set_tracking_uri(args.tracking_uri)
    mlflow.set_experiment(args.experiment)
    with mlflow.start_run(run_name=run_name):
        mlflow.log_params({"smoke": "true", "source": "scripts/mlflow_smoke_test.py"})
        mlflow.log_metric("smoke_metric", 1.0)
        with tempfile.TemporaryDirectory(prefix="ai-platform-mlflow-") as tmp:
            artifact = Path(tmp) / "smoke.txt"
            artifact.write_text("MLflow artifact upload works.\n", encoding="utf-8")
            mlflow.log_artifact(str(artifact))
        run_id = mlflow.active_run().info.run_id
        print(f"MLflow smoke run logged: {run_id}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
