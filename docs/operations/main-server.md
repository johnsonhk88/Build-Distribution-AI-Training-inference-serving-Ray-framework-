# Main Server Operations (step-by-step)

Hardware target: **Ubuntu 24.04**, **NVIDIA RTX PRO 4500 32 GB**.

Verified path includes Ray head, MinIO, FastAPI control API, and local vLLM for `unsloth/Qwen3.5-9B`.

## Quick checklist

```bash
# one-line overview
./scripts/service-control.sh list

# or individually
systemctl is-active ai-platform-ray-head.service
systemctl is-active ai-platform-api.service
systemctl is-active ai-platform-vllm.service
curl -sS http://127.0.0.1:8088/health
curl -sS http://127.0.0.1:8000/v1/models
sudo /opt/ai-platform/venv/bin/ray status
docker ps --filter name=minio
```

## Install order (do not skip)

| Step | Script | What it does |
| --- | --- | --- |
| 0 | `setup/shared/00-preflight.sh` | Ubuntu/root/apt checks |
| 1 | `setup/shared/01-install-base-tools.sh` | curl, git, rsync, avahi, build-essential, python3-dev |
| 3 | `setup/shared/03-install-python-runtime.sh` | python3, pip, venv |
| 5 | `setup/shared/05-configure-platform-directories.sh` | fixed `/opt`, `/etc`, `/var/lib` platform trees + `ai-platform` group |
| 10 | `setup/main-server/10-configure-ray-head-mdns.sh` | hostname `ray-head`, Avahi |
| 12 | `setup/main-server/12-start-ray-head.sh` | platform venv + Ray + systemd head |
| 13 | `setup/main-server/13-install-minio.sh` | MinIO + buckets + `/etc/ai-platform/minio.env` |
| 14 | `setup/main-server/14-configure-model-rsync-source.sh` | `ai-sync` user for laptop rsync |
| 15 | `setup/main-server/15-install-platform-api.sh` | FastAPI control plane |
| — | edit `/etc/ai-platform/main-server.env` | set `REMOTE_API_KEY` |
| 19 | `setup/main-server/19-download-and-serve-model.sh` | HF download + vLLM unit |
| 18 | `setup/main-server/18-verify-main-server.sh` | smoke checks |
| 16/17 | optional tunnel installers | ngrok or cloudflared → `127.0.0.1:8088` only |

Always:

```bash
sudo ./setup/.../script.sh --dry-run   # optional preview
sudo ./setup/.../script.sh
```

## Fixed paths

```text
/opt/ai-platform                 # venv, app copy
/opt/ai-platform/venv            # Ray, vLLM, API deps
/etc/ai-platform                 # env files (secrets)
/var/lib/ai-platform/models      # model weights
/var/lib/ai-platform/artifacts
/var/lib/ai-platform/logs
/var/lib/ai-platform/minio       # MinIO data
/var/cache/ai-platform
/var/lib/ai-sync                 # rsync user home
```

Path overrides via environment are **ignored** for safety.

## After phase 5: group membership

```bash
sudo usermod -aG ai-platform "$USER"
newgrp ai-platform
```

## Secrets

| File | Purpose |
| --- | --- |
| `/etc/ai-platform/main-server.env` | `REMOTE_API_KEY`, model settings, optional `HF_TOKEN`, `NGROK_AUTHTOKEN` |
| `/etc/ai-platform/minio.env` | MinIO root credentials (lab shared; keep LAN-only) |

Template: `examples/main-server/platform.env.example`.

Generate a key:

```bash
openssl rand -hex 32
sudo nano /etc/ai-platform/main-server.env
sudo systemctl restart ai-platform-api.service
```

## Model profile (main)

- Repo: `unsloth/Qwen3.5-9B`
- Path: `/var/lib/ai-platform/models/unsloth/Qwen3.5-9B`
- Mode: text-only (`--language-model-only`)
- Context: 4096
- GPU memory util: 0.90
- Typical VRAM after load: ~30 GiB on 32 GB card

## Chat examples

Control API (requires bearer key):

```bash
KEY=$(sudo grep '^REMOTE_API_KEY=' /etc/ai-platform/main-server.env | cut -d= -f2-)
curl -sS http://127.0.0.1:8088/v1/chat/completions \
  -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' \
  -d '{
    "model":"unsloth/Qwen3.5-9B",
    "messages":[{"role":"user","content":"Say hello in one short sentence."}],
    "max_tokens":64,
    "chat_template_kwargs":{"enable_thinking":false}
  }'
```

Direct vLLM (localhost only):

```bash
curl -sS http://127.0.0.1:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model":"unsloth/Qwen3.5-9B",
    "messages":[{"role":"user","content":"Say hello in one short sentence."}],
    "max_tokens":64,
    "chat_template_kwargs":{"enable_thinking":false}
  }'
```

## Service management

Primary interface: `scripts/service-control.sh` (see `README.md` for full usage).

```bash
# overview of all services
./scripts/service-control.sh list

# start/stop
sudo ./scripts/service-control.sh stop all
sudo ./scripts/service-control.sh start all

# disable auto-start on boot
sudo ./scripts/service-control.sh disable ray-head api vllm minio

# enable core services
sudo ./scripts/service-control.sh enable

# tail vLLM / API logs
./scripts/service-control.sh logs vllm
./scripts/service-control.sh logs api

# dry-run preview
./scripts/service-control.sh --dry-run stop all
```

### Raw systemctl (fallback)

```bash
sudo systemctl status ai-platform-ray-head.service
sudo systemctl status ai-platform-api.service
sudo systemctl status ai-platform-vllm.service

sudo journalctl -u ai-platform-vllm.service -f
sudo journalctl -u ai-platform-api.service -n 50 --no-pager
```

Reload unit after repo unit file changes:

```bash
sudo install -m 0644 deploy/systemd/ai-platform-vllm.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl restart ai-platform-vllm.service
```

## Troubleshooting

| Issue | Fix |
| --- | --- |
| `ray: command not found` in unit | Re-run phase 12; unit must call `/opt/ai-platform/venv/bin/ray` |
| vLLM `Python.h` missing | `sudo apt-get install -y build-essential python3-dev python3.12-dev` then restart vLLM |
| vLLM killed on stop during load | Longer stop timeout in unit; avoid restarting mid first-load |
| Permission denied under `/var/lib/ai-platform` | Add user to `ai-platform` group |
| Thinking-mode long answers | `"chat_template_kwargs":{"enable_thinking":false}` |
| API 401 | Missing/wrong `Authorization: Bearer ...` |
| API 405 on chat URL | Use POST, not GET |

## Laptop sync prep

1. On laptop: create key `/etc/ai-platform/ssh/id_ed25519`
2. On main: append public key to `/var/lib/ai-sync/.ssh/authorized_keys`
3. Prefer forced command: `rrsync -ro /var/lib/ai-platform/models`

See `docs/operations/laptop-worker.md`.
