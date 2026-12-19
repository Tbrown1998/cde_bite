"""Command line for my bronze loader.

    uv run python -m pipeline.load list
    uv run python -m pipeline.load run supabase
    uv run python -m pipeline.load run sheets --tables marketing_campaigns_promos
    uv run python -m pipeline.load run all --run-id manual__test

Needs AWS credentials that Snowflake maps to a user with the LOADER role, plus
SNOWFLAKE_ACCOUNT and SNOWFLAKE_USER (from .env on my laptop, from the environment on
the host). Airflow passes its own run ID with --run-id.

Exit codes: 0 when every table ran (skipped files are reported and recorded in
AUDIT.FILE_LOADS), 1 on any error, 3 with --strict when at least one file was skipped.
"""

from __future__ import annotations

import argparse
import json
import sys
from datetime import UTC, datetime

from pipeline.extract.registry import Registry, load_registry
from pipeline.load.bronze import load_targets
from pipeline.load.targets import Target, targets


def default_run_id() -> str:
    return "manual__" + datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def chosen_targets(registry: Registry, source: str, tables: list[str] | None) -> list[Target]:
    if source == "all":
        if tables:
            raise SystemExit("--tables needs one source, not all")
        return [t for s in registry.sources for t in targets(registry, s.name)]
    return targets(registry, source, tables)


def cmd_list(registry: Registry) -> int:
    for s in registry.sources:
        for t in targets(registry, s.name):
            name = f"{t.source}.{t.table}"
            print(f"{name:<46} -> CDEBITE_RAW.BRONZE.{t.bronze_table}")
    return 0


def cmd_run(chosen: list[Target], run_id: str, as_json: bool, strict: bool) -> int:
    from pipeline.load.connection import connect

    with connect(run_id) as conn, conn.cursor() as cur:
        results = load_targets(cur, chosen, run_id)

    skipped = sum(len(r.skipped) for r in results)
    if as_json:
        print(
            json.dumps(
                {
                    "run_id": run_id,
                    "tables": {
                        r.target.bronze_table: {
                            "files_loaded": len(r.loaded),
                            "rows_loaded": r.rows_loaded,
                            "files_skipped": [f.file for f in r.skipped],
                            "created": r.created,
                            "attempts": r.attempts,
                        }
                        for r in results
                    },
                }
            )
        )
    else:
        print(f"run {run_id}")
        for r in results:
            print("  " + r.summary())
    return 3 if strict and skipped else 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="python -m pipeline.load", description=__doc__.split("\n")[0]
    )
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("list", help="show which bronze table each registry table loads into")
    run = sub.add_parser("run", help="COPY one source's landing files (or all) into bronze")
    run.add_argument("source", help="a registry source, or all")
    run.add_argument("--tables", help="comma separated subset of the source's tables")
    run.add_argument("--run-id", default=None, help="kept in AUDIT.FILE_LOADS (Airflow's run ID)")
    run.add_argument("--json", action="store_true", help="print the results as JSON")
    run.add_argument("--strict", action="store_true", help="exit 3 if any file was skipped")
    args = parser.parse_args(argv)

    registry = load_registry()
    if args.command == "list":
        return cmd_list(registry)
    tables = [t.strip() for t in args.tables.split(",")] if args.tables else None
    chosen = chosen_targets(registry, args.source, tables)
    return cmd_run(chosen, args.run_id or default_run_id(), args.json, args.strict)


if __name__ == "__main__":
    sys.exit(main())
