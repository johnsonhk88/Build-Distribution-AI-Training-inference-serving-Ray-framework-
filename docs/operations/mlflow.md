# MLflow tracking and evaluation

Optional **MLflow** server for experiment tracking, evaluation history, artifacts, and (later) model registry metadata. It does **not** replace Prometheus/Grafana: those remain the live serving metrics stack.

The server and evaluation path are implemented now. The Ray/TRL training executor is still a stub, so training jobs do not create MLflow runs yet.

```text
training / evaluation script
        │  MLflow Tracking API
        ▼
MLflow :5000 ── SQLite metadata (PVC or /var/lib/ai-platform/mlflow)
        └───── RustFS s3://mlflow artifacts (proxied uploads)
```

## What it is used for

| Use | How |
| --- | --- |
| Training runs (future trainer) | Log params, metrics, adapter/checkpoint artifacts, dataset/model IDs |
| Evaluation (implemented) | `scripts/evaluate_model.py` logs latency, throughput, errors, quality metrics |
| Run comparison | MLflow UI: experiments, runs, metrics, artifacts |
| Model registry (later) | `mlflow.register_model` from the trainer/promotion flow |
| Reproducibility | Profile ID, git commit, engine, context length, endpoint |

Live GPU/serving metrics stay in Prometheus/Grafana. MLflow has no built-in auth and no alerting.

## Host install

```bash
sudo ./setup/main-server/21-install-mlflow.sh
```

This:

- Builds `ai-platform-mlflow:local` (official image + `boto3`)
- Creates `/etc/ai-platform/mlflow.env`
- Ensures the RustFS `mlflow` bucket
- Starts `host-stack.sh up mlflow`
- Installs the matching `mlflow` client into `/opt/ai-platform/venv`

URL: http://127.0.0.1:5000 (loopback only).

```bash
curl -fsS http://127.0.0.1:5000/health
./scripts/host-stack.sh status mlflow
./scripts/host-stack.sh logs mlflow
sudo ./scripts/host-stack.sh down mlflow
```

## Kubernetes install

```bash
sudo ./setup/kubernetes/37-deploy-mlflow.sh
./scripts/k8s-control.sh port-forward mlflow
curl -fsS http://127.0.0.1:5000/health
```

Objects:

| Object | Notes |
| --- | --- |
| Deployment `mlflow` | 1 replica, `Recreate`, ClusterIP `:5000` |
| PVC `mlflow-data` | 10 GiB SQLite backend |
| Service `mlflow` | ClusterIP only; no NodePort/LoadBalancer |
| RustFS bucket | `s3://mlflow` |

No public ingress is created. Use `kubectl port-forward` or SSH. Do not tunnel `:5000`.

## Verify tracking and artifacts

```bash
# host venv client after phase 21
/opt/ai-platform/venv/bin/python scripts/mlflow_smoke_test.py
```

For a K8s-only host without the platform venv:

```bash
python3 -m venv .venv-mlflow
. .venv-mlflow/bin/activate
pip install "mlflow==3.17.2"
```

The smoke run logs one metric and a small artifact. If it fails, check RustFS credentials and the `mlflow` bucket; artifact upload is the usual failure point.

## Evaluate the running model

```bash
/opt/ai-platform/venv/bin/python scripts/evaluate_model.py \
  --profile main \
  --endpoint http://127.0.0.1:8000 \
  --dataset examples/eval/smoke.jsonl
```

Dataset rows are JSONL:

```json
{"id":"greeting","messages":[{"role":"user","content":"Say hello."}],"expected":"hello"}
```

The script logs:

- params: model ID, profile, engine, endpoint, dataset, max tokens, git commit
- metrics: requests, errors, error rate, mean/p50/p95 latency, completion tokens, tokens/s
- quality metrics when `expected` is present: exact match, contains match
- artifacts: `predictions.jsonl`, `summary.json`

Use `--no-mlflow` to print metrics without contacting the server.

## Client configuration

```bash
export MLFLOW_TRACKING_URI=http://127.0.0.1:5000
# in-cluster: http://mlflow:5000
```

The API reports `mlflow_tracking_uri` in `/health`; training responses include `mlflow_experiment`. Training execution is still not implemented, so no run is created for queued jobs yet.

Kubernetes: the API uses the in-cluster URI `http://mlflow:5000`. Phase 35 defaults to it and replaces host-loopback values; override with `MLFLOW_TRACKING_URI_K8S`. From the host, use `kubectl port-forward svc/mlflow 5000:5000`.

Host and Kubernetes use separate stores: host SQLite is under `/var/lib/ai-platform/mlflow`; K8s SQLite is on PVC `mlflow-data`. Runs do not automatically appear in both. Clients log artifacts through MLflow, so they do not need RustFS S3 credentials.

## Permissions and security

- Host: bind `127.0.0.1`; MLflow container runs as uid/gid `1000`.
- Kubernetes: ClusterIP only; PVC and RustFS credentials via `rustfs-credentials`.
- MLflow OSS has **no authentication**. Do not expose it through ngrok/Cloudflare. If remote access is needed, put an authenticating reverse proxy in front or use SSH port-forward.
- RustFS S3 stays private/LAN; MLflow uses server-side artifact proxying so clients do not need S3 keys.

## Data and backup

| Data | Location |
| --- | --- |
| Runs, params, metrics, registry metadata | SQLite file on `/var/lib/ai-platform/mlflow` or PVC `mlflow-data` |
| Artifacts | RustFS `s3://mlflow` |

Back up both. SQLite is fine for one replica; do not scale MLflow horizontally without moving the backend to PostgreSQL.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `/health` fails | `host-stack.sh logs mlflow` or `k8s-control.sh logs mlflow`; check image import |
| Artifact upload fails | Verify `s3://mlflow`, `RUSTFS_ENDPOINT`, and credentials; check RustFS health |
| UI reachable remotely | It should not be; bind is loopback/ClusterIP |
| `mlflow` Python import fails | `sudo /opt/ai-platform/venv/bin/pip install "mlflow==<MLFLOW_VERSION>"` |
| SQLite locked / two pods | Keep one replica and `Recreate`; use Postgres for HA |
| Old runs missing | Check you are using the same backend store/PVC; SQLite is not shared between host and k8s |
