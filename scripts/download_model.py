#!/usr/bin/env python3
"""Download a Hugging Face model snapshot into the platform models directory."""

from __future__ import annotations

import argparse
import json
import os
import sys
from datetime import datetime, timezone
from pathlib import Path

# Allow direct execution from a checkout before the package is installed.
_REPO_SRC = Path(__file__).resolve().parents[1] / "src"
if _REPO_SRC.is_dir() and str(_REPO_SRC) not in sys.path:
    sys.path.insert(0, str(_REPO_SRC))

from ray_ai_platform.model_config import (  # noqa: E402
    ModelConfigError,
    resolve_profile,
)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", help="profile_id from configs/model-profiles.yaml")
    parser.add_argument("--model-id", "--repo-id", dest="model_id", help="Hugging Face repo")
    parser.add_argument("--destination", help="model directory (default: profile/model_id path)")
    parser.add_argument("--models-dir", help="models root")
    parser.add_argument("--config-file", help="model profile YAML")
    parser.add_argument("--revision", default=os.environ.get("MODEL_REVISION") or None)
    parser.add_argument("--token", default=os.environ.get("HF_TOKEN") or None)
    parser.add_argument("--print-only", action="store_true", help="print resolved target and exit")
    args = parser.parse_args()

    try:
        profile_id = args.profile
        if args.model_id and not profile_id:
            profile_id = "generic"
        resolved = resolve_profile(
            profile_id=profile_id,
            config_path=args.config_file,
            models_dir=args.models_dir,
            overrides={
                "model_id": args.model_id,
                "model_path": args.destination,
                "revision": args.revision,
            },
            ignore_env_model_id=bool(profile_id and not args.model_id),
            ignore_env_model_path=bool(profile_id and not args.destination),
        )
    except ModelConfigError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    repo_id = resolved.profile.model_id
    destination = resolved.host_path
    print(f"Profile:   {resolved.profile.profile_id}")
    print(f"Model:     {repo_id}")
    print(f"Revision:  {resolved.profile.revision or 'default'}")
    print(f"Target:    {destination}")

    if args.print_only:
        return 0

    destination.parent.mkdir(parents=True, exist_ok=True)

    try:
        from huggingface_hub import snapshot_download
    except ImportError:
        print("ERROR: huggingface_hub is required (pip install 'huggingface_hub>=2.0.0')", file=sys.stderr)
        return 1

    print(f"Downloading {repo_id} -> {destination}")
    path = snapshot_download(
        repo_id=repo_id,
        local_dir=str(destination),
        revision=resolved.profile.revision or None,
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
        "profile_id": resolved.profile.profile_id,
        "repo_id": repo_id,
        "revision": resolved.profile.revision or None,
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
