# Two-Node Local Ray Platform

Local-first distributed AI **inference + training** with Ray across two Ubuntu 24.04 GPU machines. Single-node inference on the main server is enough; the laptop worker is optional.

| Node | OS | GPU | Role |
| --- | --- | --- | --- |
| **Main server** | Ubuntu 24.04 | NVIDIA RTX PRO 4500 (32 GB) | Ray head, RustFS (S3), control API, Docker vLLM or SGLang, optional Prometheus/Grafana, optional tunnels |
| **Laptop worker** | Ubuntu 24.04 | NVIDIA GeForce RTX 4060 Laptop (8 GB) | Ray worker (join after the main server is verified) |

> **Status:** Ray head, RustFS, FastAPI control plane, and Docker LLM inference (default **vLLM**, selectable **SGLang**) for `unsloth/Qwen3.5-9B`. Optional private Prometheus/Grafana. Laptop install is prepared but not required for single-node chat.

Kubernetes/KubeRay is a later migration path.

## What’s new

Uncommitted working-tree update (not yet on `origin/main`):

| Area | Change |
| --- | --- |
| **Inference** | Native `serve_vllm_local.py` removed. LLM runs in Docker: default **vLLM** (`vllm/vllm-openai:v0.34.0`), selectable **SGLang**. One GPU owner (`Conflicts=`). Phase 19 pulls the image; no `pip install vllm`. |
| **Object store** | **RustFS** replaces MinIO (`rustfs/rustfs:1.0.1`). S3 `:9000` (LAN), console `127.0.0.1:9001`. Buckets: `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks`. Old `13-install-minio.sh` / `21-configure-minio-client.sh` delegate to RustFS. |
| **Monitoring** | Optional phase 20: Prometheus / Grafana / DCGM / node-exporter, loopback only. |
| **Control API** | `/health` reports `inference_engine`. `INFERENCE_ENGINE` + image pins in `main-server.env`. |
| **service-control** | Core: `ray-head`, `api`, `vllm`, `rustfs`. Optional: `sglang`, `monitoring`, tunnels, worker. Do not `start all`. |
| **Docs** | README is setup → config → use. Superpowers design/plan removed. |

Models still live on disk and sync with rsync. RustFS is artifacts only.

---

## Architecture

```text
Remote client (optional)
  -> ngrok or Cloudflare Tunnel   (only 127.0.0.1:8088)
  -> FastAPI control API          (Bearer REMOTE_API_KEY)
  -> Docker LLM engine            (127.0.0.1:8000, vllm | sglang)
  -> private Ray cluster
       main server: RTX PRO 4500
       laptop:      RTX 4060 (later)
  -> RustFS S3                    (:9000 LAN, console 127.0.0.1:9001)
  -> optional Prometheus/Grafana  (127.0.0.1:9090 / :3000)
```

**Never tunnel:** Ray GCS/dashboard, RustFS, inference `:8000`, Prometheus/Grafana/DCGM/node-exporter.

**May tunnel (after auth):** FastAPI `:8088` only.

| Port | Service | Bind |
| --- | --- | --- |
| 8088 | FastAPI control API | `127.0.0.1` (tunnel target) |
| 8000 | vLLM or SGLang (one at a time) | `127.0.0.1` |
| 6379 / 8265 | Ray GCS / dashboard | private / localhost |
| 9000 / 9001 | RustFS S3 / console | LAN / localhost |
| 9090 / 3000 | Prometheus / Grafana | localhost, optional |
| 9100 / 9400 | node-exporter / DCGM | localhost, optional |

### Models

| Profile | Node | Hugging Face ID | Notes |
| --- | --- | --- | --- |
| Main inference | Main server | `unsloth/Qwen3.5-9B` | BF16, text-only, 4K, ~27+ GiB free VRAM |
| Laptop worker | Laptop | `cyankiwi/Qwen3.5-2B-AWQ-4bit` | AWQ 4-bit; 8 GB cannot host the 9B BF16 model |

Weights live on disk and sync with **rsync**. RustFS holds **artifacts** (`datasets`, `runs`, `checkpoints`, `releases`, `benchmarks`), not the live model.

