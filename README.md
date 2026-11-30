# Two-Node Local Ray Platform

Local-first distributed AI **inference + training** with Ray across two Ubuntu 24.04 GPU machines. Single-node inference on the main server is enough; the laptop worker is optional.

| Node | OS | GPU | Role |
| --- | --- | --- | --- |
| **Main server** | Ubuntu 24.04 | NVIDIA RTX PRO 4500 (32 GB) | MicroK8s (primary) or host-stack fallback: RustFS, control API, Docker/K8s vLLM or SGLang |
| **Laptop worker** | Ubuntu 24.04 | NVIDIA GeForce RTX 4060 Laptop (8 GB) | Joins the **host** Ray head after the main server is verified (not the k8s RayCluster yet) |

> **Status:** **Kubernetes (MicroK8s + KubeRay) is the primary path.** Direct install is a no-systemd fallback via `scripts/host-stack.sh`. Default LLM engine is **vLLM**; **SGLang** is selectable. Artifact store is **RustFS**. Laptop worker is optional.

## Choose a deployment

| Path | When | Start here |
| --- | --- | --- |
| **Kubernetes (primary)** | This host already runs MicroK8s with GPU | [Setup 1 — Kubernetes](#1-setup--kubernetes-primary) and `docs/operations/kubernetes.md` |
| **Direct install (fallback)** | No cluster, or debugging | [Setup 2 — Direct install](#2-setup--direct-install-fallback). Process manager: `scripts/host-stack.sh` (**no systemd**, no boot autostart). |

Do **not** run both at once. K8s preflight (`30-preflight-k8s.sh`) stops host-stack so the GPU and port 9000 are free.

## What’s new

| Area | Change |
| --- | --- |
| **Kubernetes** | New primary path: MicroK8s namespace `ai-platform`, KubeRay operator 1.7.0, GPU inference Deployment (vLLM/SGLang overlays), RustFS StatefulSet (S3 hostPort 9000), ClusterIP API, CPU-only RayCluster. Scripts `setup/kubernetes/30`–`36`, `scripts/k8s-control.sh`. |
| **host-stack** | **systemd units removed.** Direct install uses `scripts/host-stack.sh` (`up`/`down`/`engine`/`logs`). PIDs in `/run/ai-platform/`, logs in `/var/lib/ai-platform/logs/`. No boot autostart. `service-control.sh` is a thin wrapper. |
| **Inference** | Native `serve_vllm_local.py` removed. LLM is Docker (host) or a GPU Deployment (k8s). Default **vLLM** (`vllm/vllm-openai:v0.34.0`), selectable **SGLang**. One GPU owner. Phase 19 pulls the image; no `pip install vllm`. |
| **Object store** | **RustFS** replaces MinIO (`rustfs/rustfs:1.0.1`). S3 `:9000` (LAN), console `:9001` (loopback / port-forward). Buckets: `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks`. |
| **Monitoring** | Optional **host** stack only (phase 20): Prometheus / Grafana / DCGM / node-exporter, loopback. Not a kube-prometheus-stack yet. GPU Operator already runs DCGM in `gpu-operator-resources`. |
| **Control API** | `/health` reports `inference_engine`. Host: `INFERENCE_ENGINE` in `main-server.env`. K8s: Secret `api-credentials`. |
| **Docs** | Superpowers design/plan removed. README is choose-path → setup → config → use. |

Models still live on disk and sync with **rsync**. RustFS is **artifacts only**.

---

## Architecture

**Kubernetes (primary)**

```text
client
  -> kubectl port-forward svc/api 8088   (or a later tunnel pod)
  -> FastAPI (ClusterIP :8088, Bearer REMOTE_API_KEY)
  -> inference Deployment :8000   nvidia.com/gpu=1  (vllm | sglang)
  -> RustFS StatefulSet :9000 hostPort (S3 LAN)
  -> KubeRay operator + CPU-only RayCluster
```

**Direct install (fallback)**

```text
client
  -> optional ngrok/cloudflared process  (only 127.0.0.1:8088)
  -> FastAPI host process :8088
  -> Docker LLM :8000  (vllm | sglang)
  -> host Ray head :6379
  -> RustFS compose :9000
```

**Never tunnel:** Ray GCS/dashboard, RustFS, inference `:8000`, Prometheus/Grafana/DCGM/node-exporter.

**May tunnel (after auth):** FastAPI `:8088` only. K8s tunnels are **not implemented yet**.

| Port | Service | Bind |
| --- | --- | --- |
| 8088 | FastAPI control API | host `127.0.0.1` / k8s ClusterIP + port-forward |
| 8000 | vLLM or SGLang (one at a time) | host `127.0.0.1` / k8s ClusterIP |
| 6379 / 8265 | Ray GCS / dashboard | private / localhost or in-cluster |
| 9000 / 9001 | RustFS S3 / console | LAN hostPort 9000; console loopback or port-forward |
| 9090 / 3000 | Prometheus / Grafana | localhost, **host monitoring only** |
| 9100 / 9400 | node-exporter / DCGM | localhost, host monitoring only |

### Models

| Profile | Node | Hugging Face ID | Notes |
| --- | --- | --- | --- |
| Main inference | Main server | `unsloth/Qwen3.5-9B` | BF16, text-only, 4K, ~27+ GiB free VRAM |
| Laptop worker | Laptop | `cyankiwi/Qwen3.5-2B-AWQ-4bit` | AWQ 4-bit; 8 GB cannot host the 9B BF16 model |

Weights: `/var/lib/ai-platform/models` (k8s mounts this **read-only** hostPath). RustFS buckets: `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks`.

---

## Prerequisites (main server)

Shared:

- Ubuntu 24.04, sudo
- NVIDIA driver with `nvidia-smi` (CUDA 13-capable for current vLLM 0.34 / SGLang images)
- Disk: model ~20 GB + images ~15–40 GB

**Kubernetes path**

- MicroK8s with addons `dns`, `hostpath-storage`, `gpu` / `nvidia`
- `microk8s kubectl get node -o jsonpath='{.items[0].status.allocatable.nvidia\.com/gpu}'` → `1`
- Docker (to **build** the API image and import it into MicroK8s)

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
# uses the host venv if phase 12 already ran; otherwise create it
sudo ./setup/main-server/12-start-ray-head.sh --dry-run   # preview only
# if weights are missing:
sudo ./setup/main-server/19-download-and-serve-model.sh   # downloads, then host-stack starts inference
sudo ./scripts/host-stack.sh down                         # free GPU/ports before k8s
```

If weights already exist at `/var/lib/ai-platform/models/unsloth/Qwen3.5-9B`, skip 19.

Then:

```bash
sudo ./setup/kubernetes/30-preflight-k8s.sh    # MicroK8s/GPU, host-stack down, namespace, Secrets
sudo ./setup/kubernetes/31-install-kuberay.sh  # operator 1.7.0 in ray-system
sudo ./setup/kubernetes/32-deploy-rustfs.sh
sudo ./setup/kubernetes/33-build-api-image.sh  # docker build + microk8s ctr import
sudo ./setup/kubernetes/34-deploy-inference.sh # or --engine sglang
sudo ./setup/kubernetes/35-deploy-api.sh
sudo ./setup/kubernetes/36-verify-k8s.sh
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

Fixed paths (env overrides ignored): `/opt/ai-platform`, `/etc/ai-platform`, `/var/lib/ai-platform/{models,artifacts,logs,rustfs}`, `/var/cache/ai-platform`. Group: `ai-platform`.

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

Phase 13 writes `/etc/ai-platform/rustfs.env` (0640) and creates buckets. Console: http://127.0.0.1:9001.

### 2.3 Required config before inference

```bash
sudo nano /etc/ai-platform/main-server.env
```

```dotenv
REMOTE_API_KEY=<openssl rand -hex 32>
INFERENCE_ENGINE=vllm
INFERENCE_UPSTREAM=http://127.0.0.1:8000
```

Template: `examples/main-server/platform.env.example`.

```bash
sudo ./scripts/host-stack.sh restart api
curl -sS http://127.0.0.1:8088/health
# {"status":"ok","inference_engine":"vllm"}
```

POST without a bearer token must return **401**.

### 2.4 Model + Docker inference

```bash
sudo ./setup/main-server/19-download-and-serve-model.sh
./scripts/host-stack.sh logs vllm
curl -sS http://127.0.0.1:8000/v1/models
sudo ./setup/main-server/18-verify-main-server.sh
```

### 2.5 Optional (host only)

```bash
sudo ./setup/main-server/20-install-monitoring.sh
sudo ./setup/main-server/16-install-ngrok.sh      # then: sudo ./scripts/host-stack.sh up ngrok
sudo ./setup/main-server/17-install-cloudflared.sh
```

---

## 3. Config reference

Git has only `examples/**/*.example`. Live secrets are `/etc/ai-platform/*.env` (`0640`, `root:ai-platform`) or Kubernetes Secrets.

| File / object | Created by | Purpose |
| --- | --- | --- |
| `/etc/ai-platform/main-server.env` | host phase 15 | API key, engine, model, images |
| `/etc/ai-platform/rustfs.env` | host phase 13 | S3 access/secret |
| `/etc/ai-platform/monitoring.env` | host phase 20 | Grafana password |
| Secret `api-credentials` | k8s phase 30 | `remote-api-key` |
| Secret `rustfs-credentials` | k8s phase 30 | `access-key`, `secret-key` |
| `/etc/ai-platform/laptop-worker.env` | laptop copy | Ray discovery + small model |
| `/etc/ai-platform/rustfs-client.env` | laptop copy | S3 endpoint + shared keys |

**`main-server.env`**

| Key | Required | Default / notes |
| --- | --- | --- |
| `REMOTE_API_KEY` | yes (host) | empty until set; API returns 401 if unset |
| `INFERENCE_ENGINE` | no | `vllm` or `sglang` |
| `INFERENCE_UPSTREAM` | no | `http://127.0.0.1:8000` |
| `MODEL_ID` / `MODEL_PATH` | no | `unsloth/Qwen3.5-9B` |
| `MAX_MODEL_LEN` | no | `4096` |
| `GPU_MEMORY_UTILIZATION` | no | `0.90` |
| `VLLM_IMAGE` / `SGLANG_IMAGE` | no | `v0.34.0` / `lmsysorg/sglang:latest` |
| `HF_TOKEN` | no | first download only |
| `REMOTE_API_HOST` / `PORT` | no | `127.0.0.1` / `8088` |

Host: after edits, `sudo ./scripts/host-stack.sh restart api`. Engine: `sudo ./scripts/host-stack.sh engine vllm|sglang`.

K8s: `k8s-control.sh engine sglang` rolls the inference overlay. The API pod’s `INFERENCE_ENGINE` env currently stays `vllm` (label only); upstream is still `http://inference:8000` so chat works.

---

## 4. Use

### Kubernetes

```bash
./scripts/k8s-control.sh status
./scripts/k8s-control.sh logs inference
./scripts/k8s-control.sh engine sglang
./scripts/k8s-control.sh port-forward api          # 8088
./scripts/k8s-control.sh port-forward inference    # 8000
./scripts/k8s-control.sh port-forward rustfs       # console 9001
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
./scripts/host-stack.sh logs api rustfs
```

Do **not** `up all` (starts optional tunnels). `up` with no args is core only.

| Service | Type | Core |
| --- | --- | --- |
| `ray` | host-stack process | yes |
| `api` | host-stack process | yes |
| `vllm` / `sglang` | host-stack + Docker | yes (one engine) |
| `rustfs` | docker compose | yes |
| `monitoring` | docker compose | no |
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
    "model": "unsloth/Qwen3.5-9B",
    "messages": [{"role":"user","content":"Say hello in one short sentence."}],
    "max_tokens": 64,
    "chat_template_kwargs": {"enable_thinking": false}
  }'
```

Direct engine (host localhost, or k8s `port-forward inference`): POST `http://127.0.0.1:8000/v1/chat/completions` (no API key). Always **POST**. Samples: `examples/main-server/remote-api.http`.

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
sudo nano /etc/ai-platform/laptop-worker.env
sudo nano /etc/ai-platform/rustfs-client.env   # copy keys from head rustfs.env or k8s secret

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
- **ngrok / Cloudflare (host only):** ingress to `:8088` only — not Ray cluster networking.

---

## Tests (developer host)

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -e '.[api]'
PYTHONPATH=src python -m unittest discover -s tests -v
bash -n setup/shared/*.sh setup/shared/lib/*.sh setup/main-server/*.sh \
  setup/laptop-worker/*.sh setup/kubernetes/*.sh scripts/host-stack.sh scripts/k8s-control.sh
```

---

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Ray missing / not running | venv or host-stack | Re-run phase 12; `host-stack.sh status ray` |
| Docker GPU fails | no NVIDIA toolkit | install toolkit; `docker run --gpus all` |
| Inference CUDA 13 error | driver too old | CUDA 13-capable driver |
| GPU already busy | host-stack **and** k8s inference | `host-stack.sh down` or scale k8s inference to 0 |
| K8s inference ImagePull / API ImagePullBackOff | API image not in containerd | re-run phase 33 |
| Prometheus `vllm` DOWN while using SGLang | expected (host monitoring) | only one engine runs |
| Permission denied under `/var/lib/ai-platform` | user not in group | `usermod -aG ai-platform $USER` + re-login |
| RustFS permission denied | data dir not uid 10001 | re-run phase 13 (host) or check fsGroup (k8s) |
| Chat is a long “Thinking Process” | Qwen3.5 thinking | `"chat_template_kwargs":{"enable_thinking":false}` |
| GET `/v1/chat/completions` → 405 | method | use **POST** |
| POST without key → 401 | expected | Bearer token from env or k8s Secret |
| API import error after disk move | stale editable install | re-run host phase 15 |

---

## Docs

| Doc | Purpose |
| --- | --- |
| `docs/operations/kubernetes.md` | MicroK8s primary path |
| `docs/operations/main-server.md` | Direct-install fallback: config, host-stack, RustFS |
| `docs/operations/monitoring.md` | Host Prometheus/Grafana (not k8s) |
| `docs/operations/laptop-worker.md` | Laptop runbook (host Ray head) |
| `examples/main-server/remote-api.http` | Sample HTTP calls |

## What is next

1. Finish Kubernetes bring-up on this MicroK8s node (`setup/kubernetes/30`–`36`)
2. Optional host tunnels; k8s tunnel pods not built yet
3. Laptop worker join + small AWQ model sync
4. Training jobs that write to RustFS
5. GPU Ray workers only after scaling inference to 0 replicas
