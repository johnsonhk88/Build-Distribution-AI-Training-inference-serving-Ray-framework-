"""Pure evaluation helpers shared by scripts and tests."""

from __future__ import annotations

import json
import statistics
from dataclasses import dataclass
from pathlib import Path
from typing import Any


@dataclass(frozen=True)
class EvalResult:
    item_id: str
    latency_ms: float
    output: str
    expected: str = ""
    error: str = ""
    prompt_tokens: int = 0
    completion_tokens: int = 0


def percentile(values: list[float], fraction: float) -> float:
    if not values:
        return 0.0
    if not (0 <= fraction <= 1):
        raise ValueError("fraction must be between 0 and 1")
    ordered = sorted(values)
    if len(ordered) == 1:
        return float(ordered[0])
    position = (len(ordered) - 1) * fraction
    lower = int(position)
    upper = min(lower + 1, len(ordered) - 1)
    weight = position - lower
    return float(ordered[lower] * (1 - weight) + ordered[upper] * weight)


def summarize(results: list[EvalResult]) -> dict[str, float]:
    total = len(results)
    successes = [result for result in results if not result.error]
    errors = total - len(successes)
    latencies = [result.latency_ms for result in successes]
    completion_tokens = sum(result.completion_tokens for result in successes)
    elapsed_seconds = sum(latencies) / 1000 if latencies else 0.0
    labeled = [result for result in successes if result.expected]
    exact = sum(
        1
        for result in labeled
        if result.output.strip().casefold() == result.expected.strip().casefold()
    )
    contains = sum(
        1
        for result in labeled
        if result.expected.strip().casefold() in result.output.strip().casefold()
    )
    metrics = {
        "requests": float(total),
        "errors": float(errors),
        "error_rate": float(errors / total) if total else 0.0,
        "labeled": float(len(labeled)),
        "latency_mean_ms": float(statistics.fmean(latencies)) if latencies else 0.0,
        "latency_p50_ms": percentile(latencies, 0.50),
        "latency_p95_ms": percentile(latencies, 0.95),
        "completion_tokens": float(completion_tokens),
        "tokens_per_second": float(completion_tokens / elapsed_seconds) if elapsed_seconds else 0.0,
    }
    if labeled:
        metrics["exact_match"] = float(exact / len(labeled))
        metrics["contains_match"] = float(contains / len(labeled))
    return metrics


def load_jsonl(path: str | Path) -> list[dict[str, Any]]:
    items = []
    for line_number, line in enumerate(Path(path).read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        try:
            item = json.loads(line)
        except json.JSONDecodeError as exc:
            raise ValueError(f"{path}:{line_number}: invalid JSON: {exc}") from exc
        if not isinstance(item, dict):
            raise ValueError(f"{path}:{line_number}: expected a JSON object")
        messages = item.get("messages")
        if not isinstance(messages, list) or not messages:
            raise ValueError(f"{path}:{line_number}: messages must be a non-empty list")
        items.append(item)
    if not items:
        raise ValueError(f"{path}: no evaluation items found")
    return items


def build_chat_payload(
    item: dict[str, Any],
    *,
    model: str,
    max_tokens: int = 128,
    temperature: float = 0.0,
) -> dict[str, Any]:
    return {
        "model": model,
        "messages": item["messages"],
        "max_tokens": max_tokens,
        "temperature": temperature,
    }
