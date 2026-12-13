"""End to end runs into a local landing folder.

Each test proves the same four promises for one kind of source:
  - every landed row has _dlt_load_id and _dlt_id, under <source>/<table>/YYYY/MM/DD/
  - a second run brings only what is new (or a full copy, for full refresh tables)
  - nothing in landing is ever deleted or rewritten
  - a brand new host with an empty dlt folder carries on from the last run
"""

from __future__ import annotations

import hashlib
import os
import re
from datetime import UTC, datetime, timedelta
from pathlib import Path
from urllib.parse import unquote

import fsspec
import pyarrow as pa
import pyarrow.parquet as pq
import pytest
import sqlalchemy as sa

from extract.pipeline import run_source
from extract.registry import Registry
from extract.sources.google_sheets import google_sheets_resources, sheet_rows
from extract.sources.postgres import postgres_resources
from extract.sources.s3_parquet import s3_parquet_resources

from .conftest import data_files

DATED = re.compile(r"^\d{4}/\d{2}/\d{2}/\d+(\.\d+)?\.\w+\.parquet$")


def snapshot(landing: Path) -> dict[str, str]:
    """Every landed file and a hash of its bytes."""
    return {
        str(p.relative_to(landing)): hashlib.sha256(p.read_bytes()).hexdigest()
        for p in landing.rglob("*")
        if p.is_file()
    }


def assert_append_only(before: dict[str, str], after: dict[str, str]) -> None:
    missing = set(before) - set(after)
    changed = {k for k in before if k in after and before[k] != after[k]}
    assert not missing, f"deleted from landing: {sorted(missing)}"
    assert not changed, f"rewritten in landing: {sorted(changed)}"


def assert_landed_rows(landing: Path, source: str, table: str) -> pa.Table:
    files = data_files(landing, source, table)
    assert files, f"nothing landed for {source}.{table}"
    for f in files:
        rel = str(f.relative_to(landing / source / table))
        assert DATED.match(rel), f"unexpected path {rel}"
    data = pa.concat_tables([pq.read_table(f) for f in files], promote_options="default")
    for col in ("_dlt_load_id", "_dlt_id"):
        assert col in data.column_names, f"{table} has no {col}"
        assert data[col].null_count == 0
    return data


# ---------- Postgres ----------


@pytest.fixture
def postgres(tmp_path: Path) -> sa.Engine:
    engine = sa.create_engine(f"sqlite:///{tmp_path / 'app.db'}")
    t0 = datetime(2026, 10, 1, tzinfo=UTC)
    with engine.begin() as con:
        con.exec_driver_sql(
            "CREATE TABLE users (user_id TEXT, email TEXT, created_at TIMESTAMP, "
            "updated_at TIMESTAMP)"
        )
        con.exec_driver_sql("CREATE TABLE couriers (courier_id TEXT, city TEXT)")
        for i in range(3):
            con.execute(
                sa.text("INSERT INTO users VALUES (:id, :e, :t, :t)"),
                {"id": f"u{i}", "e": f"u{i}@example.com", "t": t0 + timedelta(hours=i)},
            )
        con.exec_driver_sql("INSERT INTO couriers VALUES ('c1', 'Lisbon'), ('c2', 'Porto')")
    return engine


def test_postgres_incremental_and_full_refresh(
    registry: Registry, postgres: sa.Engine, landing: Path, destination, host
) -> None:
    source = registry.source("supabase").model_copy(update={"db_schema": None})
    tables = ["users", "couriers"]

    def run(dlt_dir: Path):
        resources = postgres_resources(source, postgres, tables)
        return run_source(registry, source, resources, destination, pipelines_dir=dlt_dir)

    first_host = host()
    first = run(first_host)
    assert first.rows == {"users": 3, "couriers": 2}
    assert_landed_rows(landing, "supabase", "users")
    assert_landed_rows(landing, "supabase", "couriers")
    before = snapshot(landing)

    second = run(first_host)
    assert second.rows.get("users", 0) == 0, "unchanged users were loaded again"
    assert second.rows["couriers"] == 2, "full refresh should land a full copy"
    after_second = snapshot(landing)
    assert_append_only(before, after_second)

    with postgres.begin() as con:
        con.execute(
            sa.text(
                "UPDATE users SET email = 'new@example.com', updated_at = :t WHERE user_id='u1'"
            ),
            {"t": datetime(2026, 11, 1, tzinfo=UTC)},
        )
    third = run(first_host)
    assert third.rows["users"] == 1
    after_third = snapshot(landing)
    assert_append_only(after_second, after_third)

    # A new host: empty dlt folder, state comes back from landing.
    fourth = run(host())
    assert fourth.rows.get("users", 0) == 0, "new host lost the cursor"
    assert_append_only(after_third, snapshot(landing))

    users = assert_landed_rows(landing, "supabase", "users")
    assert users.num_rows == 4  # 3 originals + 1 changed version


# ---------- S3 Parquet ----------


