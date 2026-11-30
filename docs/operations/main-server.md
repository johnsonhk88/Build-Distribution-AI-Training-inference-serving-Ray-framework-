# Main Server Operations

Hardware: **Ubuntu 24.04**, **NVIDIA RTX PRO 4500 32 GB**.

Kubernetes is the **primary** path (`docs/operations/kubernetes.md`). This page is the **direct-install fallback**: config, `host-stack.sh`, model profiles, RustFS, MLflow, and reinstall. No systemd.

## Daily checklist (direct install only)

Kubernetes operators: `docs/operations/kubernetes.md` and `./scripts/k8s-control.sh status`.

```bash
./scripts/host-stack.sh list

curl -sS http://127.0.0.1:8088/health
curl -sS http://127.0.0.1:8000/v1/models
curl -fsS http://127.0.0.1:9000/health
curl -fsS http://127.0.0.1:5000/health || true   # optional MLflow
sudo /opt/ai-platform/venv/bin/ray status
docker ps --filter name=ai-platform-rustfs
```

Optional monitoring: `curl -fsS http://127.0.0.1:9090/-/ready`.

## Fixed paths

```text
/opt/ai-platform                 # venv, app copy, modelctl
/opt/ai-platform/venv            # Ray + API deps; MLflow client after phase 21
/opt/ai-platform/inference       # Docker compose + launcher
/opt/ai-platform/rustfs          # Docker compose for RustFS
/opt/ai-platform/monitoring      # Docker compose for Prometheus/Grafana
/opt/ai-platform/mlflow          # Docker compose + Dockerfile for MLflow
/etc/ai-platform                 # env files + model-profiles.yaml
/var/lib/ai-platform/models      # model weights (rsync source)
/var/lib/ai-platform/rustfs      # RustFS data (uid 10001)
/var/lib/ai-platform/mlflow      # MLflow SQLite (uid 1000)
/var/lib/ai-platform/logs
/var/lib/ai-platform/artifacts
/var/cache/ai-platform
/var/lib/ai-sync                 # rsync user home
```

Path overrides via environment are **ignored**.

## Config files

| File | Template | Purpose |
| --- | --- | --- |
| `/etc/ai-platform/model-profiles.yaml` | `configs/model-profiles.yaml` | **Live model registry** |
| `/etc/ai-platform/main-server.env` | `examples/main-server/platform.env.example` | API, profile/overrides, engine, images, MLflow URI |
| `/etc/ai-platform/rustfs.env` | `examples/main-server/rustfs.env.example` | S3 keys (phase 13 generates if missing) |
| `/etc/ai-platform/monitoring.env` | `examples/main-server/monitoring.env.example` | Grafana password (phase 20 generates) |
| `/etc/ai-platform/mlflow.env` | `examples/main-server/mlflow.env.example` | MLflow image/version/port/bucket (phase 21 generates) |

Mode `0640`, owner `root:ai-platform`. Never commit real values.

### `main-server.env`

| Key | Required | Default |
| --- | --- | --- |
| `REMOTE_API_KEY` | **yes** | empty — set with `openssl rand -hex 32` |
| `MODEL_PROFILE` | no | `main` |
| `MODEL_ID` / `MODEL_HOST_PATH` | no | profile-derived; override for ad-hoc models |
| `MODEL_REVISION` / `SERVED_MODEL_NAME` | no | HF revision / served alias |
| `MAX_MODEL_LEN` / `GPU_MEMORY_UTILIZATION` | no | profile values (default 4096 / 0.90) |
| `INFERENCE_ENGINE` | no | `vllm` (`sglang` to switch) |
| `INFERENCE_UPSTREAM` | no | `http://127.0.0.1:8000` |
| `VLLM_IMAGE` / `SGLANG_IMAGE` | no | `v0.34.0` / `lmsysorg/sglang:latest` |
| `MLFLOW_TRACKING_URI` | no | `http://127.0.0.1:5000` |
| `HF_TOKEN` | no | first Hugging Face download |
| `REMOTE_API_HOST` / `REMOTE_API_PORT` | no | `127.0.0.1` / `8088` |
| `TRUSTED_LAN_CIDR` | no | firewall hint |
| `RAY_HEAD_TAILSCALE_HOST` | no | worker discovery |
| `NGROK_AUTHTOKEN` | no | only if using ngrok |

