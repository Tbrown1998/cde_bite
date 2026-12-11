"""Row counts for all 12 source entities, saved as a snapshot or compared with it.

    uv run --group profiling python analysis/profiling/counts.py --write    # save a snapshot
    uv run --group profiling python analysis/profiling/counts.py --compare  # compare with it

Comparing two days tells me whether a source is still changing: rows growing means
new data arrives, rows shrinking means hard deletes, which changes how I extract it.
"""

from __future__ import annotations

import argparse
import json
import sys
from datetime import UTC, datetime
from pathlib import Path

import sources

SNAPSHOT = Path(__file__).with_name("snapshot.json")


def live_counts() -> dict[str, dict]:
    con = sources.connect()
    out: dict[str, dict] = {}

    for entity, rel in sources.supabase_tables(con).items():
        cols = {r[0].lower(): r[0] for r in con.sql(f"DESCRIBE {rel}").fetchall()}
        latest = None
        if "updated_at" in cols:
            cursor = cols["updated_at"]
            latest = con.sql(f'SELECT max("{cursor}")::VARCHAR FROM {rel}').fetchall()[0][0]
        rows = con.sql(f"SELECT count(*) FROM {rel}").fetchall()[0][0]
        out[f"supabase.{entity}"] = {"rows": rows, "max_updated_at": latest}

    for stream in sources.S3_STREAMS:
        files = sources.list_s3(stream)
        files = files[files["key"].str.endswith(".parquet")]
        glob = sources.s3_glob(stream)
        rows = con.sql(
            f"SELECT count(*) FROM read_parquet('{glob}', union_by_name = true)"
        ).fetchall()[0][0]
        out[f"s3.{stream}"] = {
            "rows": rows,
            "files": len(files),
            "size_mb": round(float(files["size_mb"].sum()), 2),
        }

    for name, df in sources.load_sheets().items():
        out[f"sheets.{sources.snake(name)}"] = {"rows": len(df), "columns": len(df.columns)}

    return out


def write() -> None:
    snap = {"taken_at": datetime.now(UTC).isoformat(timespec="seconds"), "entities": live_counts()}
    SNAPSHOT.write_text(json.dumps(snap, indent=2, sort_keys=True) + "\n")
    print(f"wrote {SNAPSHOT.name} with {len(snap['entities'])} entities")


def compare() -> int:
    if not SNAPSHOT.exists():
        print("MISSING snapshot.json, run with --write first")
        return 1
    snap = json.loads(SNAPSHOT.read_text())
    now = live_counts()
    print(f"snapshot taken {snap['taken_at']}")
    problems = 0
    for entity in sorted(set(snap["entities"]) | set(now)):
        before = snap["entities"].get(entity, {}).get("rows")
        after = now.get(entity, {}).get("rows")
        if before is None or after is None:
            status = "MISSING"
            problems += 1
        elif after == before:
            status = "SAME"
        elif after > before:
            status = "GREW"
        else:
            status = "SHRANK"
        print(f"{status:<8} {entity:<45} {before!s:>12} -> {after!s:>12}")
    return 1 if problems else 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--write", action="store_true")
    group.add_argument("--compare", action="store_true")
    args = parser.parse_args()
    if args.write:
        write()
    else:
        sys.exit(compare())
