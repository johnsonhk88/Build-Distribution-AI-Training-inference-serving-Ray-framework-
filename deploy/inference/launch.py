#!/usr/bin/env python3
"""Build and exec the selected inference engine command from profile env.

Used by both Docker Compose (host fallback) and Kubernetes. Keeping this in
one place means a profile can select any chat model without editing shell or
Kubernetes manifests, and engine-specific flags are omitted when empty.
"""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path
from typing import Mapping


def _bool(value: str | None, *, default: bool = False) -> bool:
    if value is None or value == "":
        return default
    return value.strip().lower() in {"1", "true", "yes", "on", "enabled"}


def _extra_args(value: str | None) -> list[str]:
    if not value:
        return []
    try:
        parsed = json.loads(value)
    except json.JSONDecodeError as exc:
        raise SystemExit(f"invalid extra args JSON: {exc}") from exc
    if not isinstance(parsed, list) or not all(isinstance(item, (str, int, float)) for item in parsed):
        raise SystemExit("extra args JSON must be a list of strings")
    return [str(item) for item in parsed]


def build_command(env: Mapping[str, str] | None = None) -> list[str]:
    values = env if env is not None else os.environ
    engine = (values.get("INFERENCE_ENGINE") or "vllm").strip().lower()
    model_path = values.get("MODEL_PATH") or "/model"
    served_name = values.get("SERVED_MODEL_NAME") or values.get("MODEL_ID") or model_path
    host = values.get("INFERENCE_HOST") or "0.0.0.0"
    port = values.get("INFERENCE_PORT") or "8000"
    max_model_len = values.get("MAX_MODEL_LEN") or "4096"
    gpu_memory = values.get("GPU_MEMORY_UTILIZATION") or "0.90"
    dtype = values.get("MODEL_DTYPE") or "auto"
    trust_remote_code = _bool(values.get("MODEL_TRUST_REMOTE_CODE"))

    if engine == "vllm":
        command = [
            sys.executable,
            "-m",
            "vllm.entrypoints.openai.api_server",
            "--model",
            model_path,
            "--host",
            host,
            "--port",
            port,
            "--served-model-name",
            served_name,
            "--max-model-len",
            max_model_len,
            "--gpu-memory-utilization",
            gpu_memory,
        ]
        if dtype:
            command += ["--dtype", dtype]
        if trust_remote_code:
            command.append("--trust-remote-code")
        if _bool(values.get("VLLM_LANGUAGE_MODEL_ONLY")):
            command.append("--language-model-only")
        tool_parser = (values.get("VLLM_TOOL_CALL_PARSER") or "").strip()
        if tool_parser:
            command += ["--enable-auto-tool-choice", "--tool-call-parser", tool_parser]
        reasoning_parser = (values.get("VLLM_REASONING_PARSER") or "").strip()
        if reasoning_parser:
            command += ["--reasoning-parser", reasoning_parser]
        command += _optional_model_flags(values)
        command += _extra_args(values.get("VLLM_EXTRA_ARGS_JSON"))
        return command

    if engine == "sglang":
        command = [
            sys.executable,
            "-m",
            "sglang.launch_server",
            "--model-path",
            model_path,
            "--host",
            host,
            "--port",
            port,
            "--served-model-name",
            served_name,
            "--context-length",
            max_model_len,
            "--mem-fraction-static",
            values.get("SGLANG_MEM_FRACTION_STATIC") or gpu_memory,
        ]
        if trust_remote_code:
            command.append("--trust-remote-code")
        if _bool(values.get("SGLANG_ENABLE_METRICS"), default=True):
            command.append("--enable-metrics")
        tool_parser = (values.get("SGLANG_TOOL_CALL_PARSER") or "").strip()
        if tool_parser:
            command += ["--tool-call-parser", tool_parser]
        reasoning_parser = (values.get("SGLANG_REASONING_PARSER") or "").strip()
        if reasoning_parser:
            command += ["--reasoning-parser", reasoning_parser]
        command += _optional_model_flags(values)
        command += _extra_args(values.get("SGLANG_EXTRA_ARGS_JSON"))
        return command

    raise SystemExit(f"INFERENCE_ENGINE must be vllm or sglang, got {engine!r}")


def _optional_model_flags(values: Mapping[str, str]) -> list[str]:
    flags: list[str] = []
    chat_template = (values.get("MODEL_CHAT_TEMPLATE") or "").strip()
    if chat_template:
        flags += ["--chat-template", chat_template]
    tokenizer = (values.get("MODEL_TOKENIZER") or "").strip()
    if tokenizer:
        flags += ["--tokenizer", tokenizer]
    quantization = (values.get("MODEL_QUANTIZATION") or "").strip()
    if quantization:
        flags += ["--quantization", quantization]
    return flags


def main() -> int:
    model_path = os.environ.get("MODEL_PATH") or "/model"
    if not Path(model_path).is_dir():
        print(f"ERROR: model path is missing: {model_path}", file=sys.stderr)
        return 1
    command = build_command()
    os.execvp(command[0], command)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
