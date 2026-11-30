# Two-Node Local Ray Platform

Local-first distributed AI **inference + training** with Ray across two Ubuntu 24.04 GPU machines. Single-node inference on the main server is enough; the laptop worker is optional.

| Node | OS | GPU | Role |
| --- | --- | --- | --- |
| **Main server** | Ubuntu 24.04 | NVIDIA RTX PRO 4500 (32 GB) | MicroK8s (primary) or host-stack fallback: RustFS, MLflow, control API, Docker/K8s vLLM or SGLang |
| **Laptop worker** | Ubuntu 24.04 | NVIDIA GeForce RTX 4060 Laptop (8 GB) | Joins the **host** Ray head after the main server is verified (not the k8s RayCluster yet) |

> **Status:** **Kubernetes (MicroK8s + KubeRay) is the primary path.** Direct install is a no-systemd fallback via `scripts/host-stack.sh`. Models are selected by **profile**, not hardcoded. Default LLM engine is **vLLM**; **SGLang** is selectable. Artifact store is **RustFS**. Optional **MLflow** tracks evaluation runs and artifacts now; training and model-registry logging are next.

## Choose a deployment

| Path | When | Start here |
| --- | --- | --- |
| **Kubernetes (primary)** | This host already runs MicroK8s with GPU | [Setup 1 — Kubernetes](#1-setup--kubernetes-primary) and `docs/operations/kubernetes.md` |
| **Direct install (fallback)** | No cluster, or debugging | [Setup 2 — Direct install](#2-setup--direct-install-fallback). Process manager: `scripts/host-stack.sh` (**no systemd**, no boot autostart). |

Do **not** run both at once. K8s preflight (`30-preflight-k8s.sh`) stops host-stack so the GPU and port 9000 are free.

## What’s new

| Area | Change |
| --- | --- |
| **Model registry** | `configs/model-profiles.yaml` is now the single source of truth. `scripts/modelctl.sh` resolves profiles and overrides for download, host inference, Kubernetes, evaluation, and training metadata. No model ID or path is hardcoded in scripts/manifests. |
| **Any model** | `--profile P` or `--model-id org/name` works for download and serving. Ad-hoc models use the `generic` profile (no Qwen parsers). The host path is derived as `<models-dir>/<model_id>`. |
| **Kubernetes** | MicroK8s namespace `ai-platform`, KubeRay 1.7.0, GPU inference Deployment (vLLM/SGLang), RustFS StatefulSet (hostPort 9000), ClusterIP API, CPU-only RayCluster. Inference mounts the **models root** read-only and reads model settings from ConfigMaps. |
| **host-stack** | **systemd units removed.** Direct install uses `scripts/host-stack.sh` (`up`/`down`/`engine`/`logs`). PIDs in `/run/ai-platform/`, logs in `/var/lib/ai-platform/logs/`. No boot autostart. |
| **Inference** | Docker vLLM (`vllm/vllm-openai:v0.34.0`) or SGLang, driven by `deploy/inference/launch.py`. Model-specific flags (tool/reasoning parsers, trust-remote-code, extra args) are profile fields and are omitted when empty. |
| **MLflow** | Optional tracking server + UI on `:5000`. SQLite metadata, RustFS `s3://mlflow` artifacts, proxied uploads. Host phase 21; Kubernetes phase 37. Evaluation runs and artifacts work now; training/model-registry logging is next. Private only; no built-in auth. |
| **Evaluation** | `scripts/evaluate_model.py` logs latency, throughput, error rate, and optional quality metrics to MLflow; predictions and summary are artifacts. |
| **Object store** | RustFS (`rustfs/rustfs:1.0.1`). Buckets: `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks`, `mlflow`. |
| **Monitoring** | Host Prometheus/Grafana/DCGM/node-exporter (phase 20), loopback. MLflow is separate from live serving metrics. |
| **Control API** | `/health` reports engine, model, profile, MLflow URI, and training runner status. Chat accepts `"model": "default"`. Adds `GET /v1/models` passthrough and `GET /v1/model-profiles`. |
| **Training** | Profile-aware request validation and MLflow experiment metadata exist. The actual Ray/TRL trainer is **not implemented yet**; jobs remain queued with `training_runner: not_implemented`. |

Models still live on disk and sync with **rsync**. RustFS holds artifacts, including MLflow runs.

### New code map

| Component | Purpose |
| --- | --- |
| `configs/model-profiles.yaml` | Model registry: model ID, engine flags, VRAM, training/evaluation metadata |
| `src/ray_ai_platform/model_config.py` | Registry loading, profile resolution, path validation, env output |
| `scripts/modelctl.sh` | CLI: `list`, `show`, `env`, `validate`, `select`, `download` |
| `src/ray_ai_platform/evaluation.py` | Latency/throughput/quality metric helpers |
| `deploy/inference/launch.py` | Shared vLLM/SGLang argv builder; omits empty model-specific flags |
| `scripts/evaluate_model.py` | Evaluates an endpoint and logs metrics/artifacts to MLflow |
| `scripts/mlflow_smoke_test.py` | Verifies tracking and artifact upload |
| `deploy/mlflow/` | Host MLflow image and Compose service |
| `deploy/k8s/mlflow/` | Kubernetes Deployment, Service, and PVC |
| `setup/main-server/21-install-mlflow.sh` | Host MLflow install |
| `setup/kubernetes/37-deploy-mlflow.sh` | Kubernetes MLflow install |
| `deploy/k8s/inference/` + `deploy/k8s/api/` | Models-root mount, `inference-model`, `inference-launch`, `api-model` ConfigMaps |
| `tests/unit/test_model_config.py` + related tests | Registry, launcher, evaluation, MLflow, and configurability coverage |

---

## Architecture

**Kubernetes (primary)**

```text
client
  -> kubectl port-forward svc/api 8088
  -> FastAPI (ClusterIP :8088, Bearer REMOTE_API_KEY)
  -> inference Deployment :8000  nvidia.com/gpu=1  (vllm | sglang)
       models root hostPath /var/lib/ai-platform/models -> /models:ro
       model settings from ConfigMap inference-model
  -> RustFS StatefulSet :9000 hostPort (S3 LAN + MLflow artifacts)
  -> MLflow Deployment :5000 (SQLite PVC, ClusterIP)
  -> KubeRay operator + CPU-only RayCluster
```

**Direct install (fallback)**

```text
client
  -> optional ngrok/cloudflared process  (only 127.0.0.1:8088)
  -> FastAPI host process :8088
  -> Docker LLM :8000  (vllm | sglang, profile-driven launcher)
  -> host Ray head :6379
  -> RustFS compose :9000
  -> MLflow compose :5000 (optional)
```

**Never tunnel:** Ray GCS/dashboard, RustFS, inference `:8000`, MLflow `:5000`, Prometheus/Grafana/DCGM/node-exporter.

**May tunnel (after auth):** FastAPI `:8088` only. K8s tunnels are **not implemented yet**.

| Port | Service | Bind |
| --- | --- | --- |
| 8088 | FastAPI control API | host `127.0.0.1` / k8s ClusterIP + port-forward |
| 8000 | vLLM or SGLang (one at a time) | host `127.0.0.1` / k8s ClusterIP |
| 5000 | MLflow UI/API | host `127.0.0.1` / k8s ClusterIP + port-forward |
| 6379 / 8265 | Ray GCS / dashboard | private / localhost or in-cluster |
| 9000 / 9001 | RustFS S3 / console | LAN hostPort 9000; console loopback or port-forward |
| 9090 / 3000 | Prometheus / Grafana | localhost, **host monitoring only** |
| 9100 / 9400 | node-exporter / DCGM | localhost, host monitoring only |

### Models and profiles

The shipped registry is `configs/model-profiles.yaml`; the live copy is `/etc/ai-platform/model-profiles.yaml`.

| Profile | Node | Model | Notes |
| --- | --- | --- | --- |
| `main` | Main server | `unsloth/Qwen3.5-9B` | BF16, text-only, 4K, ~27+ GiB free VRAM |
| `laptop` | Laptop | `cyankiwi/Qwen3.5-2B-AWQ-4bit` | AWQ 4-bit; 8 GB cannot host the 9B BF16 model |
| `generic` | Any | empty template | Used by `--model-id`; no model-specific parsers |

```bash
./scripts/modelctl.sh list
./scripts/modelctl.sh show main
./scripts/modelctl.sh env --profile main
```

Profile fields include `model_id`, `revision`, `served_model_name`, `engine`, `max_model_len`, `gpu_memory_utilization`, `dtype`, `trust_remote_code`, `minimum_free_vram_gib`, engine parser/extra flags, training metadata, and evaluation defaults.

Selection precedence:

```text
CLI flag > environment variable > selected profile > default profile
```

Persist a choice without editing YAML:

```bash
sudo ./scripts/modelctl.sh select --profile laptop \
  --env-file /etc/ai-platform/main-server.env
```

Phase 19 also writes the selected profile/model/path into `main-server.env`, so `host-stack.sh restart` keeps it. `MODEL_HOST_PATH` is honored for the matching model; a stale path is ignored when `MODEL_ID` changes. Use `--model-path` for an explicit custom path.

Host engine switch with an ad-hoc model:

```bash
sudo ./scripts/host-stack.sh engine sglang --profile laptop
sudo ./scripts/host-stack.sh engine vllm --model-id mistralai/Mistral-7B-Instruct-v0.3
```

Weights: `/var/lib/ai-platform/models` (k8s mounts this **read-only**). RustFS buckets: `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks`, `mlflow`.

---

## Prerequisites (main server)

Shared:

- Ubuntu 24.04, sudo
- NVIDIA driver with `nvidia-smi` (CUDA 13-capable for current vLLM 0.34 / SGLang images)
- Disk: model ~20 GB + images ~15–40 GB

**Kubernetes path**

- MicroK8s with addons `dns`, `hostpath-storage`, `gpu` / `nvidia`
- `microk8s kubectl get node -o jsonpath='{.items[0].status.allocatable.nvidia\.com/gpu}'` → `1`
- Docker (to **build** the API/MLflow images and import them into MicroK8s)
- Python 3.11+ with PyYAML available (installed by phases 15/19)

**Direct-install path**

- Docker Engine + NVIDIA Container Toolkit (`docker run --gpus all` works)

```bash
cd /path/to/Distribution-AI-Training-inference-Serving-Ray-framework
```

Every installer accepts `--dry-run`.

---

## 1. Setup — Kubernetes (primary)

Model weights must exist **before** the inference Deployment (hostPath). Download once if missing:

```bash
# creates the platform venv/deps, downloads to /var/lib/ai-platform/models/<model_id>,
# and does not start inference
sudo ./setup/main-server/19-download-and-serve-model.sh --download-only --profile main

# after phase 15/19 you can use modelctl directly
sudo ./scripts/modelctl.sh download --profile main

# or any Hugging Face chat model
sudo ./setup/main-server/19-download-and-serve-model.sh \
  --download-only --model-id mistralai/Mistral-7B-Instruct-v0.3
```

Then:

```bash
sudo ./setup/kubernetes/30-preflight-k8s.sh    # MicroK8s/GPU, host-stack down, namespace, Secrets
sudo ./setup/kubernetes/31-install-kuberay.sh  # operator 1.7.0 in ray-system
sudo ./setup/kubernetes/32-deploy-rustfs.sh    # includes s3://mlflow
sudo ./setup/kubernetes/33-build-api-image.sh  # docker build + microk8s ctr import
sudo ./setup/kubernetes/34-deploy-inference.sh --profile main
sudo ./setup/kubernetes/35-deploy-api.sh --profile main
sudo ./setup/kubernetes/36-verify-k8s.sh
```

Optional MLflow:

```bash
sudo ./setup/kubernetes/37-deploy-mlflow.sh
./scripts/k8s-control.sh port-forward mlflow   # 127.0.0.1:5000
```

The API automatically uses the in-cluster URI `http://mlflow:5000`. Override it for phase 35 with:

```bash
MLFLOW_TRACKING_URI_K8S=http://mlflow:5000 \
  sudo ./setup/kubernetes/35-deploy-api.sh --profile main
```

For evaluation from the host, install the matching MLflow client in your Python environment (the host fallback phases install it in `/opt/ai-platform/venv`):

```bash
python3 -m venv .venv-mlflow
. .venv-mlflow/bin/activate
pip install "mlflow==3.17.2"
```

Namespaces: `ai-platform` (workloads), `ray-system` (operator). RayCluster is **CPU-only** so it does not steal the GPU.

First checks:

```bash
./scripts/k8s-control.sh status
./scripts/k8s-control.sh port-forward api    # 127.0.0.1:8088
curl -sS http://127.0.0.1:8088/health
```

API key (from the Secret phase 30 created):

```bash
microk8s kubectl -n ai-platform get secret api-credentials \
  -o jsonpath='{.data.remote-api-key}' | base64 -d; echo
```

Full runbook: `docs/operations/kubernetes.md`.

---

## 2. Setup — Direct install (fallback)

Prefer a root sudo session. Do not run this while k8s inference is using the GPU.

### 2.1 Shared base

```bash
sudo ./setup/shared/00-preflight.sh
sudo ./setup/shared/01-install-base-tools.sh
sudo ./setup/shared/03-install-python-runtime.sh
sudo ./setup/shared/05-configure-platform-directories.sh
sudo usermod -aG ai-platform "$USER"
newgrp ai-platform
ls -ld /opt/ai-platform /var/lib/ai-platform/models
```

Fixed paths (env overrides ignored): `/opt/ai-platform`, `/etc/ai-platform`, `/var/lib/ai-platform/{models,artifacts,logs,rustfs,mlflow}`, `/var/cache/ai-platform`. Group: `ai-platform`.

### 2.2 Hostname, Ray, RustFS, rsync, API

```bash
sudo ./setup/main-server/10-configure-ray-head-mdns.sh
hostname   # expect: ray-head

sudo ./setup/main-server/12-start-ray-head.sh
./scripts/host-stack.sh status ray
sudo /opt/ai-platform/venv/bin/ray status

sudo ./setup/main-server/13-install-rustfs.sh
curl -fsS http://127.0.0.1:9000/health

sudo ./setup/main-server/14-configure-model-rsync-source.sh
sudo ./setup/main-server/15-install-platform-api.sh
```

Phase 13 writes `/etc/ai-platform/rustfs.env` (0640) and creates buckets. Console: http://127.0.0.1:9001. Phase 15 installs the API, `modelctl.sh`, and `/etc/ai-platform/model-profiles.yaml`.

### 2.3 Required config before inference

```bash
sudo nano /etc/ai-platform/main-server.env
```

```dotenv
REMOTE_API_KEY=<openssl rand -hex 32>
MODEL_PROFILE=main
INFERENCE_ENGINE=vllm
INFERENCE_UPSTREAM=http://127.0.0.1:8000
MLFLOW_TRACKING_URI=http://127.0.0.1:5000
```

Template: `examples/main-server/platform.env.example`. Model IDs/paths come from the profile; `MODEL_ID`, `MODEL_HOST_PATH`, `MAX_MODEL_LEN`, and engine flags are optional overrides.

```bash
sudo ./scripts/host-stack.sh restart api
curl -sS http://127.0.0.1:8088/health
```

POST without a bearer token must return **401**.

### 2.4 Model + Docker inference

```bash
sudo ./setup/main-server/19-download-and-serve-model.sh --profile main
./scripts/host-stack.sh logs vllm
curl -sS http://127.0.0.1:8000/v1/models
sudo ./setup/main-server/18-verify-main-server.sh
```

Any model:

```bash
sudo ./setup/main-server/19-download-and-serve-model.sh \
  --model-id mistralai/Mistral-7B-Instruct-v0.3 --engine vllm
```

`--model-id` uses the `generic` profile. Phase 19 also writes the selection to `/etc/ai-platform/main-server.env`, so `host-stack.sh restart` keeps it. Add a dedicated profile when you need model-specific parsers or chat-template flags via `extra_args`.

### 2.5 Optional (host only)

```bash
sudo ./setup/main-server/20-install-monitoring.sh
sudo ./setup/main-server/21-install-mlflow.sh
sudo ./setup/main-server/16-install-ngrok.sh      # then: sudo ./scripts/host-stack.sh up ngrok
sudo ./setup/main-server/17-install-cloudflared.sh
```

MLflow: http://127.0.0.1:5000 (loopback only). Logs: `./scripts/host-stack.sh logs mlflow`.

---

## 3. Config reference

Git has only `configs/` and `examples/**/*.example`. Live secrets are `/etc/ai-platform/*.env` (`0640`, `root:ai-platform`) or Kubernetes Secrets.

| File / object | Created by | Purpose |
| --- | --- | --- |
| `/etc/ai-platform/model-profiles.yaml` | host phase 15/19 | Live model registry |
| `/etc/ai-platform/main-server.env` | host phase 15 | API key, model profile/overrides, engine, images, MLflow URI |
| `/etc/ai-platform/rustfs.env` | host phase 13 | S3 access/secret |
| `/etc/ai-platform/monitoring.env` | host phase 20 | Grafana password |
| `/etc/ai-platform/mlflow.env` | host phase 21 | MLflow image/version/port/bucket |
| Secret `api-credentials` | k8s phase 30 | `remote-api-key` |
| Secret `rustfs-credentials` | k8s phase 30 | `access-key`, `secret-key` |
| ConfigMap `inference-model` | k8s phase 34 | Model path, served name, engine flags |
| ConfigMap `inference-launch` | k8s phase 34 | Shared inference launcher |
| ConfigMap `api-model` | k8s phase 35 | API model/profile/MLflow metadata |
| `/etc/ai-platform/laptop-worker.env` | laptop copy | Ray discovery + `MODEL_PROFILE=laptop` |
| `/etc/ai-platform/rustfs-client.env` | laptop copy | S3 endpoint + shared keys |

**`main-server.env`**

| Key | Required | Default / notes |
| --- | --- | --- |
| `REMOTE_API_KEY` | yes (host) | empty until set; API returns 401 if unset |
| `MODEL_PROFILE` | no | `main`; profile from `model-profiles.yaml` |
| `MODEL_ID` / `MODEL_HOST_PATH` | no | overrides; path derived from model ID |
| `MODEL_REVISION` / `SERVED_MODEL_NAME` | no | HF revision / served alias |
| `MAX_MODEL_LEN` / `GPU_MEMORY_UTILIZATION` | no | profile values, usually 4096 / 0.90 |
| `INFERENCE_ENGINE` | no | `vllm` or `sglang` |
| `INFERENCE_UPSTREAM` | no | `http://127.0.0.1:8000` |
| `VLLM_IMAGE` / `SGLANG_IMAGE` | no | `v0.34.0` / `lmsysorg/sglang:latest` |
| `MLFLOW_TRACKING_URI` | no | `http://127.0.0.1:5000` (host) |
| `HF_TOKEN` | no | first download only |
| `REMOTE_API_HOST` / `PORT` | no | `127.0.0.1` / `8088` |

Host: after edits, `sudo ./scripts/host-stack.sh restart api`. Engine: `sudo ./scripts/host-stack.sh engine vllm|sglang`.

K8s: `k8s-control.sh model main` refreshes ConfigMaps and rolls inference/API. `k8s-control.sh engine sglang` also updates the API engine label. Phase 35 defaults the API MLflow URI to `http://mlflow:5000`; set `MLFLOW_TRACKING_URI_K8S` to override it.

**`model-profiles.yaml`**

Copy `configs/model-profiles.yaml` to `/etc/ai-platform/model-profiles.yaml` and add a profile:

```yaml
profiles:
  - profile_id: my-model
    model_id: org/model-name
    engine: vllm
    max_model_len: 8192
    gpu_memory_utilization: 0.90
    trust_remote_code: false
    vllm:
      tool_call_parser: ""
      reasoning_parser: ""
      extra_args: []
    training:
      mlflow_experiment: my-experiment
```

Then:

```bash
./scripts/modelctl.sh validate --profile my-model
sudo ./scripts/modelctl.sh download --profile my-model
```

---

## 4. Use

### Kubernetes

```bash
./scripts/k8s-control.sh status
./scripts/k8s-control.sh logs inference
./scripts/k8s-control.sh engine sglang
./scripts/k8s-control.sh model main
./scripts/k8s-control.sh model --model-id mistralai/Mistral-7B-Instruct-v0.3
./scripts/k8s-control.sh port-forward api          # 8088
./scripts/k8s-control.sh port-forward inference    # 8000
./scripts/k8s-control.sh port-forward rustfs       # console 9001
./scripts/k8s-control.sh port-forward mlflow       # 5000
```

S3 stays on **hostPort 9000**. Scale inference to 0 before any GPU training:

```bash
microk8s kubectl -n ai-platform scale deploy/inference --replicas=0
```

### Direct install (`host-stack.sh`)

No systemd, no boot autostart. Logs: `/var/lib/ai-platform/logs/*.log`.

```bash
./scripts/host-stack.sh list
sudo ./scripts/host-stack.sh up                 # ray, api, inference, rustfs
sudo ./scripts/host-stack.sh engine sglang
sudo ./scripts/host-stack.sh down vllm          # free GPU
sudo ./scripts/host-stack.sh restart api
sudo ./scripts/host-stack.sh up mlflow          # optional
./scripts/host-stack.sh logs api rustfs mlflow
```

Do **not** `up all` (starts optional tunnels). `up` with no args is core only.

| Service | Type | Core |
| --- | --- | --- |
| `ray` | host-stack process | yes |
| `api` | host-stack process | yes |
| `vllm` / `sglang` | host-stack + Docker | yes (one engine) |
| `rustfs` | docker compose | yes |
| `monitoring` | docker compose | no |
| `mlflow` | docker compose | no |
| `ngrok` / `cloudflared` / `worker` | host-stack process | no |

Drop leftover systemd units from older installs: see `docs/operations/main-server.md`.

### Chat

Host (or k8s after `port-forward api`):

```bash
# host key:
KEY=$(sudo grep '^REMOTE_API_KEY=' /etc/ai-platform/main-server.env | cut -d= -f2-)
# k8s key:
# KEY=$(microk8s kubectl -n ai-platform get secret api-credentials -o jsonpath='{.data.remote-api-key}' | base64 -d)

curl -sS http://127.0.0.1:8088/v1/chat/completions \
  -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "default",
    "messages": [{"role":"user","content":"Say hello in one short sentence."}],
    "max_tokens": 64
  }'
```

`"model": "default"` is rewritten to the configured served name. Direct engine: POST `http://127.0.0.1:8000/v1/chat/completions` (no API key). Samples: `examples/main-server/remote-api.http`.

### MLflow

Host: http://127.0.0.1:5000. Kubernetes: `./scripts/k8s-control.sh port-forward mlflow`.

```bash
# verify tracking + artifact upload (host venv has the client after phase 21)
/opt/ai-platform/venv/bin/python scripts/mlflow_smoke_test.py

# evaluate the running model and log metrics/artifacts
/opt/ai-platform/venv/bin/python scripts/evaluate_model.py \
  --profile main \
  --endpoint http://127.0.0.1:8000 \
  --dataset examples/eval/smoke.jsonl
```

MLflow stores metadata in SQLite and artifacts in `s3://mlflow`. It has no built-in auth; keep it loopback/ClusterIP and use SSH port-forward. Training executor integration is next; the API already returns the MLflow experiment name. For a K8s-only host without `/opt/ai-platform/venv`, install `mlflow` in your own venv or use `--no-mlflow` on the evaluation script.

### RustFS

```bash
curl -fsS http://127.0.0.1:9000/health
# host console: http://127.0.0.1:9001
# k8s console:  ./scripts/k8s-control.sh port-forward rustfs
```

Never forward `:9000` or `:9001` through a public tunnel.

---

## 5. Laptop worker (after the main server is stable)

The laptop joins the **host Ray head** (`host-stack` `ray`), not the in-cluster RayCluster. Keep host Ray running, or use k8s later when worker join is added.

Shared phases 0/1/3/5, then:

```bash
sudo cp examples/laptop-worker/worker.env.example /etc/ai-platform/laptop-worker.env
sudo cp examples/laptop-worker/rustfs-client.env.example /etc/ai-platform/rustfs-client.env
sudo nano /etc/ai-platform/laptop-worker.env     # MODEL_PROFILE=laptop (or override)
sudo nano /etc/ai-platform/rustfs-client.env     # copy keys from head rustfs.env or k8s secret

sudo ./setup/laptop-worker/21-configure-rustfs-client.sh
sudo MODEL_SYNC_SOURCE='ai-sync@ray-head.local:' ./setup/laptop-worker/22-sync-models.sh
sudo ./setup/laptop-worker/23-discover-and-join-ray.sh
sudo ./setup/laptop-worker/24-verify-laptop-worker.sh
```

Discovery: `RAY_HEAD_ADDRESS` → Tailscale host → `ray-head.local`. Phase 23 installs `host-stack.sh` and `up worker`. Full runbook: `docs/operations/laptop-worker.md`.

---

## Networking

- **Home LAN:** `ray-head.local` if mDNS/peer traffic is allowed.
- **Office / client-isolated Wi‑Fi:** set `RAY_HEAD_ADDRESS=ip:6379`. Do not rely on mDNS.
- **ngrok / Cloudflare (host only):** ingress to `:8088` only — not Ray, RustFS, inference, or MLflow.

---

## Tests (developer host)

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -e '.[api,download]'
PYTHONPATH=src python -m unittest discover -s tests -v
bash -n setup/shared/*.sh setup/shared/lib/*.sh setup/main-server/*.sh \
  setup/laptop-worker/*.sh setup/kubernetes/*.sh scripts/*.sh
microk8s kubectl kustomize deploy/k8s/base
microk8s kubectl kustomize deploy/k8s/inference/overlays/vllm
microk8s kubectl kustomize deploy/k8s/inference/overlays/sglang
microk8s kubectl kustomize deploy/k8s/api
microk8s kubectl kustomize deploy/k8s/rustfs
microk8s kubectl kustomize deploy/k8s/mlflow
```

---

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `modelctl` says PyYAML missing | venv not bootstrapped | `sudo /opt/ai-platform/venv/bin/pip install PyYAML` or re-run phase 15/19 |
| Model path missing | profile/model not downloaded | `sudo ./scripts/modelctl.sh download --profile P` |
| Ray missing / not running | venv or host-stack | Re-run phase 12; `host-stack.sh status ray` |
| Docker GPU fails | no NVIDIA toolkit | install toolkit; `docker run --gpus all` |
| Inference CUDA 13 error | driver too old | CUDA 13-capable driver |
| GPU already busy | host-stack **and** k8s inference | `host-stack.sh down` or scale k8s inference to 0 |
| K8s inference ImagePull / API ImagePullBackOff | image not in containerd | re-run phase 33 (`microk8s ctr image import`) |
| K8s MLflow ImagePullBackOff | MLflow image not in containerd | re-run phase 37 |
| Inference pod waits on ConfigMap | phase 34 not run | `34-deploy-inference.sh --profile P` |
| MLflow artifact upload fails | RustFS bucket/credentials | re-run phase 21/37; check `s3://mlflow` |
| MLflow 5000 exposed unexpectedly | bound publicly | host bind is 127.0.0.1; k8s is ClusterIP |
| Prometheus `vllm` DOWN while using SGLang | expected (host monitoring) | only one engine runs |
| Permission denied under `/var/lib/ai-platform` | user not in group | `usermod -aG ai-platform $USER` + re-login |
| RustFS permission denied | data dir not uid 10001 | re-run phase 13 (host) or check fsGroup (k8s) |
| Chat is a long “Thinking Process” | model thinking mode | `"chat_template_kwargs":{"enable_thinking":false}` if the model supports it |
| GET `/v1/chat/completions` → 405 | method | use **POST** |
| POST without key → 401 | expected | Bearer token from env or k8s Secret |
| API import error after disk move | stale editable install | re-run host phase 15 |

---

## Docs

| Doc | Purpose |
| --- | --- |
| `docs/operations/kubernetes.md` | MicroK8s primary path, model ConfigMaps, MLflow |
| `docs/operations/main-server.md` | Direct-install fallback: config, host-stack, RustFS, MLflow |
| `docs/operations/mlflow.md` | Tracking/evaluation runbook |
| `docs/operations/monitoring.md` | Host Prometheus/Grafana (not k8s) |
| `docs/operations/laptop-worker.md` | Laptop runbook (host Ray head) |
| `examples/main-server/remote-api.http` | Sample HTTP calls |

## What is next

1. Real Ray/TRL trainer: log params/metrics/adapters to MLflow, write runs to RustFS
2. Model promotion: MLflow model version → merged weights → new profile → serve
3. Optional k8s tunnels and kube-prometheus-stack
4. Laptop worker join + small AWQ model sync
5. GPU Ray workers only after scaling inference to 0 replicas