`MODEL_HOST_PATH` is honored for the matching model. Changing `MODEL_ID` ignores a stale path and derives a new one; use `--model-path` when you intentionally want a custom path.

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

### `mlflow.env`

| Key | Notes |
| --- | --- |
| `MLFLOW_IMAGE` | `ai-platform-mlflow:local` |
| `MLFLOW_VERSION` | pinned image/client version |
| `MLFLOW_PORT` | `5000` (loopback) |
| `MLFLOW_BACKEND_STORE_URI` | `sqlite:////mlflow/mlflow.db` |
| `MLFLOW_ARTIFACT_BUCKET` | `mlflow` |
| `RUSTFS_ENDPOINT` | `http://rustfs:9000` |
| `MLFLOW_TRACKING_URI` | client URI for scripts/API |

## Model profiles

The registry is the normal source of truth for model IDs; `MODEL_ID`/`MODEL_HOST_PATH` and CLI flags remain explicit overrides. The host path is derived as `<models-dir>/<model_id>` unless the profile sets `path`.

```bash
./scripts/modelctl.sh list
./scripts/modelctl.sh show main
./scripts/modelctl.sh validate --profile main

sudo ./scripts/modelctl.sh download --profile main
sudo ./scripts/modelctl.sh download --model-id mistralai/Mistral-7B-Instruct-v0.3

# persist a selection for host-stack restarts
sudo ./scripts/modelctl.sh select --profile laptop \
  --env-file /etc/ai-platform/main-server.env
```

Add a profile by copying `configs/model-profiles.yaml` to `/etc/ai-platform/model-profiles.yaml` and editing it. Engine-specific flags are opt-in; empty parser fields mean “omit the flag”. This is what allows non-Qwen chat models to run without editing Compose or Kubernetes YAML.

```bash
sudo ./setup/main-server/19-download-and-serve-model.sh --profile main
sudo ./setup/main-server/19-download-and-serve-model.sh --download-only --profile main
sudo ./setup/main-server/19-download-and-serve-model.sh \
  --model-id mistralai/Mistral-7B-Instruct-v0.3 --engine vllm
```

`--model-id` uses the `generic` profile. Phase 19 writes the selected profile/model/path into `/etc/ai-platform/main-server.env`, so host-stack restarts keep it. Use a dedicated profile for parser flags, chat-template flags via `extra_args`, or VRAM admission.

## Service control

No systemd and no boot autostart. Logs: `/var/lib/ai-platform/logs/*.log`.

```bash
./scripts/host-stack.sh list
./scripts/host-stack.sh status api vllm rustfs mlflow

sudo ./scripts/host-stack.sh up                 # core: ray, api, inference, rustfs
sudo ./scripts/host-stack.sh engine sglang      # stops vLLM
sudo ./scripts/host-stack.sh engine vllm
sudo ./scripts/host-stack.sh engine sglang --profile laptop
sudo ./scripts/host-stack.sh engine vllm --model-id mistralai/Mistral-7B-Instruct-v0.3
sudo ./scripts/host-stack.sh up monitoring
sudo ./scripts/host-stack.sh up mlflow
sudo ./scripts/host-stack.sh down vllm          # free GPU
sudo ./scripts/host-stack.sh restart api
sudo ./scripts/host-stack.sh down ray api vllm rustfs mlflow

./scripts/host-stack.sh logs vllm
./scripts/host-stack.sh logs api rustfs mlflow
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
- Model, context length, GPU utilization, parsers: profile-driven
- One engine owns the GPU at a time; host-stack stops the other

Switch:

```bash
sudo ./scripts/host-stack.sh engine sglang   # or: engine vllm
```

Chat examples are in `README.md` and `examples/main-server/remote-api.http`. Always POST. Model-specific options such as `"chat_template_kwargs":{"enable_thinking":false}` should be added only when the model supports them; clients can send `"model": "default"` to use the configured served name.

## MLflow

Optional experiment/evaluation tracking. Private loopback only; no built-in auth.

```bash
sudo ./setup/main-server/21-install-mlflow.sh
curl -fsS http://127.0.0.1:5000/health

