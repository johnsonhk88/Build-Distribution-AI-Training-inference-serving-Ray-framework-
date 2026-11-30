# Main Server Operations

Hardware: **Ubuntu 24.04**, **NVIDIA RTX PRO 4500 32 GB**.

Kubernetes is the **primary** path (`docs/operations/kubernetes.md`). This page is the **direct-install fallback**: config, `host-stack.sh`, RustFS, and reinstall. No systemd.

## Daily checklist (direct install only)

Kubernetes operators: `docs/operations/kubernetes.md` and `./scripts/k8s-control.sh status`.

```bash
./scripts/host-stack.sh list

curl -sS http://127.0.0.1:8088/health
curl -sS http://127.0.0.1:8000/v1/models
curl -fsS http://127.0.0.1:9000/health
sudo /opt/ai-platform/venv/bin/ray status
docker ps --filter name=ai-platform-rustfs
```

Optional monitoring: `curl -fsS http://127.0.0.1:9090/-/ready`.

## Fixed paths

```text
/opt/ai-platform                 # venv, app copy
/opt/ai-platform/venv            # Ray + API deps (not vLLM/SGLang)
/opt/ai-platform/inference       # Docker compose for vLLM/SGLang
/opt/ai-platform/rustfs          # Docker compose for RustFS
/opt/ai-platform/monitoring      # Docker compose for Prometheus/Grafana
/etc/ai-platform                 # env files (secrets)
/var/lib/ai-platform/models      # model weights (rsync source)
/var/lib/ai-platform/rustfs      # RustFS data (uid 10001)
/var/lib/ai-platform/logs
/var/lib/ai-platform/artifacts
/var/cache/ai-platform
/var/lib/ai-sync                 # rsync user home
```

Path overrides via environment are **ignored**.

## Config files

| File | Template | Purpose |
| --- | --- | --- |
| `/etc/ai-platform/main-server.env` | `examples/main-server/platform.env.example` | API, engine, model, images |
| `/etc/ai-platform/rustfs.env` | `examples/main-server/rustfs.env.example` | S3 keys (phase 13 generates if missing) |
| `/etc/ai-platform/monitoring.env` | `examples/main-server/monitoring.env.example` | Grafana password (phase 20 generates) |

Mode `0640`, owner `root:ai-platform`. Never commit real values.

### `main-server.env`

| Key | Required | Default |
| --- | --- | --- |
| `REMOTE_API_KEY` | **yes** | empty — set with `openssl rand -hex 32` |
| `INFERENCE_ENGINE` | no | `vllm` (`sglang` to switch) |
| `INFERENCE_UPSTREAM` | no | `http://127.0.0.1:8000` |
| `MODEL_ID` | no | `unsloth/Qwen3.5-9B` |
| `MODEL_PATH` | no | `/var/lib/ai-platform/models/unsloth/Qwen3.5-9B` |
| `MAX_MODEL_LEN` | no | `4096` |
| `GPU_MEMORY_UTILIZATION` | no | `0.90` |
| `SGLANG_MEM_FRACTION_STATIC` | no | `0.90` |
| `VLLM_IMAGE` | no | `vllm/vllm-openai:v0.34.0` |
| `SGLANG_IMAGE` | no | `lmsysorg/sglang:latest` |
| `HF_TOKEN` | no | first Hugging Face download |
| `REMOTE_API_HOST` / `REMOTE_API_PORT` | no | `127.0.0.1` / `8088` |
| `TRUSTED_LAN_CIDR` | no | firewall hint |
| `RAY_HEAD_TAILSCALE_HOST` | no | worker discovery |
| `NGROK_AUTHTOKEN` | no | only if using ngrok |

```bash
sudo nano /etc/ai-platform/main-server.env
sudo ./scripts/host-stack.sh restart api
```

### `rustfs.env`

| Key | Notes |
| --- | --- |
| `RUSTFS_ACCESS_KEY` | default `aiplatform` |
| `RUSTFS_SECRET_KEY` | generated hex; share with laptop over LAN only |
| `RUSTFS_IMAGE` | `rustfs/rustfs:1.0.1` |
| `RUSTFS_DATA_DIR` | `/var/lib/ai-platform/rustfs` |
| `RUSTFS_LOG_DIR` | `/var/lib/ai-platform/logs/rustfs` |

### `monitoring.env`

| Key | Notes |
| --- | --- |
| `GRAFANA_ADMIN_USER` | `admin` |
| `GRAFANA_ADMIN_PASSWORD` | generated; not `admin/admin` |
| `PROMETHEUS_RETENTION` | `30d` |
| `PROMETHEUS_RETENTION_SIZE` | `20GB` |

## Service control

No systemd and no boot autostart. Logs: `/var/lib/ai-platform/logs/*.log`.

