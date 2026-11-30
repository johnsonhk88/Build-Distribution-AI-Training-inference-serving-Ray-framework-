# Kubernetes operations (MicroK8s, primary path)

Single-node **MicroK8s** on the main server. GPU Operator must already expose `nvidia.com/gpu=1`. Direct install (`scripts/host-stack.sh`) is the fallback; preflight **stops** it so the GPU and port 9000 are free.

K8s **tunnels** and **kube-prometheus-stack** are not implemented. GPU Operator already runs DCGM in `gpu-operator-resources`. Host monitoring compose does **not** scrape cluster pods.

## What gets deployed

| Component | Object | Notes |
| --- | --- | --- |
| Namespace | `ai-platform` | Workloads |
| KubeRay | Helm release in `ray-system` | Operator **1.7.0** |
| RayCluster | `ai-platform-ray` | **CPU-only** (`num-gpus: 0`) |
| RustFS | StatefulSet + Service + PVC | S3 **hostPort 9000**; console ClusterIP 9001 |
| Buckets | Job `rustfs-bucket-init` | `datasets`, `runs`, `checkpoints`, `releases`, `benchmarks` |
| Inference | Deployment + Service | `nvidia.com/gpu: 1`, model hostPath **read-only** |
| API | Deployment + Service | ClusterIP `:8088`, `INFERENCE_UPSTREAM=http://inference:8000` |

Overlays: `deploy/k8s/inference/overlays/vllm` and `.../sglang` (one at a time).

## Prerequisites

- MicroK8s running (`microk8s status --wait-ready`)
- Addons: `dns`, `hostpath-storage`, `gpu` / `nvidia`
- Model weights at `/var/lib/ai-platform/models/unsloth/Qwen3.5-9B` (hostPath)
- Docker, to build/import `ai-platform-api:local`
- Optional: `/etc/ai-platform/main-server.env` and `rustfs.env` (imported as Secrets)

```bash
microk8s kubectl get node -o jsonpath='{.items[0].status.allocatable.nvidia\.com/gpu}{"\n"}'
# expect: 1
```

### Model download (once)

Phase 34 fails if the hostPath directory is missing. If weights are not on disk yet:

```bash
sudo ./setup/main-server/19-download-and-serve-model.sh
sudo ./scripts/host-stack.sh down
```

Phase 19 starts host inference; **always** `host-stack.sh down` (or rely on phase 30) before k8s inference.

## Install order

```bash
sudo ./setup/kubernetes/30-preflight-k8s.sh
sudo ./setup/kubernetes/31-install-kuberay.sh
sudo ./setup/kubernetes/32-deploy-rustfs.sh
sudo ./setup/kubernetes/33-build-api-image.sh
sudo ./setup/kubernetes/34-deploy-inference.sh          # or --engine sglang
sudo ./setup/kubernetes/35-deploy-api.sh
sudo ./setup/kubernetes/36-verify-k8s.sh
```

Every script supports `--dry-run`.

## First use

```bash
./scripts/k8s-control.sh status
./scripts/k8s-control.sh port-forward api
```

In another terminal:

```bash
curl -sS http://127.0.0.1:8088/health

KEY=$(microk8s kubectl -n ai-platform get secret api-credentials \
  -o jsonpath='{.data.remote-api-key}' | base64 -d)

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

Inference `/v1/models` (optional second forward):

```bash
./scripts/k8s-control.sh port-forward inference
curl -sS http://127.0.0.1:8000/v1/models
```

## Daily commands

```bash
./scripts/k8s-control.sh status
./scripts/k8s-control.sh logs inference
./scripts/k8s-control.sh logs api
./scripts/k8s-control.sh engine sglang
./scripts/k8s-control.sh port-forward rustfs    # console :9001
```

RustFS S3 remains on **hostPort 9000** (`http://ray-head.local:9000` from the laptop).

`k8s-control.sh engine` applies the overlay and waits for rollout. Chat still works because the Service stays `inference:8000`. The API Deployment env `INFERENCE_ENGINE` is currently hardcoded to `vllm` (health JSON may not match SGLang until that is patched).

## GPU conflict

Only one GPU. Stop inference before GPU training or GPU Ray workers:

```bash
microk8s kubectl -n ai-platform scale deploy/inference --replicas=0
```

Host-stack and Kubernetes inference must not run together. Phase 30 runs `host-stack.sh down all`.

## Secrets

Created by phase 30 from host env files, or generated:

- `api-credentials` / `remote-api-key`
- `rustfs-credentials` / `access-key`, `secret-key`

Never commit Secret YAML with real values.

## Teardown (keep PVC unless you want to wipe objects)

```bash
microk8s kubectl delete -k deploy/k8s/api
microk8s kubectl delete -k deploy/k8s/inference/overlays/vllm
microk8s kubectl delete -k deploy/k8s/rustfs
microk8s kubectl -n ai-platform delete raycluster ai-platform-ray --ignore-not-found
# PVC rustfs-data-rustfs-0 remains until you delete it
```

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `nvidia.com/gpu` allocatable 0 | Enable MicroK8s `gpu`/`nvidia`; wait for GPU Operator |
| Inference pending / GPU | `host-stack.sh down`; only one consumer of the GPU |
| API `ImagePullBackOff` | Re-run phase 33 (`microk8s ctr image import`) |
| Inference crash / missing model | Confirm `/var/lib/ai-platform/models/unsloth/Qwen3.5-9B/config.json` |
| RustFS 9000 already allocated | Stop host RustFS (`host-stack.sh down rustfs`) |
| Bucket Job failed | `kubectl -n ai-platform logs job/rustfs-bucket-init`; re-run 32 |
