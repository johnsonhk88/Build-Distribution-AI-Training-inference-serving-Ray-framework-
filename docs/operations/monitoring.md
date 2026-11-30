# Private GPU monitoring (Prometheus + Grafana)

Long-term GPU and serving metrics on the **main server**. Prometheus, Grafana,
DCGM, and node-exporter bind **loopback only**. Do not tunnel `:9090`, `:3000`,
`:9100`, or `:9400`.

```text
vLLM or SGLang /metrics :8000 ─┐
DCGM exporter           :9400  ├──► Prometheus :9090 (30d TSDB)
node-exporter           :9100  ┘         │
                                         ▼
                                   Grafana :3000
```

## Install (after phase 19)

Optional **host** stack (Docker Compose via `host-stack.sh`). Loopback only — do not tunnel these ports. This does **not** scrape Kubernetes pods. GPU Operator already runs DCGM in `gpu-operator-resources`. MLflow is a separate optional service for experiment/evaluation tracking (`docs/operations/mlflow.md`); it is not a Prometheus datasource. First-time install: `README.md`.

```bash
sudo ./setup/main-server/20-install-monitoring.sh
```

Creates `/etc/ai-platform/monitoring.env` (Grafana password, 0640) and starts
the stack. Data:

```text
/var/lib/ai-platform/monitoring/prometheus   # TSDB (default 30d / 20GB)
/var/lib/ai-platform/monitoring/grafana
```

## URLs (localhost)

| Service | URL |
| --- | --- |
| Prometheus | http://127.0.0.1:9090 |
| Grafana | http://127.0.0.1:3000 |
| MLflow (optional) | http://127.0.0.1:5000 |
| vLLM dashboard | http://127.0.0.1:3000/d/vllm-capacity |
| SGLang dashboard | http://127.0.0.1:3000/d/sglang-capacity |
| DCGM | http://127.0.0.1:9400/metrics |
| node-exporter | http://127.0.0.1:9100/metrics |

Grafana user is `admin`. Password:

```bash
sudo grep '^GRAFANA_ADMIN_PASSWORD=' /etc/ai-platform/monitoring.env
```

## Service control

Monitoring is **optional** (not in core `host-stack.sh up`).

```bash
sudo ./scripts/host-stack.sh up monitoring
sudo ./scripts/host-stack.sh status monitoring
./scripts/host-stack.sh logs monitoring
sudo ./scripts/host-stack.sh down monitoring
```

MLflow is independent: `sudo ./scripts/host-stack.sh up mlflow`. See `docs/operations/mlflow.md`.

## Scrape layout

Prometheus joins the Docker network `ai-platform` and scrapes:

| Job | Target | When it is UP |
| --- | --- | --- |
| `vllm` | `vllm:8000` | vLLM container running |
| `sglang` | `sglang:8000` | SGLang container running |
| `dcgm` | `dcgm-exporter:9400` | DCGM exporter running |
| `node` | `node-exporter:9100` | node-exporter running |

Only one LLM engine runs at a time. The unused engine target stays **DOWN**.
Alert `InferenceEngineDown` fires only when **both** are down.

SGLang metrics are enabled by `deploy/inference/launch.py` by default (`SGLANG_ENABLE_METRICS=0` disables them).
vLLM exposes `/metrics` by default.

## Confirm scrape

```bash
curl -fsS http://127.0.0.1:9090/-/ready
curl -sG http://127.0.0.1:9090/api/v1/query --data-urlencode 'query=up{job="dcgm"}'
curl -sS http://127.0.0.1:8000/metrics | head
```

Open http://127.0.0.1:9090/targets

## Retention

Defaults in `/etc/ai-platform/monitoring.env`:

```dotenv
PROMETHEUS_RETENTION=30d
PROMETHEUS_RETENTION_SIZE=20GB
```

Restart after edits:

```bash
sudo ./scripts/host-stack.sh restart monitoring
```

## PromQL (capacity)

| Question | PromQL |
| --- | --- |
| GPU utilization | `DCGM_FI_DEV_GPU_UTIL` |
| GPU VRAM used | `DCGM_FI_DEV_FB_USED * 1024 * 1024` |
| GPU temperature | `DCGM_FI_DEV_GPU_TEMP` |
| vLLM generation toks/s | `sum(rate(vllm:generation_tokens_total[1m]))` |
| SGLang generation toks/s | `sum(rate(sglang:generation_tokens_total[1m]))` |
| Host CPU busy | `1 - avg(rate(node_cpu_seconds_total{mode="idle"}[5m]))` |

## Alerts

Prometheus evaluates `deploy/monitoring/prometheus/alerts.yml` (engine down,
queue, TTFT, KV-cache, DCGM/node down, GPU temp, VRAM). Check
http://127.0.0.1:9090/alerts

No Alertmanager is installed. Add one later if you want Slack/email.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `vllm` or `sglang` target DOWN | Expected for the engine that is not running. Start the other only if both are DOWN. |
| DCGM empty / container exits | NVIDIA Container Toolkit + `docker run --rm --gpus all nvidia/cuda:12.4.1-base-ubuntu22.04 nvidia-smi` |
| Grafana login fails | Password is in `/etc/ai-platform/monitoring.env`, not `admin/admin` |
| Panels empty, Prometheus UP | No traffic yet, or you are on the dashboard for the idle engine |
| Port 3000 or 9090 in use | Stop the other process; these binds are loopback-only |

## Security

- Loopback bind only.
- Tunnels stay on `127.0.0.1:8088` (control API).
- Change the Grafana password before any SSH port-forward to `:3000`.