```bash
./scripts/host-stack.sh list
./scripts/host-stack.sh status api vllm rustfs

sudo ./scripts/host-stack.sh up                 # core: ray, api, inference, rustfs
sudo ./scripts/host-stack.sh engine sglang      # stops vLLM
sudo ./scripts/host-stack.sh engine vllm
sudo ./scripts/host-stack.sh up monitoring
sudo ./scripts/host-stack.sh down vllm          # free GPU
sudo ./scripts/host-stack.sh restart api
sudo ./scripts/host-stack.sh down ray api vllm rustfs

./scripts/host-stack.sh logs vllm
./scripts/host-stack.sh logs api rustfs
./scripts/host-stack.sh --dry-run down vllm
```

Do **not** `up all` — that starts optional tunnels. `up` with no args is core only.

To drop leftover units from the old install:

```bash
sudo ./scripts/host-stack.sh down
sudo systemctl disable --now ai-platform-ray-head ai-platform-api ai-platform-vllm ai-platform-sglang 2>/dev/null || true
sudo rm -f /etc/systemd/system/ai-platform-*.service
sudo systemctl daemon-reload
```

## Inference

- Engine: `INFERENCE_ENGINE=vllm` (default) or `sglang`
- Images: `vllm/vllm-openai:v0.34.0` or `lmsysorg/sglang:latest`
- Bind: `127.0.0.1:8000` (FastAPI proxies with `INFERENCE_UPSTREAM`)
- Context 4096, GPU util 0.90, text-only (`--language-model-only` on vLLM)
- Typical VRAM after load: ~30 GiB on the 32 GB card

Switch:

```bash
sudo ./scripts/host-stack.sh engine sglang   # or: engine vllm
```

Chat examples are in `README.md` and `examples/main-server/remote-api.http`. Always POST; pass `"chat_template_kwargs":{"enable_thinking":false}` for Qwen3.5.

## RustFS

S3-compatible artifact store (MinIO replacement). Not used for model weights.

| | |
| --- | --- |
| API | `http://127.0.0.1:9000` (also LAN `:9000`) |
| Health | `curl -fsS http://127.0.0.1:9000/health` |
| Console | http://127.0.0.1:9001 (loopback; sign in with rustfs.env keys) |
| Buckets | `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks` |
| Data | `/var/lib/ai-platform/rustfs` owned by uid **10001** |

```bash
sudo grep -E '^RUSTFS_ACCESS_KEY=|^RUSTFS_SECRET_KEY=' /etc/ai-platform/rustfs.env
sudo ./scripts/host-stack.sh status rustfs
sudo ./scripts/host-stack.sh logs rustfs
```

Firewall `:9000` to the trusted LAN. **Never** tunnel 9000/9001.

Old MinIO data at `/var/lib/ai-platform/minio` is unused (on-disk format is not compatible). Leave it; do not copy it into RustFS.

## Reinstall / upgrade on an existing box

This host may still have leftover **systemd units** and a missing editable API path. From this repo:

1. Remove old units (commands above). Add `INFERENCE_ENGINE=vllm` to `/etc/ai-platform/main-server.env` if missing. Keep `REMOTE_API_KEY`.
2. Re-run **phase 15** so the API package points at this tree (`Big-Data-Disk1`, not the old disk path).
3. Re-run **phase 13** for RustFS (does not use `minio/minio`).
4. Re-run **phase 19** for Docker vLLM/SGLang (`host-stack.sh engine`, not `serve_vllm_local.py`).
5. Optional **phase 20** for host monitoring.
6. `sudo ./setup/main-server/18-verify-main-server.sh`

If you are moving to Kubernetes instead, skip 19’s running inference: download weights, `host-stack.sh down`, then `setup/kubernetes/30-preflight-k8s.sh`.

```bash
sudo ./setup/main-server/15-install-platform-api.sh
sudo ./setup/main-server/13-install-rustfs.sh
sudo ./setup/main-server/19-download-and-serve-model.sh
```

Phase 12 is only needed if Ray is missing from `/opt/ai-platform/venv`.

## Laptop sync prep

1. Laptop: `sudo ssh-keygen -t ed25519 -f /etc/ai-platform/ssh/id_ed25519 -N ''`
2. Main: append the pubkey to `/var/lib/ai-sync/.ssh/authorized_keys`
3. Prefer forced command: `rrsync -ro /var/lib/ai-platform/models`

See `docs/operations/laptop-worker.md`.

## Monitoring

Optional, loopback only: `docs/operations/monitoring.md`.

## Troubleshooting

| Issue | Fix |
| --- | --- |
| `ray: command not found` | Re-run phase 12; host-stack uses `/opt/ai-platform/venv/bin/ray` |
| Docker has no GPU | NVIDIA Container Toolkit; confirm `docker run --gpus all` |
| Inference CUDA 13 error | Upgrade the host NVIDIA driver |
| vLLM killed on stop during load | Avoid restart mid first-load; wait for `/v1/models` |
| Permission denied under `/var/lib/ai-platform` | Add user to `ai-platform` group |
| RustFS will not start | `chown 10001:10001` data/log dirs (phase 13 does this) |
| API import errors after moving the repo | Re-run phase 15 |
| Thinking-mode long answers | `"chat_template_kwargs":{"enable_thinking":false}` |
| API 401 | Missing/wrong `Authorization: Bearer ...` or empty `REMOTE_API_KEY` |
| API 405 on chat URL | Use POST, not GET |
