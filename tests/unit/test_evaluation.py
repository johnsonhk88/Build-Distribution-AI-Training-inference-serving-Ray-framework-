"""Evaluation metric and dataset helper tests."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from ray_ai_platform.evaluation import (
    EvalResult,
    build_chat_payload,
    load_jsonl,
    percentile,
    summarize,
)


class EvaluationTests(unittest.TestCase):
    def test_percentile_interpolates_and_handles_empty(self) -> None:
        values = [10.0, 20.0, 30.0, 40.0]
        self.assertEqual(percentile([], 0.5), 0.0)
        self.assertEqual(percentile(values, 0.5), 25.0)
        self.assertEqual(percentile(values, 0.95), 38.5)
        with self.assertRaises(ValueError):
            percentile(values, 1.5)

    def test_summarize_counts_errors_and_quality(self) -> None:
        results = [
            EvalResult("1", 100.0, "Hello", "hello", completion_tokens=2),
            EvalResult("2", 300.0, "wrong", "right", completion_tokens=4),
            EvalResult("3", 50.0, "", "right", error="timeout"),
        ]
        metrics = summarize(results)
        self.assertEqual(metrics["requests"], 3.0)
        self.assertEqual(metrics["errors"], 1.0)
        self.assertAlmostEqual(metrics["error_rate"], 1 / 3)
        self.assertEqual(metrics["labeled"], 2.0)
        self.assertEqual(metrics["exact_match"], 0.5)
        self.assertEqual(metrics["contains_match"], 0.5)
        self.assertGreater(metrics["latency_p95_ms"], metrics["latency_p50_ms"])
        self.assertGreater(metrics["tokens_per_second"], 0)

    def test_load_jsonl_skips_comments_and_rejects_bad_rows(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "eval.jsonl"
            path.write_text(
                '# comment\n{"id":"1","messages":[{"role":"user","content":"hi"}]}\n',
                encoding="utf-8",
            )
            items = load_jsonl(path)
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0]["id"], "1")

            path.write_text('{"id":"1"}\n', encoding="utf-8")
            with self.assertRaises(ValueError):
                load_jsonl(path)

    def test_build_chat_payload(self) -> None:
        payload = build_chat_payload(
            {"messages": [{"role": "user", "content": "hi"}]},
            model="org/name",
            max_tokens=32,
        )
        self.assertEqual(payload["model"], "org/name")
        self.assertEqual(payload["max_tokens"], 32)
        self.assertEqual(payload["temperature"], 0.0)
        json.dumps(payload)


if __name__ == "__main__":
    unittest.main()
