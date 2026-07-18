# Two-Node Local Ray Platform Design

## Goal

Build a local-first Ray platform for distributed inference and training across two Ubuntu 24.04 GPU machines. The main server hosts the private control plane, MinIO, remote-control API, and public tunnel endpoint. The laptop joins as a private Ray worker.

## Nodes

| Role | Hardware | Responsibilities |
| --- | --- | --- |
| Main server | NVIDIA RTX PRO 4500, 32 GiB VRAM | Ray head, MinIO, model source, FastAPI control API, Ray Serve inference, ngrok/Cloudflare Tunnel edge |
| Laptop worker | NVIDIA GeForce RTX 4060 Laptop GPU, 8 GiB VRAM | Ray worker, compatible inference replicas, compatible training/data tasks |

## Networking

Ray remains private. The laptop discovers the head in this order:

1. `RAY_HEAD_ADDRESS` explicit override.
2. `RAY_HEAD_TAILSCALE_HOST` when configured and resolvable.
3. `ray-head.local` through Avahi/mDNS on trusted LANs.

Corporate or guest networks that block peer traffic or mDNS require an approved private overlay such as Tailscale, Headscale, or WireGuard. Ngrok and Cloudflare Tunnel are application ingress only and never transport Ray traffic.

## Storage

Large model snapshots are kept local on each node and synchronized from the main server via SSH/rsync. MinIO on the main server is the shared artifact store for `datasets`, `runs`, `checkpoints`, `releases`, and `benchmarks`. NFS is deferred.

The initial lab uses shared MinIO credentials on both nodes. The installer keeps MinIO private to the trusted LAN and stores credentials in root-owned environment files. A later multi-user phase replaces them with least-privilege credentials.

## Model Profiles

| Profile | Node | Repository | Format | Initial limits |
| --- | --- | --- | --- | --- |
| `qwen35-9b-main` | Main server | `unsloth/Qwen3.5-9B` | BF16 | Text-only, 4096 context, 27 GiB free VRAM required |
| `qwen35-2b-laptop` | Laptop worker | `cyankiwi/Qwen3.5-2B-AWQ-4bit` | AWQ 4-bit | Text-only, 4096 context, 6 GiB free VRAM required |

Each profile must pass model metadata, local free-VRAM, vLLM import, and load-smoke checks before it is advertised as schedulable. The full 9B BF16 model never schedules on the 8 GiB laptop. The installer uses a tested current vLLM nightly build because Qwen3.5 requires current vLLM support; the resolved version is locked and reused by both nodes.

## Scheduling

One-GPU inference and training jobs can run on any node that passes the profile admission check. GPU leases prevent conflicting local workloads. Two-GPU training requests wait until both GPUs are free. Inference replicas are independent; the initial topology does not tensor-parallelize over the wired/Wi-Fi link.

## Remote Access

The main server hosts a FastAPI control API on `127.0.0.1:8088`. Either ngrok or Cloudflare Tunnel may forward to it. Both providers are optional and interchangeable; they must not run simultaneously by default.

Every remote endpoint requires two layers:

1. Provider-side authentication and rate limiting.
2. `Authorization: Bearer <REMOTE_API_KEY>` checked by the control API.

Permitted first-version routes are:

```text
POST /v1/chat/completions
POST /v1/datasets/uploads
POST /v1/datasets/huggingface
POST /v1/training-jobs
GET  /v1/training-jobs/{job_id}
POST /v1/training-jobs/{job_id}/cancel
POST /v1/releases/{run_id}/promote
GET  /health
```

Training requests only accept schema-validated editable values: registered model and dataset IDs, Hugging Face dataset revision, numeric hyperparameters, LoRA configuration, and one or two requested GPUs. Arbitrary shell commands, host paths, runtime packages, and Ray/Python code are rejected. Valid jobs enter a durable queue and start when their GPU request can be satisfied.

## Secret Handling

Git contains only `*.env.example` files. Actual values live in:

```text
/etc/ai-platform/main-server.env
/etc/ai-platform/laptop-worker.env
/etc/ai-platform/minio.env
/etc/ai-platform/ssh/id_ed25519
/etc/cloudflared/<tunnel-id>.json
```

Environment files use `root:ai-platform` ownership and mode `0640`; private keys and Cloudflare credential JSON use mode `0600`.

## Explicit Non-Goals

- Public Ray Dashboard, Ray GCS, MinIO, Kubernetes, Prometheus, Grafana, or laptop-worker endpoints.
- Arbitrary remote Ray jobs in the first version.
- NFS shared model storage.
- K3s/KubeRay installation before local two-node validation.
