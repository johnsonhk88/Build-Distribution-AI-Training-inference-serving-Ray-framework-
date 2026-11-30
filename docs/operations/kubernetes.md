# Kubernetes operations (MicroK8s, primary path)

Single-node **MicroK8s** on the main server. GPU Operator must already expose `nvidia.com/gpu=1`. Direct install (`scripts/host-stack.sh`) is the fallback; preflight **stops** it so the GPU and port 9000 are free.

K8s **tunnels** and **kube-prometheus-stack** are not implemented. GPU Operator already runs DCGM in `gpu-operator-resources`. Host monitoring compose does **not** scrape cluster pods. MLflow is optional and separate from Prometheus.

## What gets deployed

| Component | Object | Notes |
| --- | --- | --- |
| Namespace | `ai-platform` | Workloads |
| KubeRay | Helm release in `ray-system` | Operator **1.7.0** |
| RayCluster | `ai-platform-ray` | **CPU-only** (`num-gpus: 0`) |
| RustFS | StatefulSet + Service + PVC | S3 **hostPort 9000**; console ClusterIP 9001; buckets include `mlflow` |
| Inference | Deployment + Service | `nvidia.com/gpu: 1`; models root hostPath **read-only** |
| Inference config | ConfigMaps `inference-model`, `inference-launch` | Profile values + shared launcher |
| API | Deployment + Service | ClusterIP `:8088`, `INFERENCE_UPSTREAM=http://inference:8000` |
| API config | ConfigMap `api-model` | Model/profile/engine/MLflow metadata |
| MLflow (optional) | Deployment + Service + PVC | SQLite metadata, RustFS `s3://mlflow` artifacts |

Overlays: `deploy/k8s/inference/overlays/vllm` and `.../sglang` (one at a time).

## Prerequisites

- MicroK8s running (`microk8s status --wait-ready`)
- Addons: `dns`, `hostpath-storage`, `gpu` / `nvidia`
- Model weights under `/var/lib/ai-platform/models` (hostPath root)
- Docker, to build/import `ai-platform-api:local` and `ai-platform-mlflow:local`
- Optional: `/etc/ai-platform/main-server.env` and `rustfs.env` (imported as Secrets)
- PyYAML in the platform venv (installed by phases 15/19) or system Python

```bash
microk8s kubectl get node -o jsonpath='{.items[0].status.allocatable.nvidia\.com/gpu}{"\n"}'
# expect: 1
```

### Model selection

The registry is `configs/model-profiles.yaml`; the live copy is `/etc/ai-platform/model-profiles.yaml`. Inference mounts the **models root**, so any model under it can be served without editing YAML paths.

```bash
./scripts/modelctl.sh list
./scripts/modelctl.sh show main

# first time (creates venv/deps, no inference):
sudo ./setup/main-server/19-download-and-serve-model.sh --download-only --profile main

# after phase 15/19:
sudo ./scripts/modelctl.sh download --profile main
# or any Hugging Face chat model:
sudo ./scripts/modelctl.sh download --model-id mistralai/Mistral-7B-Instruct-v0.3
```

`--model-id` uses the `generic` profile. Add a dedicated profile when you need model-specific parsers or chat-template flags via `extra_args`.

## Install order

```bash
sudo ./setup/kubernetes/30-preflight-k8s.sh
sudo ./setup/kubernetes/31-install-kuberay.sh
sudo ./setup/kubernetes/32-deploy-rustfs.sh
sudo ./setup/kubernetes/33-build-api-image.sh
sudo ./setup/kubernetes/34-deploy-inference.sh --profile main
sudo ./setup/kubernetes/35-deploy-api.sh --profile main
sudo ./setup/kubernetes/36-verify-k8s.sh

# optional tracking/evaluation
sudo ./setup/kubernetes/37-deploy-mlflow.sh
```

Every script supports `--dry-run`.

Phase 34 resolves the profile, creates the ConfigMaps, applies the engine overlay, and rolls inference. Phase 35 writes `api-model` and rolls the API. `k8s-control.sh model ...` re-runs both.

## First use

```bash
./scripts/k8s-control.sh status
./scripts/k8s-control.sh port-forward api
```

In another terminal:

```bash
curl -sS http://127.0.0.1:8088/health

KEY=$(microk8s kubectl -n ai-platform get secret api-credentials \
  -o jsonpath='{.data.remote-api-key}' | base64 -d)

curl -sS http://127.0.0.1:8088/v1/chat/completions \
  -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "default",
    "messages": [{"role":"user","content":"Say hello in one short sentence."}],
    "max_tokens": 64
  }'
```

`"model": "default"` is rewritten to the configured served name.

Inference `/v1/models` (optional second forward):

