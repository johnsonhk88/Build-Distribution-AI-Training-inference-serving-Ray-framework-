# Two-Node Local Ray Platform

Local-first distributed AI **inference + training** with Ray across two Ubuntu 24.04 GPU machines.

| Node | OS | GPU | Role |
| --- | --- | --- | --- |
| **Main server** | Ubuntu 24.04 | NVIDIA RTX PRO 4500 (32 GB) | Ray head, MinIO, control API, vLLM inference, optional tunnels |
| **Laptop worker** | Ubuntu 24.04 | NVIDIA GeForce RTX 4060 Laptop (8 GB) | Ray worker (join after main server is verified) |

> **Status (verified on main server):** Ray head, MinIO, FastAPI control plane, and local vLLM serving `unsloth/Qwen3.5-9B` are running. Laptop worker install is prepared but not required for single-node inference.

This replaces the earlier K3s/KubeRay draft. Kubernetes/KubeRay remains a later migration path after the local two-node path is stable.

---

## Architecture (first version)

```text
Remote client (optional)
  -> ngrok or Cloudflare Tunnel  (only 127.0.0.1:8088)
  -> FastAPI control API         (auth: Bearer REMOTE_API_KEY)
  -> local vLLM                  (127.0.0.1:8000)
  -> private Ray cluster
       main server: RTX PRO 4500
       laptop:      RTX 4060 (later)
```

**Private (never tunnel):**

| Port | Service |
| --- | --- |
| 6379 | Ray GCS |
| 8265 | Ray dashboard (bound to localhost) |
| 9000/9001 | MinIO API / console |
| 8000 | vLLM (localhost only) |

**Public-capable (after auth):**

| Port | Service |
| --- | --- |
| 8088 | FastAPI control API (`127.0.0.1` bind; tunnel forwards here) |

---

## Models

| Profile | Node | Hugging Face ID | Notes |
| --- | --- | --- | --- |
| Main inference | Main server | `unsloth/Qwen3.5-9B` | BF16, text-only, `max_model_len=4096`, needs ~27+ GiB free VRAM |
| Laptop worker | Laptop | `cyankiwi/Qwen3.5-2B-AWQ-4bit` | AWQ 4-bit, text-only, 4K; 8 GB laptop cannot host the 9B BF16 model |

Admission checks reject wrong node role / insufficient VRAM before scheduling.

---

## Repository layout

```text
setup/
  shared/           # phases used by both machines
  main-server/      # RTX PRO 4500 head + services + model serve
  laptop-worker/    # RTX 4060 join + model sync
examples/
  main-server/      # *.env.example, tunnel configs, HTTP samples
  laptop-worker/
deploy/
  systemd/          # unit files
  minio/            # docker compose
src/ray_ai_platform/  # FastAPI control API + model profiles + auth
scripts/            # download_model.py, serve_vllm_local.py, service-control.sh
docs/
  operations/       # detailed runbooks
  superpowers/      # design + implementation plan
configs/model-profiles.yaml
```

---

## Prerequisites (main server)

- Ubuntu 24.04
- Working NVIDIA driver (`nvidia-smi` works)
- Docker (for MinIO)
- sudo access
- Enough disk for model (~20 GB) + venv/packages (~15–25 GB)

Clone / enter the repo:

```bash
cd /path/to/Distribution-AI-Training-inference-Serving-Ray-framework
```

Every installer script supports:

```bash
./setup/.../script.sh --dry-run
```

---

## Main server — step-by-step install

Run **in order**. Prefer a root sudo shell session so password prompts are easy.

### Phase 0 — Preflight

```bash
sudo ./setup/shared/00-preflight.sh
```

Checks: root, Ubuntu 24.x, `apt-get`.

### Phase 1 — Base tools

```bash
sudo ./setup/shared/01-install-base-tools.sh
```

Installs: `curl`, `git`, `rsync`, `avahi-daemon`, `jq`, `build-essential`, `python3-dev`, etc.

### Phase 3 — Python runtime packages (system)

```bash
sudo ./setup/shared/03-install-python-runtime.sh
```

Installs: `python3`, `python3-pip`, `python3-venv`.

### Phase 5 — Platform directories + group

```bash
sudo ./setup/shared/05-configure-platform-directories.sh
```

Creates fixed paths (not overridable via env):

```text
/opt/ai-platform
/etc/ai-platform
/var/lib/ai-platform
/var/lib/ai-platform/models
/var/lib/ai-platform/artifacts
/var/lib/ai-platform/logs
/var/cache/ai-platform
```

Group: `ai-platform`.

Add your login user so you can inspect paths:

