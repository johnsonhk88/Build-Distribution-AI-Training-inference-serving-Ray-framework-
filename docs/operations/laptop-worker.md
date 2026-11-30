# Laptop Worker Operations

Hardware: **Ubuntu 24.04**, **RTX 4060 Laptop 8 GB**.

Install and verify the **main server** first (Ray head + models + RustFS). See `README.md`.

The laptop joins the **host Ray head** started by `host-stack.sh` (`up ray`), **not** the in-cluster KubeRay RayCluster. Keep host Ray running on the main server. Kubernetes worker join is not in this path yet.

## Why a different model

The main server 9B BF16 checkpoint does **not** fit in 8 GB VRAM.  
The laptop uses the `laptop` profile from `configs/model-profiles.yaml` (default `cyankiwi/Qwen3.5-2B-AWQ-4bit`).

Change the profile or override it in `/etc/ai-platform/laptop-worker.env`:

```dotenv
MODEL_PROFILE=laptop
# LAPTOP_MODEL_ID=org/small-model
```

**Weights** copy with rsync (`22-sync-models.sh`). **Artifacts** (datasets/runs/checkpoints) use RustFS S3 on the head — not rsync. MLflow is private to the head; use SSH/port-forward if you need the UI from the laptop.

If you customize the head registry, copy `model-profiles.yaml` to the laptop or set `LAPTOP_MODEL_ID` explicitly. The laptop does not run inference in this path; it joins Ray as a worker.

## Install order

| Step | Script |
| --- | --- |
| 0–5 | Same shared scripts as the main server |
| 21 | `setup/laptop-worker/21-configure-rustfs-client.sh` |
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
sudo cp examples/laptop-worker/rustfs-client.env.example /etc/ai-platform/rustfs-client.env
sudo nano /etc/ai-platform/laptop-worker.env
sudo nano /etc/ai-platform/rustfs-client.env
```

### Discovery (`laptop-worker.env`)

```dotenv
# Prefer explicit when DHCP changes or office Wi‑Fi blocks mDNS
RAY_HEAD_ADDRESS=192.168.1.217:6379
# or leave empty and use:
# RAY_HEAD_TAILSCALE_HOST=...
# fallback: ray-head.local

# Profile is resolved by scripts/modelctl.sh; path is derived from model_id.
MODEL_PROFILE=laptop
# Optional override:
# LAPTOP_MODEL_ID=org/small-model
MODEL_SYNC_SOURCE=ai-sync@ray-head.local:
MODEL_SYNC_SSH_IDENTITY=/etc/ai-platform/ssh/id_ed25519
```

Order in code: `RAY_HEAD_ADDRESS` → Tailscale host → `ray-head.local`.

### RustFS client (`rustfs-client.env`)

On the **main server**:

```bash
sudo grep -E '^RUSTFS_ACCESS_KEY=|^RUSTFS_SECRET_KEY=' /etc/ai-platform/rustfs.env
```

On the **laptop**, put the same keys in `/etc/ai-platform/rustfs-client.env`:

```dotenv
RUSTFS_ENDPOINT=http://ray-head.local:9000
RUSTFS_ACCESS_KEY=aiplatform
RUSTFS_SECRET_KEY=<from head rustfs.env>
```

If mDNS fails, use `http://<main-server-ip>:9000`. Never expose these keys or `:9000` through a public tunnel.

Phase 21 installs the `rc` CLI. After filling secrets:

```bash
sudo ./setup/laptop-worker/21-configure-rustfs-client.sh
sudo bash -lc 'set -a; source /etc/ai-platform/rustfs-client.env; set +a
  rc alias set platform "$RUSTFS_ENDPOINT" "$RUSTFS_ACCESS_KEY" "$RUSTFS_SECRET_KEY"
  rc bucket list platform/'
```

Expect buckets: `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks`, `mlflow`.

### SSH key for model sync

On the laptop:

```bash
sudo mkdir -p /etc/ai-platform/ssh
sudo ssh-keygen -t ed25519 -f /etc/ai-platform/ssh/id_ed25519 -N ''
sudo cat /etc/ai-platform/ssh/id_ed25519.pub
```

On the main server, append that pubkey to `/var/lib/ai-sync/.ssh/authorized_keys`  
(ideally with `command="rrsync -ro /var/lib/ai-platform/models",...`).

### Join the cluster

```bash
sudo ./setup/laptop-worker/21-configure-rustfs-client.sh
sudo MODEL_SYNC_SOURCE='ai-sync@ray-head.local:' ./setup/laptop-worker/22-sync-models.sh
sudo ./setup/laptop-worker/23-discover-and-join-ray.sh
# 23 writes /etc/ai-platform/ray-worker.env, installs host-stack.sh, and runs: host-stack.sh up worker
sudo ./setup/laptop-worker/24-verify-laptop-worker.sh
```

On the main server:

```bash
sudo /opt/ai-platform/venv/bin/ray status
# expect 2 nodes when the laptop is connected
```

## Security

- No public tunnels on the laptop
- RustFS credentials LAN-only
- Worker never starts Ray `--head`

## Service management

```bash
./scripts/host-stack.sh list
sudo ./scripts/host-stack.sh up worker
sudo ./scripts/host-stack.sh down worker
./scripts/host-stack.sh logs worker
```