```bash
./scripts/k8s-control.sh port-forward inference
curl -sS http://127.0.0.1:8000/v1/models
```

## Daily commands

```bash
./scripts/k8s-control.sh status
./scripts/k8s-control.sh logs inference
./scripts/k8s-control.sh logs api
./scripts/k8s-control.sh logs mlflow

./scripts/k8s-control.sh model main
./scripts/k8s-control.sh model --model-id mistralai/Mistral-7B-Instruct-v0.3
./scripts/k8s-control.sh engine sglang
./scripts/k8s-control.sh port-forward rustfs    # console :9001
./scripts/k8s-control.sh port-forward mlflow    # UI/API :5000
```

RustFS S3 remains on **hostPort 9000** (`http://ray-head.local:9000` from the laptop).

## Model switching

```bash
# existing profile
sudo ./setup/kubernetes/34-deploy-inference.sh --profile laptop
sudo ./setup/kubernetes/35-deploy-api.sh --profile laptop

# one-off model (generic profile, no Qwen parsers)
sudo ./scripts/modelctl.sh download --model-id mistralai/Mistral-7B-Instruct-v0.3
sudo ./setup/kubernetes/34-deploy-inference.sh --model-id mistralai/Mistral-7B-Instruct-v0.3
sudo ./setup/kubernetes/35-deploy-api.sh --model-id mistralai/Mistral-7B-Instruct-v0.3
```

`./scripts/k8s-control.sh model ...` runs both phases for a profile or `--model-id`.

## GPU conflict

Only one GPU. Stop inference before GPU training or GPU Ray workers:

```bash
microk8s kubectl -n ai-platform scale deploy/inference --replicas=0
```

Host-stack and Kubernetes inference must not run together. Phase 30 runs `host-stack.sh down all`.

## MLflow

Optional, loopback/ClusterIP only. No built-in auth.

```bash
sudo ./setup/kubernetes/37-deploy-mlflow.sh
./scripts/k8s-control.sh port-forward mlflow
curl -fsS http://127.0.0.1:5000/health
```

Data lives on PVC `mlflow-data`; artifacts go to RustFS `s3://mlflow`. The training executor is not implemented yet; MLflow is ready for evaluation runs and future trainer metrics. Evaluation:

```bash
python scripts/evaluate_model.py \
  --profile main \
  --endpoint http://127.0.0.1:8000 \
  --dataset examples/eval/smoke.jsonl \
  --tracking-uri http://127.0.0.1:5000
```

Inside the cluster the API tracks `http://mlflow:5000`. From the host, use the port-forward. Phase 35 defaults to the in-cluster URI; override with `MLFLOW_TRACKING_URI_K8S`. If the platform venv does not have the MLflow client yet, use `--no-mlflow` to print metrics without logging, or install it:

```bash
python3 -m venv .venv-mlflow
. .venv-mlflow/bin/activate
pip install "mlflow==3.17.2"
```

See `docs/operations/mlflow.md`.

## Secrets

Created by phase 30 from host env files, or generated:

- `api-credentials` / `remote-api-key`
- `rustfs-credentials` / `access-key`, `secret-key`

MLflow uses `rustfs-credentials` directly. Never commit Secret YAML with real values.

## Teardown (keep PVC unless you want to wipe objects)

```bash
microk8s kubectl delete -k deploy/k8s/mlflow
microk8s kubectl delete -k deploy/k8s/api
microk8s kubectl delete -k deploy/k8s/inference/overlays/vllm
microk8s kubectl delete -k deploy/k8s/rustfs
microk8s kubectl -n ai-platform delete raycluster ai-platform-ray --ignore-not-found
# PVCs rustfs-data-rustfs-0 and mlflow-data remain until deleted
```

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `nvidia.com/gpu` allocatable 0 | Enable MicroK8s `gpu`/`nvidia`; wait for GPU Operator |
| Inference pending / GPU | `host-stack.sh down`; only one consumer of the GPU |
| Inference pod missing `inference-model` | Re-run phase 34 with a profile |
| Inference crash / missing model | `modelctl.sh download --profile P`; confirm `<models>/<id>/config.json` |
| Model parses badly / tool calls fail | Add parser settings or `extra_args` (for example `--chat-template`); `--model-id` intentionally uses no parsers |
| API `ImagePullBackOff` | Re-run phase 33 (`microk8s ctr image import`) |
| MLflow `ImagePullBackOff` | Re-run phase 37 (`microk8s ctr image import`) |
| MLflow artifact upload fails | Check `s3://mlflow` and `rustfs-credentials`; inspect `logs mlflow` |
| RustFS 9000 already allocated | Stop host RustFS (`host-stack.sh down rustfs`) |
| Bucket Job failed | `kubectl -n ai-platform logs job/rustfs-bucket-init`; re-run 32/37 |
