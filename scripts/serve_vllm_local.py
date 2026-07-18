#!/usr/bin/env python3
"""Start a local OpenAI-compatible vLLM server for the main-server model profile."""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--model",
        default=os.environ.get(
            "MODEL_PATH",
            "/var/lib/ai-platform/models/unsloth/Qwen3.5-9B",
        ),
    )
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8000)
    parser.add_argument("--max-model-len", type=int, default=int(os.environ.get("MAX_MODEL_LEN", "4096")))
    parser.add_argument(
        "--gpu-memory-utilization",
        type=float,
        default=float(os.environ.get("GPU_MEMORY_UTILIZATION", "0.90")),
    )
    parser.add_argument("--served-model-name", default=os.environ.get("MODEL_ID", "unsloth/Qwen3.5-9B"))
    args = parser.parse_args()

    model_path = Path(args.model)
    if not model_path.exists():
        print(f"ERROR: model path missing: {model_path}", file=sys.stderr)
        return 1
    if not (model_path / "config.json").exists():
        print(f"ERROR: config.json missing under {model_path}", file=sys.stderr)
        return 1

    cmd = [
        sys.executable,
        "-m",
        "vllm.entrypoints.openai.api_server",
        "--model",
        str(model_path),
        "--host",
        args.host,
        "--port",
        str(args.port),
        "--max-model-len",
        str(args.max_model_len),
        "--gpu-memory-utilization",
        str(args.gpu_memory_utilization),
        "--served-model-name",
        args.served_model_name,
        "--dtype",
        "auto",
        "--trust-remote-code",
    ]

    # Qwen3.5 text-first profile: skip vision encoder when supported by installed vLLM.
    if os.environ.get("MODEL_TEXT_ONLY", "1") == "1":
        cmd.extend(["--language-model-only"])

    print("Starting vLLM:", " ".join(cmd))
    os.execvp(cmd[0], cmd)


if __name__ == "__main__":
    raise SystemExit(main())
