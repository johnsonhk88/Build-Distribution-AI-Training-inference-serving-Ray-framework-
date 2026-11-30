#!/usr/bin/env python3
"""Create lab S3 buckets on a local RustFS endpoint."""

from __future__ import annotations

import argparse
import os
import sys

DEFAULT_BUCKETS = ("datasets", "runs", "checkpoints", "releases", "benchmarks", "mlflow")


def main() -> int:
    parser = argparse.ArgumentParser(description="Ensure RustFS/S3 lab buckets exist.")
    parser.add_argument(
        "--endpoint",
        default=os.environ.get("S3_ENDPOINT", "http://127.0.0.1:9000"),
    )
    parser.add_argument(
        "--access-key",
        default=os.environ.get("RUSTFS_ACCESS_KEY") or os.environ.get("AWS_ACCESS_KEY_ID", ""),
    )
    parser.add_argument(
        "--secret-key",
        default=os.environ.get("RUSTFS_SECRET_KEY") or os.environ.get("AWS_SECRET_ACCESS_KEY", ""),
    )
    parser.add_argument("--bucket", action="append", dest="buckets")
    args = parser.parse_args()
    buckets = tuple(args.buckets) if args.buckets else DEFAULT_BUCKETS
    if not args.access_key or not args.secret_key:
        print("ERROR: access key and secret key are required", file=sys.stderr)
        return 2

    try:
        import boto3
        from botocore.config import Config
        from botocore.exceptions import ClientError
    except ImportError:
        print("ERROR: boto3 is required (pip install boto3)", file=sys.stderr)
        return 1

    client = boto3.client(
        "s3",
        endpoint_url=args.endpoint,
        aws_access_key_id=args.access_key,
        aws_secret_access_key=args.secret_key,
        region_name="us-east-1",
        config=Config(signature_version="s3v4", s3={"addressing_style": "path"}),
    )
    for name in buckets:
        try:
            client.create_bucket(Bucket=name)
            print(f"created bucket {name}")
        except ClientError as exc:
            code = str(exc.response.get("Error", {}).get("Code", ""))
            if code in {"BucketAlreadyOwnedByYou", "BucketAlreadyExists"} or "already" in str(exc).lower():
                print(f"bucket exists {name}")
                continue
            raise
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