```bash
sudo usermod -aG ai-platform "$USER"
newgrp ai-platform   # or log out/in
ls -ld /opt/ai-platform /var/lib/ai-platform/models
```

### Phase 10 — mDNS hostname `ray-head`

```bash
sudo ./setup/main-server/10-configure-ray-head-mdns.sh
hostname   # expect: ray-head
```

Advertises `ray-head.local` for laptop discovery on trusted LAN.

### Phase 12 — Ray head

```bash
sudo ./setup/main-server/12-start-ray-head.sh
```

- Creates `/opt/ai-platform/venv`
- Installs `ray[default]`
- Enables `ai-platform-ray-head.service`

Verify:

```bash
systemctl is-active ai-platform-ray-head.service   # active
sudo /opt/ai-platform/venv/bin/ray status          # 1 node, GPU=1
# dashboard (private): http://127.0.0.1:8265
```

### Phase 13 — MinIO (artifacts)

```bash
sudo ./setup/main-server/13-install-minio.sh
```

- Container `minio-minio-1`
- API `:9000` (LAN), console `127.0.0.1:9001`
- Buckets: `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks`
- Credentials: `/etc/ai-platform/minio.env` (mode 0640)

```bash
docker ps --filter name=minio
```

### Phase 14 — Model rsync source (for laptop later)

```bash
sudo ./setup/main-server/14-configure-model-rsync-source.sh
```

Creates system user `ai-sync` and `/var/lib/ai-sync/.ssh/authorized_keys`  
(append laptop public key when joining the worker).

### Phase 15 — Control API

```bash
sudo ./setup/main-server/15-install-platform-api.sh
```

Then set secrets:

```bash
sudo nano /etc/ai-platform/main-server.env
# required:
#   REMOTE_API_KEY=<long random string>
# optional:
#   HF_TOKEN=...
#   MODEL_ID=unsloth/Qwen3.5-9B
#   INFERENCE_UPSTREAM=http://127.0.0.1:8000

sudo systemctl restart ai-platform-api.service
```

Verify:

```bash
curl -sS http://127.0.0.1:8088/health
# {"status":"ok"}

curl -sS -X POST http://127.0.0.1:8088/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"x","messages":[{"role":"user","content":"hi"}]}'
# expect 401 without Authorization
```

### Phase 19 — Download model + start vLLM

```bash
sudo ./setup/main-server/19-download-and-serve-model.sh
```

This will:

1. Install `python3-dev` / build tools if needed (Triton needs `Python.h`)
2. Install `huggingface_hub` + `vllm` into `/opt/ai-platform/venv`
3. Download `unsloth/Qwen3.5-9B` → `/var/lib/ai-platform/models/unsloth/Qwen3.5-9B`
4. Enable `ai-platform-vllm.service` on `127.0.0.1:8000`

First model load can take several minutes (weights + CUDA graphs).

Watch:

```bash
journalctl -u ai-platform-vllm.service -f
```

When ready:

```bash
curl -sS http://127.0.0.1:8000/v1/models
```

### Phase 18 — Verify main server

```bash
sudo ./setup/main-server/18-verify-main-server.sh
```

### End-to-end chat via control API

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

Direct vLLM (local only, no API key):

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

---

## Optional: remote tunnels (after API works)

Choose **one** provider. Both must forward **only** to `127.0.0.1:8088`.

```bash
sudo ./setup/main-server/16-install-ngrok.sh
# edit /etc/ai-platform/ngrok.yml and set NGROK_AUTHTOKEN
# sudo systemctl enable --now ai-platform-ngrok

# or
sudo ./setup/main-server/17-install-cloudflared.sh
# place tunnel credentials under /etc/cloudflared/
# enable Cloudflare Access on the hostname
# sudo systemctl enable --now ai-platform-cloudflared
```

Examples: `examples/main-server/ngrok.yml.example`, `cloudflared-config.yml.example`.

---

## Laptop worker — step-by-step (after main server is stable)

1. Install shared phases 0/1/3/5 on the laptop.
2. Configure MinIO client + sync the **small** model only.
3. Discover Ray head and join as worker.

```bash
sudo ./setup/shared/00-preflight.sh
sudo ./setup/shared/01-install-base-tools.sh
sudo ./setup/shared/03-install-python-runtime.sh
sudo ./setup/shared/05-configure-platform-directories.sh
sudo usermod -aG ai-platform "$USER"

# copy examples and fill secrets
sudo cp examples/laptop-worker/worker.env.example /etc/ai-platform/laptop-worker.env
sudo nano /etc/ai-platform/laptop-worker.env

sudo ./setup/laptop-worker/21-configure-minio-client.sh

# after SSH key is authorized on main server ai-sync user:
sudo MODEL_SYNC_SOURCE='ai-sync@ray-head.local:' \
  ./setup/laptop-worker/22-sync-models.sh

# discovery order: RAY_HEAD_ADDRESS -> Tailscale host -> ray-head.local
sudo ./setup/laptop-worker/23-discover-and-join-ray.sh
sudo ./setup/laptop-worker/24-verify-laptop-worker.sh
```

