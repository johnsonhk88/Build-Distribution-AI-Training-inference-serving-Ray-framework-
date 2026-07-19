# Laptop Worker Operations (step-by-step)

Hardware target: **Ubuntu 24.04**, **RTX 4060 Laptop 8 GB**.

Install and verify the **main server** first (Ray head + models + MinIO).

## Why a different model

The main server 9B BF16 checkpoint does **not** fit in 8 GB VRAM.  
Laptop first profile: `cyankiwi/Qwen3.5-2B-AWQ-4bit`.

## Install order

| Step | Script |
| --- | --- |
| 0–5 | Same shared scripts as main server |
| 21 | `setup/laptop-worker/21-configure-minio-client.sh` |
| 22 | `setup/laptop-worker/22-sync-models.sh` |
| 23 | `setup/laptop-worker/23-discover-and-join-ray.sh` |
| 24 | `setup/laptop-worker/24-verify-laptop-worker.sh` |

```bash
cd /path/to/repo
sudo ./setup/shared/00-preflight.sh
sudo ./setup/shared/01-install-base-tools.sh
sudo ./setup/shared/03-install-python-runtime.sh
sudo ./setup/shared/05-configure-platform-directories.sh
sudo usermod -aG ai-platform "$USER"
newgrp ai-platform

sudo cp examples/laptop-worker/worker.env.example /etc/ai-platform/laptop-worker.env
sudo cp examples/laptop-worker/minio-client.env.example /etc/ai-platform/minio-client.env
sudo nano /etc/ai-platform/laptop-worker.env
sudo nano /etc/ai-platform/minio-client.env
```

### Discovery settings (`laptop-worker.env`)

```dotenv
# Prefer explicit when DHCP changes or office Wi‑Fi blocks mDNS
RAY_HEAD_ADDRESS=192.168.1.217:6379
# or leave empty and use:
# RAY_HEAD_TAILSCALE_HOST=...
# fallback: ray-head.local

LAPTOP_MODEL_ID=cyankiwi/Qwen3.5-2B-AWQ-4bit
MODEL_SYNC_SOURCE=ai-sync@ray-head.local:
MODEL_SYNC_SSH_IDENTITY=/etc/ai-platform/ssh/id_ed25519
```

Discovery order in code: `RAY_HEAD_ADDRESS` → Tailscale host → `ray-head.local`.

### SSH key for model sync

On laptop:

```bash
sudo mkdir -p /etc/ai-platform/ssh
sudo ssh-keygen -t ed25519 -f /etc/ai-platform/ssh/id_ed25519 -N ''
sudo cat /etc/ai-platform/ssh/id_ed25519.pub
```

On main server, append that pubkey to `/var/lib/ai-sync/.ssh/authorized_keys`  
(ideally with `command="rrsync -ro /var/lib/ai-platform/models",...`).

### Join cluster

```bash
sudo ./setup/laptop-worker/21-configure-minio-client.sh
sudo MODEL_SYNC_SOURCE='ai-sync@ray-head.local:' ./setup/laptop-worker/22-sync-models.sh
sudo ./setup/laptop-worker/23-discover-and-join-ray.sh
sudo ./setup/laptop-worker/24-verify-laptop-worker.sh
```

On main server:

```bash
sudo /opt/ai-platform/venv/bin/ray status
# expect 2 nodes when laptop is connected
```

## Security

- No public tunnels on the laptop
- MinIO credentials LAN-only
- Worker never starts Ray `--head`

## Service management

The `scripts/service-control.sh` script works on the laptop for the worker service:

```bash
# check worker status
./scripts/service-control.sh list

# start/stop/enable/disable the worker
sudo ./scripts/service-control.sh start worker
sudo ./scripts/service-control.sh stop worker
sudo ./scripts/service-control.sh enable worker
sudo ./scripts/service-control.sh disable worker

# tail worker logs
./scripts/service-control.sh logs worker
```
