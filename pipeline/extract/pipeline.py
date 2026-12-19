"""Run one registry source into landing with dlt.

Every source lands as Parquet in the landing bucket under <source>/<table>/YYYY/MM/DD/,
and every row carries _dlt_load_id (the run) and _dlt_id (the row). dlt keeps its
state (cursors, file times) in landing too, under <source>/_dlt_pipeline_state/, so a
brand new host picks up exactly where the last one stopped.

Landing is append-only: the host role has no s3:DeleteObject. So every table loads
with write_disposition=append, and dlt's clean-up of old state files is switched off
(max_state_files=0). Nothing this module does ever deletes or overwrites a file.
"""

from __future__ import annotations

import os
from collections.abc import Iterable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import dlt
from dlt.common.pipeline import LoadInfo
from dlt.extract.resource import DltResource

from pipeline.extract.registry import Registry, Source

PIPELINE_PREFIX = "cdebite_"


def configure_dlt() -> None:
    """Settings dlt reads from the environment, set once per process.

    Arrow-based sources skip _dlt_id and _dlt_load_id unless asked, and I want both on
    every row so bronze can trace each row to its run.
    """
    for key in ("ADD_DLT_ID", "ADD_DLT_LOAD_ID"):
        os.environ.setdefault(f"NORMALIZE__PARQUET_NORMALIZER__{key}", "true")
    os.environ.setdefault("RUNTIME__LOG_LEVEL", "WARNING")
    # No anonymous usage pings to dlt's servers: the host only talks to my sources.
    os.environ.setdefault("RUNTIME__DLTHUB_TELEMETRY", "false")


def landing_destination(registry: Registry, bucket_url: str | None = None) -> Any:
    url = bucket_url or os.environ.get("LANDING_BUCKET_URL")
    if not url:
        raise RuntimeError("set LANDING_BUCKET_URL, for example s3://cdebite-landing-2ffeba90")
    return dlt.destinations.filesystem(
        bucket_url=url,
        layout=registry.landing.layout,
        max_state_files=0,  # never delete old state files: landing refuses deletes
    )


@dataclass
class RunResult:
    source: str
    load_id: str | None
    rows: dict[str, int] = field(default_factory=dict)

    def summary(self) -> str:
        lines = [f"{self.source}: load {self.load_id or '(nothing new)'}"]
        lines += [f"  {table:<34} {count:>8,} rows" for table, count in sorted(self.rows.items())]
        return "\n".join(lines)


def run_source(
    registry: Registry,
    source: Source,
    resources: Iterable[DltResource],
    destination: Any,
    pipelines_dir: str | Path | None = None,
) -> RunResult:
    configure_dlt()
    pipeline = dlt.pipeline(
        pipeline_name=f"{PIPELINE_PREFIX}{source.name}",
        destination=destination,
        dataset_name=source.name,
        pipelines_dir=str(pipelines_dir) if pipelines_dir else None,
        progress="log" if os.environ.get("EXTRACT_PROGRESS") else None,
    )

    @dlt.source(name=source.name, max_table_nesting=0)
    def grouped() -> Iterable[DltResource]:
        return list(resources)

    info: LoadInfo = pipeline.run(grouped(), loader_file_format=registry.landing.file_format)
    info.raise_on_failed_jobs()
    normalized = pipeline.last_trace.last_normalize_info
    counts = normalized.row_counts if normalized else {}
    rows = {t: n for t, n in counts.items() if not t.startswith("_dlt")}
    load_id = info.loads_ids[0] if info.loads_ids else None
    return RunResult(source=source.name, load_id=load_id, rows=rows)