/opt/ai-platform/venv/bin/python scripts/mlflow_smoke_test.py
/opt/ai-platform/venv/bin/python scripts/evaluate_model.py \
  --profile main \
  --endpoint http://127.0.0.1:8000 \
  --dataset examples/eval/smoke.jsonl
```

Metadata is SQLite under `/var/lib/ai-platform/mlflow`; artifacts use RustFS `s3://mlflow`. See `docs/operations/mlflow.md`.

## RustFS

S3-compatible artifact store (MinIO replacement). Not used for model weights.

| | |
| --- | --- |
| API | `http://127.0.0.1:9000` (also LAN `:9000`) |
| Health | `curl -fsS http://127.0.0.1:9000/health` |
| Console | http://127.0.0.1:9001 (loopback; sign in with rustfs.env keys) |
| Buckets | `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks`, `mlflow` |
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

1. Remove old units (commands above). Keep `REMOTE_API_KEY`; set `MODEL_PROFILE=main` (or run `modelctl.sh select`), and `INFERENCE_ENGINE=vllm`.
2. Re-run **phase 15** so the API, `modelctl.sh`, and `/etc/ai-platform/model-profiles.yaml` are current.
3. Re-run **phase 13** for RustFS (does not use `minio/minio`).
4. Re-run **phase 19** for Docker vLLM/SGLang (`host-stack.sh engine`, not `serve_vllm_local.py`).
5. Optional **phase 20** for host monitoring.
6. Optional **phase 21** for MLflow.
7. `sudo ./setup/main-server/18-verify-main-server.sh`

If you are moving to Kubernetes instead, download weights with `modelctl.sh download`, `host-stack.sh down`, then `setup/kubernetes/30-preflight-k8s.sh`.

```bash
sudo ./setup/main-server/15-install-platform-api.sh
sudo ./setup/main-server/13-install-rustfs.sh
sudo ./setup/main-server/19-download-and-serve-model.sh --profile main
sudo ./setup/main-server/21-install-mlflow.sh
```

Phase 12 is only needed if Ray is missing from `/opt/ai-platform/venv`.

## Laptop sync prep

1. Laptop: `sudo ssh-keygen -t ed25519 -f /etc/ai-platform/ssh/id_ed25519 -N ''`
2. Main: append the pubkey to `/var/lib/ai-sync/.ssh/authorized_keys`
3. Prefer forced command: `rrsync -ro /var/lib/ai-platform/models`

See `docs/operations/laptop-worker.md`.

## Monitoring

Optional, loopback only: `docs/operations/monitoring.md`. MLflow is separate from Prometheus/Grafana.

## Troubleshooting

| Issue | Fix |
| --- | --- |
| `modelctl` PyYAML missing | Install `PyYAML` in `/opt/ai-platform/venv` or re-run phase 15/19 |
| Model path missing | `sudo ./scripts/modelctl.sh download --profile P` |
| `ray: command not found` | Re-run phase 12; host-stack uses `/opt/ai-platform/venv/bin/ray` |
| Docker has no GPU | NVIDIA Container Toolkit; confirm `docker run --gpus all` |
| Inference CUDA 13 error | Upgrade the host NVIDIA driver |
| vLLM killed on stop during load | Avoid restart mid first-load; wait for `/v1/models` |
| Model parses badly | Add parser settings or `extra_args` (for example `--chat-template`); `--model-id` intentionally applies none |
| Permission denied under `/var/lib/ai-platform` | Add user to `ai-platform` group |
| RustFS will not start | `chown 10001:10001` data/log dirs (phase 13 does this) |
| MLflow artifact upload fails | Check `s3://mlflow` and RustFS credentials; `logs mlflow` |
| API import errors after moving the repo | Re-run phase 15 |
| API 401 | Missing/wrong `Authorization: Bearer ...` or empty `REMOTE_API_KEY` |
| API 405 on chat URL | Use POST, not GET |
