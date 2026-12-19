"""Command line for my extract pipelines.

    uv run python -m pipeline.extract list
    uv run python -m pipeline.extract run supabase
    uv run python -m pipeline.extract run sheets --tables marketing_campaigns_promos

Needs AWS credentials that can read the secrets in SSM and write to landing, and
LANDING_BUCKET_URL (from .env on my laptop, from the environment on the host).
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from collections.abc import Iterable

from dlt.extract.resource import DltResource

from pipeline.extract.pipeline import landing_destination, run_source
from pipeline.extract.registry import Registry, Source, load_registry
from pipeline.extract.secrets import secret_json


def build_resources(source: Source, tables: list[str] | None) -> Iterable[DltResource]:
    """The live resources for one source, signed in with its secrets from SSM."""
    if source.kind == "postgres":
        from pipeline.extract.sources.postgres import postgres_resources, supabase_engine

        return list(postgres_resources(source, supabase_engine(source), tables))
    if source.kind == "s3_parquet":
        from pipeline.extract.sources.s3_parquet import bootcamp_credentials, s3_parquet_resources

        return list(s3_parquet_resources(source, bootcamp_credentials(source), tables))
    if source.kind == "google_sheets":
        from pipeline.extract.sources.google_sheets import google_sheets_resources, gspread_reader

        ids = secret_json(source.secrets["sheet_ids"])
        return list(google_sheets_resources(source, gspread_reader(source), ids, tables))
    raise ValueError(f"unknown source kind {source.kind}")


def cmd_list(registry: Registry) -> int:
    for s in registry.sources:
        print(f"{s.name} ({s.kind})")
        for t in s.tables:
            how = f"{t.load} on {t.cursor}" if t.cursor else t.load
            print(f"  {t.name:<34} key {','.join(t.primary_key):<18} {how}")
    return 0


def cmd_run(
    registry: Registry,
    name: str,
    tables: list[str] | None,
    pipelines_dir: str | None,
    as_json: bool,
) -> int:
    source = registry.source(name)
    for t in tables or []:
        source.table(t)  # fail fast on a table that isn't in the registry
    result = run_source(
        registry,
        source,
        build_resources(source, tables),
        landing_destination(registry),
        pipelines_dir=pipelines_dir,
    )
    if as_json:
        print(json.dumps({"source": result.source, "load_id": result.load_id, "rows": result.rows}))
    else:
        print(result.summary())
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="python -m pipeline.extract", description=__doc__.split("\n")[0]
    )
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("list", help="show every source and table in the registry")
    run = sub.add_parser("run", help="extract one source into landing")
    run.add_argument("source")
    run.add_argument("--tables", help="comma separated subset of the source's tables")
    run.add_argument(
        "--pipelines-dir",
        default=os.environ.get("EXTRACT_PIPELINES_DIR"),
        help="dlt's working folder (default ~/.dlt/pipelines); a new one acts like a new host",
    )
    run.add_argument("--json", action="store_true", help="print the row counts as JSON")
    args = parser.parse_args(argv)

    registry = load_registry()
    if args.command == "list":
        return cmd_list(registry)
    tables = [t.strip() for t in args.tables.split(",")] if args.tables else None
    return cmd_run(registry, args.source, tables, args.pipelines_dir, args.json)


if __name__ == "__main__":
    sys.exit(main())
