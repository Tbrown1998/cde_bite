"""Reads my landing bucket for scripts/check-extract-pipelines.sh.

    uv run python scripts/check_landing.py tables    # per table: files, rows, keys, load columns
    uv run python scripts/check_landing.py history   # overwritten keys and delete markers

Prints JSON. Reads only the key and load columns of each Parquet file, never customer data.
"""

from __future__ import annotations

import io
import json
import os
import sys
from collections import defaultdict
from pathlib import Path
from urllib.parse import urlparse

import boto3
import pyarrow.parquet as pq

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from extract.registry import load_registry  # noqa: E402
from extract.secrets import REGION  # noqa: E402

LOAD_COLUMNS = ["_dlt_load_id", "_dlt_id"]


def bucket_and_prefix() -> tuple[str, str]:
    url = urlparse(os.environ["LANDING_BUCKET_URL"])
    return url.netloc, url.path.strip("/")


def objects(s3, bucket: str, prefix: str) -> list[dict]:
    found = []
    for page in s3.get_paginator("list_objects_v2").paginate(Bucket=bucket, Prefix=prefix):
        found.extend(page.get("Contents", []))
    return found


def tables() -> dict:
    s3 = boto3.client("s3", region_name=REGION)
    bucket, root = bucket_and_prefix()
    out: dict = {}
    for source in load_registry().sources:
        for table in source.tables:
            prefix = "/".join(p for p in (root, source.name, table.name) if p) + "/"
            files = [o for o in objects(s3, bucket, prefix) if o["Key"].endswith(".parquet")]
            rows = 0
            keys: set = set()
            loads: dict[str, int] = defaultdict(int)
            source_files: set = set()
            missing_cols: set = set()
            for obj in files:
                body = s3.get_object(Bucket=bucket, Key=obj["Key"])["Body"].read()
                schema = pq.read_schema(io.BytesIO(body))
                wanted = [
                    c
                    for c in [*table.primary_key, *LOAD_COLUMNS, "_source_file"]
                    if c in schema.names
                ]
                missing_cols |= set(LOAD_COLUMNS) - set(schema.names)
                data = pq.read_table(io.BytesIO(body), columns=wanted)
                rows += data.num_rows
                if all(k in data.column_names for k in table.primary_key):
                    keys |= set(zip(*(data[k].to_pylist() for k in table.primary_key), strict=True))
                for load_id in data["_dlt_load_id"].to_pylist() if "_dlt_load_id" in wanted else []:
                    loads[str(load_id)] += 1
                if "_source_file" in wanted:
                    source_files |= set(data["_source_file"].to_pylist())
            dated = all(
                len(o["Key"][len(prefix) :].split("/")) == 4 for o in files
            )  # YYYY/MM/DD/file
            latest = loads[max(loads)] if loads else 0
            out[f"{source.name}.{table.name}"] = {
                "files": len(files),
                "rows": rows,
                "distinct_keys": len(keys),
                "loads": len(loads),
                "latest_load_rows": latest,
                "source_files": len(source_files),
                "missing_load_columns": sorted(missing_cols),
                "dated_paths": dated,
            }
    return out


def history() -> dict:
    """Any key with more than one version was overwritten; any delete marker was a delete."""
    s3 = boto3.client("s3", region_name=REGION)
    bucket, root = bucket_and_prefix()
    versions: dict[str, int] = defaultdict(int)
    markers = []
    total = 0
    paginator = s3.get_paginator("list_object_versions")
    for source in load_registry().sources:
        prefix = "/".join(p for p in (root, source.name) if p) + "/"
        for page in paginator.paginate(Bucket=bucket, Prefix=prefix):
            for v in page.get("Versions", []):
                versions[v["Key"]] += 1
                total += 1
            markers.extend(m["Key"] for m in page.get("DeleteMarkers", []))
    overwritten = sorted(k for k, n in versions.items() if n > 1)
    return {
        "objects": len(versions),
        "versions": total,
        "overwritten": overwritten[:20],
        "overwritten_count": len(overwritten),
        "delete_markers": markers[:20],
        "delete_marker_count": len(markers),
    }


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else "tables"
    result = {"tables": tables, "history": history}[command]()
    print(json.dumps(result, indent=2, sort_keys=True))
