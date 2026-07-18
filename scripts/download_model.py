#!/usr/bin/env python3
"""Download a Hugging Face model snapshot into the platform models directory."""

from __future__ import annotations

import argparse
import json
import os
from datetime import datetime, timezone
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-id", default=os.environ.get("MODEL_SOURCE", "unsloth/Qwen3.5-9B"))
    parser.add_argument(
        "--destination",
        default=os.environ.get(
            "MODEL_PATH",
            "/var/lib/ai-platform/models/unsloth/Qwen3.5-9B",
        ),
    )
    parser.add_argument("--revision", default=os.environ.get("MODEL_REVISION") or None)
    parser.add_argument("--token", default=os.environ.get("HF_TOKEN") or None)
    args = parser.parse_args()

    destination = Path(args.destination)
    destination.parent.mkdir(parents=True, exist_ok=True)

    from huggingface_hub import snapshot_download

    print(f"Downloading {args.repo_id} -> {destination}")
    path = snapshot_download(
        repo_id=args.repo_id,
        local_dir=str(destination),
        revision=args.revision,
        token=args.token,
    )

    required = ["config.json"]
    missing = [name for name in required if not (Path(path) / name).exists()]
    if missing:
        raise SystemExit(f"download incomplete, missing: {missing}")

    has_weights = any(Path(path).glob("*.safetensors")) or any(Path(path).glob("*.bin"))
    if not has_weights:
        raise SystemExit("download incomplete: no model weight files found")

    manifest = {
        "repo_id": args.repo_id,
        "revision": args.revision,
        "path": str(path),
        "downloaded_at": datetime.now(timezone.utc).isoformat(),
    }
    manifest_path = Path(path) / "model-manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"Download complete: {path}")
    print(f"Manifest: {manifest_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