---

## Prerequisites (main server)

- Ubuntu 24.04, sudo
- NVIDIA driver with `nvidia-smi` (CUDA 13-capable for current vLLM 0.34 / SGLang images)
- Docker Engine + NVIDIA Container Toolkit (`docker run --gpus all` works)
- Disk: model ~20 GB + images/venv ~15–40 GB

```bash
cd /path/to/Distribution-AI-Training-inference-Serving-Ray-framework
```

Every installer accepts `--dry-run`:

```bash
sudo ./setup/main-server/13-install-rustfs.sh --dry-run
```

Prefer a root sudo session so password prompts are easy.

---

## 1. Setup — main server (in order)

### 1.1 Shared base

```bash
sudo ./setup/shared/00-preflight.sh
sudo ./setup/shared/01-install-base-tools.sh
sudo ./setup/shared/03-install-python-runtime.sh
sudo ./setup/shared/05-configure-platform-directories.sh
sudo usermod -aG ai-platform "$USER"
newgrp ai-platform   # or log out/in
ls -ld /opt/ai-platform /var/lib/ai-platform/models
```

Fixed paths (env overrides are ignored): `/opt/ai-platform`, `/etc/ai-platform`, `/var/lib/ai-platform/{models,artifacts,logs,rustfs}`, `/var/cache/ai-platform`. Group: `ai-platform`.

### 1.2 Hostname, Ray, RustFS, rsync, API

```bash
sudo ./setup/main-server/10-configure-ray-head-mdns.sh
hostname   # expect: ray-head

sudo ./setup/main-server/12-start-ray-head.sh
systemctl is-active ai-platform-ray-head.service
sudo /opt/ai-platform/venv/bin/ray status    # 1 node, GPU=1
# dashboard: http://127.0.0.1:8265

sudo ./setup/main-server/13-install-rustfs.sh
docker ps --filter name=ai-platform-rustfs
curl -fsS http://127.0.0.1:9000/health

sudo ./setup/main-server/14-configure-model-rsync-source.sh   # ai-sync user for laptop later

sudo ./setup/main-server/15-install-platform-api.sh
```

Phase 13 creates `/etc/ai-platform/rustfs.env` (access/secret, mode 0640), starts `ai-platform-rustfs`, and creates buckets. Console: http://127.0.0.1:9001 (loopback only).

### 1.3 Required config before inference

```bash
sudo nano /etc/ai-platform/main-server.env
```

Set at least:

```dotenv
REMOTE_API_KEY=<openssl rand -hex 32>
INFERENCE_ENGINE=vllm
INFERENCE_UPSTREAM=http://127.0.0.1:8000
# optional: HF_TOKEN=...  VLLM_IMAGE=...  SGLANG_IMAGE=...
```

Template: `examples/main-server/platform.env.example`. Then:

```bash
sudo systemctl restart ai-platform-api.service
curl -sS http://127.0.0.1:8088/health
# {"status":"ok","inference_engine":"vllm"}
```

POST without a bearer token must return **401**.

### 1.4 Download model and start Docker inference

Needs Docker GPU. Default engine is vLLM. For SGLang, set `INFERENCE_ENGINE=sglang` in `main-server.env` first.

```bash
sudo ./setup/main-server/19-download-and-serve-model.sh
journalctl -u ai-platform-vllm.service -f
# or: journalctl -u ai-platform-sglang.service -f
```

Waits: download `unsloth/Qwen3.5-9B` if missing, pull `vllm/vllm-openai:v0.34.0` (or SGLang), enable one systemd unit on `127.0.0.1:8000`. First load can take several minutes.

```bash
curl -sS http://127.0.0.1:8000/v1/models
sudo ./setup/main-server/18-verify-main-server.sh
```

### 1.5 Optional

```bash
sudo ./setup/main-server/20-install-monitoring.sh     # Prometheus :9090, Grafana :3000
# tunnels — pick one, forward only 127.0.0.1:8088
sudo ./setup/main-server/16-install-ngrok.sh
sudo ./setup/main-server/17-install-cloudflared.sh
```

