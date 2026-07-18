# Two-Node Local Ray Platform Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Provide phase-by-phase, idempotent installers and a safe local control-plane foundation for a two-node Ray inference and training platform.

**Architecture:** Shared installer libraries implement preflight, package installation, private path setup, and Ray head discovery. Main-server scripts configure the private Ray head, MinIO, model rsync source, local API, and optional tunnel agents; laptop scripts reuse the shared runtime, synchronize approved model profiles, and join the discovered head. The Python package validates model admission and remote bearer credentials before workloads can be scheduled.

**Tech Stack:** Bash, systemd templates, Python 3.11+, FastAPI, Ray, vLLM nightly, MinIO, Docker, Avahi, rsync, ngrok, cloudflared, pytest, ShellCheck, Bats.

## Global Constraints

- Main server is Ubuntu 24.04 with an RTX PRO 4500 and 32 GiB VRAM.
- Laptop worker is Ubuntu 24.04 with an RTX 4060 Laptop GPU and 8 GiB VRAM.
- Main-server phases run and verify before laptop-worker phases.
- Ray discovery order is `RAY_HEAD_ADDRESS`, `RAY_HEAD_TAILSCALE_HOST`, then `ray-head.local`.
- Ray, MinIO, dashboard, and GPU telemetry remain private; only the local FastAPI control API can be tunneled.
- Ngrok and Cloudflare Tunnel forward only to `127.0.0.1:8088`.
- Every remote request requires provider authentication and `Authorization: Bearer <REMOTE_API_KEY>`.
- Models synchronize locally over SSH/rsync; MinIO stores datasets, runs, checkpoints, releases, and benchmarks.
- No installer performs changes until invoked by an operator; `--dry-run` prints intended commands.
- The initial model profiles are `unsloth/Qwen3.5-9B` on the main server and `cyankiwi/Qwen3.5-2B-AWQ-4bit` on the laptop.

---

### Task 1: Installer Safety and Shared Foundations

**Files:**
- Create: `setup/shared/lib/common.sh`
- Create: `setup/shared/lib/platform-paths.sh`
- Create: `setup/shared/00-preflight.sh`
- Create: `setup/shared/01-install-base-tools.sh`
- Create: `setup/shared/03-install-python-runtime.sh`
- Create: `setup/shared/05-configure-platform-directories.sh`
- Create: `tests/bats/shared_installer.bats`

**Interfaces:**
- Produces `run`, `require_root`, `load_env_file`, `ensure_directory`, and `write_file_if_changed` shell functions.
- Every installer accepts `--dry-run`.

- [ ] Write Bats tests for dry-run command rendering and environment-file rejection.
- [ ] Run Bats tests and confirm they fail because the shared library is absent.
- [ ] Implement the minimal shared library and phase scripts.
- [ ] Re-run Bats and ShellCheck.

### Task 2: Dynamic Ray Head Discovery

**Files:**
- Create: `setup/shared/lib/discovery.sh`
- Create: `setup/shared/discover-ray-head.sh`
- Create: `tests/bats/discovery.bats`

**Interfaces:**
- `discover_ray_head` prints exactly one `host:6379` address.
- Discovery order is explicit address, Tailscale hostname, then mDNS.

- [ ] Write Bats tests using mocked resolver commands.
- [ ] Run tests and confirm they fail.
- [ ] Implement deterministic discovery and diagnostic failures.
- [ ] Re-run Bats and ShellCheck.

### Task 3: Main-Server Phased Installer

**Files:**
- Create: `setup/main-server/10-configure-ray-head-mdns.sh`
- Create: `setup/main-server/12-start-ray-head.sh`
- Create: `setup/main-server/13-install-minio.sh`
- Create: `setup/main-server/14-configure-model-rsync-source.sh`
- Create: `setup/main-server/15-install-platform-api.sh`
- Create: `setup/main-server/16-install-ngrok.sh`
- Create: `setup/main-server/17-install-cloudflared.sh`
- Create: `setup/main-server/18-verify-main-server.sh`
- Create: `deploy/systemd/*.service`
- Create: `examples/main-server/*.example`

- [ ] Write static tests for service templates and tunnel targets.
- [ ] Run tests and confirm they fail.
- [ ] Implement idempotent phase scripts and non-secret examples.
- [ ] Verify scripts with dry-run and ShellCheck.

### Task 4: Laptop Worker Installer

**Files:**
- Create: `setup/laptop-worker/21-configure-minio-client.sh`
- Create: `setup/laptop-worker/22-sync-models.sh`
- Create: `setup/laptop-worker/23-discover-and-join-ray.sh`
- Create: `setup/laptop-worker/24-verify-laptop-worker.sh`
- Create: `examples/laptop-worker/*.example`
- Test: `tests/bats/laptop_worker.bats`

- [ ] Write Bats tests for profile selection, rsync targeting, and Ray join command construction.
- [ ] Run tests and confirm they fail.
- [ ] Implement worker phase scripts.
- [ ] Re-run Bats and ShellCheck.

### Task 5: Model Admission and Remote API Foundation

**Files:**
- Create: `pyproject.toml`
- Create: `src/ray_ai_platform/settings.py`
- Create: `src/ray_ai_platform/model_profiles.py`
- Create: `src/ray_ai_platform/auth.py`
- Create: `src/ray_ai_platform/remote_api.py`
- Create: `tests/unit/test_model_profiles.py`
- Create: `tests/unit/test_auth.py`
- Create: `tests/integration/test_remote_api.py`

**Interfaces:**
- `evaluate_profile(profile, free_vram_gib, text_only)` returns an admission decision.
- `require_remote_api_key(authorization, expected_key)` raises HTTP 401 for absent or invalid bearer credentials.
- `create_app(settings)` serves `/health` and protects remote control routes.

- [ ] Write pytest tests for model rejection, valid admission, and constant-time bearer auth behavior.
- [ ] Run the focused test suite and confirm it fails due to missing modules.
- [ ] Implement minimal profile and API behavior.
- [ ] Run all Python tests.

### Task 6: Documentation and Full Verification

**Files:**
- Modify: `readme.md`
- Create: `README.md`
- Create: `docs/operations/main-server.md`
- Create: `docs/operations/laptop-worker.md`

- [ ] Document exact run order, prerequisites, model limitation, secret setup, and tunnel safety boundary.
- [ ] Run `pytest`, Bats tests, and ShellCheck.
- [ ] Review installer diffs for hard-coded secrets or public Ray/MinIO routes.