def write_events(bucket: Path, day: int, n: int) -> Path:
    path = bucket / "cdebite" / "app_events" / "year=2026" / "month=10" / f"day={day:02d}"
    path.mkdir(parents=True, exist_ok=True)
    table = pa.table(
        {"event_id": [f"e{day}-{i}" for i in range(n)], "event_name": ["app_open"] * n}
    )
    file = path / "part-000.snappy.parquet"
    pq.write_table(table, file)
    return file


def test_s3_new_files_only(
    registry: Registry, tmp_path: Path, landing: Path, destination, host
) -> None:
    source = registry.source("bootcamp_s3")
    bucket = tmp_path / "bootcamp"
    # Both files share one modification time, like the 62 bootcamp files that all
    # landed on 25 Nov. The file URL is the key, so neither is skipped.
    same_time = datetime(2026, 11, 25, 9, 0, tzinfo=UTC).timestamp()
    for day, n in ((1, 5), (2, 4)):
        os.utime(write_events(bucket, day, n), (same_time, same_time))

    def run(dlt_dir: Path):
        local = fsspec.filesystem("file")
        resources = s3_parquet_resources(source, local, ["app_events"], bucket.as_uri())
        return run_source(registry, source, resources, destination, pipelines_dir=dlt_dir)

    first_host = host()
    assert run(first_host).rows == {"app_events": 9}
    events = assert_landed_rows(landing, "bootcamp_s3", "app_events")
    assert {"_source_file", "_source_modified_at"} <= set(events.column_names)
    paths = [unquote(u) for u in events["_source_file"].to_pylist()]
    assert all("day=01" in p or "day=02" in p for p in paths)
    before = snapshot(landing)

    assert run(first_host).rows.get("app_events", 0) == 0, "old files were read again"

    # A late file for an old day still loads, because I go by modification time.
    write_events(bucket, 3, 2)
    assert run(first_host).rows == {"app_events": 2}
    mid = snapshot(landing)
    assert_append_only(before, mid)

    assert run(host()).rows.get("app_events", 0) == 0, "new host lost the file cursor"
    assert_append_only(mid, snapshot(landing))


# ---------- Google Sheets ----------


def test_sheet_rows_keep_raw_text() -> None:
    values = [["shift_id", "start", "rate"], ["s1", "2026-10-01 8:00", "12"], ["", "", ""]]
    assert sheet_rows(values, "t") == [{"shift_id": "s1", "start": "2026-10-01 8:00", "rate": "12"}]


def test_sheet_rows_reject_bad_headers() -> None:
    with pytest.raises(ValueError, match="repeated"):
        sheet_rows([["a", "a"], ["1", "2"]], "t")


def test_sheets_full_refresh_append(registry: Registry, landing: Path, destination, host) -> None:
    source = registry.source("sheets")
    sheet = [
        ["campaign_promo_id", "Promo Code", "start_date"],
        ["p1", "WELCOME10", "2026-09-26"],
        ["p2", "freeship", "2026-10-01"],
    ]

    def run(dlt_dir: Path):
        resources = google_sheets_resources(
            source,
            reader=lambda _sid: sheet,
            sheet_ids={"marketing_campaigns_promos": "fake-id"},
            tables=["marketing_campaigns_promos"],
        )
        return run_source(registry, source, resources, destination, pipelines_dir=dlt_dir)

    assert run(host()).rows == {"marketing_campaigns_promos": 2}
    before = snapshot(landing)
    assert run(host()).rows == {"marketing_campaigns_promos": 2}
    assert_append_only(before, snapshot(landing))

    promos = assert_landed_rows(landing, "sheets", "marketing_campaigns_promos")
    assert promos.num_rows == 4
    assert promos.schema.field("start_date").type == pa.string(), "a date string was retyped"
    assert "promo_code" in promos.column_names, "headers are snake_cased"


def test_landing_never_cleans_up_state(registry: Registry) -> None:
    """dlt deletes old state files past max_state_files; 0 turns that off for good."""
    from extract.pipeline import landing_destination

    params = landing_destination(registry, "s3://example-bucket").config_params
    assert params["max_state_files"] == 0
    assert params["layout"] == registry.landing.layout


def test_bad_credential_drill_breaks_only_the_secret_key(registry: Registry, monkeypatch) -> None:
    from extract.sources import s3_parquet

    secrets = {
        "bootcamp/aws_access_key_id": "AKIAEXAMPLE",
        "bootcamp/aws_secret_access_key": "s" * 40,
    }
    monkeypatch.setattr(s3_parquet, "secret", secrets.__getitem__)
    source = registry.source("bootcamp_s3")
    monkeypatch.delenv("CDEBITE_DRILL", raising=False)
    assert s3_parquet.bootcamp_credentials(source).aws_secret_access_key == "s" * 40
    monkeypatch.setenv("CDEBITE_DRILL", "bad_credential")
    broken = s3_parquet.bootcamp_credentials(source)
    assert broken.aws_access_key_id == "AKIAEXAMPLE"
    assert broken.aws_secret_access_key != "s" * 40
    assert len(broken.aws_secret_access_key) == 40