Details: `docs/operations/monitoring.md`.

---

## 2. Config reference

Git has only `examples/**/*.example`. Live secrets are `/etc/ai-platform/*.env`, mode `0640`, owner `root:ai-platform`.

| File | Created by | Purpose |
| --- | --- | --- |
| `/etc/ai-platform/main-server.env` | phase 15 (from `platform.env.example`) | API key, engine, model, images |
| `/etc/ai-platform/rustfs.env` | phase 13 | S3 access/secret (do not tunnel) |
| `/etc/ai-platform/monitoring.env` | phase 20 | Grafana password, Prometheus retention |
| `/etc/ai-platform/laptop-worker.env` | laptop copy | Ray discovery + small model |
| `/etc/ai-platform/rustfs-client.env` | laptop copy | S3 endpoint + shared keys |

**`main-server.env` (required vs optional)**

| Key | Required | Default / notes |
| --- | --- | --- |
| `REMOTE_API_KEY` | yes | empty until you set it; API returns 401 if unset |
| `INFERENCE_ENGINE` | no | `vllm` or `sglang` |
| `INFERENCE_UPSTREAM` | no | `http://127.0.0.1:8000` |
| `MODEL_ID` / `MODEL_PATH` | no | `unsloth/Qwen3.5-9B` |
| `MAX_MODEL_LEN` | no | `4096` |
| `GPU_MEMORY_UTILIZATION` | no | `0.90` |
| `VLLM_IMAGE` | no | `vllm/vllm-openai:v0.34.0` |
| `SGLANG_IMAGE` | no | `lmsysorg/sglang:latest` |
| `HF_TOKEN` | no | first model download only |
| `REMOTE_API_HOST` / `PORT` | no | `127.0.0.1` / `8088` |

After editing `main-server.env`: `sudo systemctl restart ai-platform-api.service`. Engine switch also needs the matching systemd unit (below).

---

## 3. Use

### Services

```bash
./scripts/service-control.sh list
./scripts/service-control.sh status
./scripts/service-control.sh status api vllm rustfs

sudo ./scripts/service-control.sh enable                 # core: ray-head, api, vllm, rustfs
sudo ./scripts/service-control.sh enable sglang          # stops vLLM (GPU exclusive)
sudo ./scripts/service-control.sh enable vllm            # stops SGLang
sudo ./scripts/service-control.sh enable monitoring      # optional
sudo ./scripts/service-control.sh stop vllm              # free the GPU
sudo ./scripts/service-control.sh restart api

./scripts/service-control.sh logs vllm
./scripts/service-control.sh logs api rustfs
```

Do **not** `start all` — that tries optional tunnels and both engines. Enable optional services by name.

| Service | Type | Core |
| --- | --- | --- |
| `ray-head` | systemd | yes |
| `api` | systemd | yes |
| `vllm` | systemd + Docker | yes (default engine) |
| `sglang` | systemd + Docker | no (alternate) |
| `rustfs` | docker compose | yes |
| `monitoring` | docker compose | no |
| `ngrok` / `cloudflared` / `worker` | systemd | no |

### Chat

Control API (bearer key):

```bash
KEY=$(sudo grep '^REMOTE_API_KEY=' /etc/ai-platform/main-server.env | cut -d= -f2-)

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

Direct engine (localhost, no key):

```bash
curl -sS http://127.0.0.1:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "unsloth/Qwen3.5-9B",
    "messages": [{"role":"user","content":"Say hello in one short sentence."}],
    "max_tokens": 64,
    "chat_template_kwargs": {"enable_thinking": false}
  }'