Details: `docs/operations/laptop-worker.md`.

---

## Service management

Use the `service-control.sh` script to inspect and control all platform services:

```bash
# list all services with type, status, and auto-start state
./scripts/service-control.sh list

# show detailed status (syntax: service or "all")
./scripts/service-control.sh status
./scripts/service-control.sh status api vllm

# start/stop/restart (requires sudo for state changes)
sudo ./scripts/service-control.sh start vllm
sudo ./scripts/service-control.sh stop all
sudo ./scripts/service-control.sh restart api

# enable/disable auto-start on boot
sudo ./scripts/service-control.sh enable                 # core only: ray-head, api, vllm, minio
sudo ./scripts/service-control.sh enable ngrok           # optional service explicitly
sudo ./scripts/service-control.sh disable ray-head api vllm minio

# tail logs
./scripts/service-control.sh logs vllm
./scripts/service-control.sh logs api minio

# preview without executing
./scripts/service-control.sh --dry-run stop all
```

### Service reference

| Service | Type | Unit / Backend | Core |
|---------|------|---------------|------|
| `ray-head` | systemd | `ai-platform-ray-head.service` | Yes |
| `api` | systemd | `ai-platform-api.service` | Yes |
| `vllm` | systemd | `ai-platform-vllm.service` | Yes |
| `minio` | docker | `docker compose` | Yes |
| `ngrok` | systemd | `ai-platform-ngrok.service` | No |
| `cloudflared` | systemd | `ai-platform-cloudflared.service` | No |
| `worker` | systemd | `ai-platform-ray-worker.service` | No |

Core services are auto-enabled by `enable` with no arguments. Optional services (tunnels, worker) must be enabled explicitly by name.

For raw `systemctl` commands and unit reload instructions, see `docs/operations/main-server.md`.

---

## Secrets policy

- Git contains only `examples/**/*.example` (empty placeholders).
- Real secrets live under `/etc/ai-platform/` with mode `0640`, owner `root:ai-platform`.
- Never commit `.env`, MinIO passwords, HF tokens, or tunnel credentials.

---

## Networking notes

- **Home LAN:** mDNS `ray-head.local` works if peer traffic is allowed.
- **Office / client-isolated Wi‑Fi:** do not rely on mDNS; use `RAY_HEAD_ADDRESS=ip:6379` or approved Tailscale/WireGuard.
- **ngrok / Cloudflare:** application ingress only — not Ray cluster networking.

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

## Troubleshooting (lessons from first main-server bring-up)

| Symptom | Cause | Fix |
| --- | --- | --- |
| Ray unit exit 127 | `ray` not on PATH | Phase 12 installs Ray into `/opt/ai-platform/venv` and unit uses full path |
| vLLM: `Python.h: No such file` | missing headers | `sudo apt-get install -y build-essential python3-dev python3.12-dev` then restart vLLM |
| vLLM stop killed mid-load | short systemd stop timeout | unit uses longer `TimeoutStartSec` / `TimeoutStopSec` |
| Permission denied on `/var/lib/ai-platform/...` | user not in `ai-platform` | `sudo usermod -aG ai-platform $USER` + re-login/`newgrp` |
| Chat is long “Thinking Process” | Qwen3.5 thinking mode | pass `"chat_template_kwargs":{"enable_thinking":false}` |
| GET `/v1/chat/completions` → 405 | method | use **POST** |
| POST without key → 401 | expected | send `Authorization: Bearer $REMOTE_API_KEY` |

---

## Docs

| Doc | Purpose |
| --- | --- |
| `docs/operations/main-server.md` | Main-server runbook |
| `docs/operations/laptop-worker.md` | Laptop runbook |
| `docs/superpowers/specs/2026-07-19-two-node-ray-platform-design.md` | Design |
| `docs/superpowers/plans/2026-07-19-two-node-local-ray-platform.md` | Implementation plan |
| `examples/main-server/remote-api.http` | Sample HTTP calls |

---

## What is next

1. Optional tunnels (ngrok / Cloudflare) for remote API access  
2. Laptop worker join + small AWQ model sync  
3. Training queue / LoRA smoke jobs  
4. Later: K3s + KubeRay migration (not required for local single-node inference)