```

Use **POST**. Qwen3.5 thinking mode is long unless `enable_thinking` is false. Samples: `examples/main-server/remote-api.http`.

### Switch engine

```bash
sudo nano /etc/ai-platform/main-server.env   # INFERENCE_ENGINE=sglang  or  vllm
sudo systemctl restart ai-platform-api.service
sudo ./scripts/service-control.sh enable sglang   # or enable vllm
```

### RustFS (S3 artifacts)

```bash
curl -fsS http://127.0.0.1:9000/health
# console (loopback): http://127.0.0.1:9001
sudo grep -E '^RUSTFS_ACCESS_KEY=|^RUSTFS_SECRET_KEY=' /etc/ai-platform/rustfs.env
```

Buckets: `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks`. Training job routes on the API are still stubs; RustFS is ready for jobs that speak S3. Never forward `:9000` or `:9001` through a tunnel.

---

## 4. Laptop worker (after the main server is stable)

Shared phases 0/1/3/5, then:

```bash
sudo cp examples/laptop-worker/worker.env.example /etc/ai-platform/laptop-worker.env
sudo cp examples/laptop-worker/rustfs-client.env.example /etc/ai-platform/rustfs-client.env
sudo nano /etc/ai-platform/laptop-worker.env
sudo nano /etc/ai-platform/rustfs-client.env   # copy keys from head rustfs.env

sudo ./setup/laptop-worker/21-configure-rustfs-client.sh
sudo MODEL_SYNC_SOURCE='ai-sync@ray-head.local:' ./setup/laptop-worker/22-sync-models.sh
sudo ./setup/laptop-worker/23-discover-and-join-ray.sh
sudo ./setup/laptop-worker/24-verify-laptop-worker.sh
```

Discovery: `RAY_HEAD_ADDRESS` → Tailscale host → `ray-head.local`. Full runbook: `docs/operations/laptop-worker.md`.

---

## Networking

- **Home LAN:** `ray-head.local` if mDNS/peer traffic is allowed.
- **Office / client-isolated Wi‑Fi:** set `RAY_HEAD_ADDRESS=ip:6379` (or Tailscale/WireGuard). Do not rely on mDNS.
- **ngrok / Cloudflare:** application ingress to `:8088` only — not Ray cluster networking.

---

## Tests (developer host)

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -e '.[api]'
PYTHONPATH=src python -m unittest discover -s tests -v
bash -n setup/shared/*.sh setup/shared/lib/*.sh setup/main-server/*.sh setup/laptop-worker/*.sh
```

---

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Ray unit exit 127 | `ray` not on PATH | Re-run phase 12; unit uses `/opt/ai-platform/venv/bin/ray` |
| Docker GPU fails | no NVIDIA toolkit / `gpus all` | install toolkit; `docker info` should mention nvidia or CDI |
| Inference CUDA 13 error | driver too old | CUDA 13-capable driver for vLLM 0.34 / SGLang |
| vLLM killed mid-load | short stop timeout | units use long `TimeoutStartSec` / `TimeoutStopSec` |
| Prometheus `vllm` DOWN while using SGLang | expected | only one engine runs |
| Permission denied under `/var/lib/ai-platform` | user not in group | `usermod -aG ai-platform $USER` + re-login |
| RustFS container permission denied | data dir not uid 10001 | re-run phase 13 (it `chown`s) |
| Chat is a long “Thinking Process” | Qwen3.5 thinking | `"chat_template_kwargs":{"enable_thinking":false}` |
| GET `/v1/chat/completions` → 405 | method | use **POST** |
| POST without key → 401 | expected | `Authorization: Bearer $REMOTE_API_KEY` |
| API import / missing package after disk move | editable install path stale | re-run phase 15 from this repo |

Daily ops, env-key detail, and reinstall on an existing box: `docs/operations/main-server.md`.

---

## Docs

| Doc | Purpose |
| --- | --- |
| `docs/operations/main-server.md` | Config keys, daily ops, RustFS, reinstall |
| `docs/operations/monitoring.md` | Private Prometheus/Grafana |
| `docs/operations/laptop-worker.md` | Laptop runbook |
| `examples/main-server/remote-api.http` | Sample HTTP calls |

## What is next

1. Optional tunnels for remote API access
2. Optional phase 20 monitoring
3. Laptop worker join + small AWQ model sync
4. Training queue / LoRA smoke jobs that write to RustFS
5. Later: K3s + KubeRay (not required for local inference)
