"""Real dlt runs into a temporary folder. Only the sign-ins are faked: SQLite stands in for
Postgres, local Parquet files for the S3 source, and a list of rows for a Google Sheet."""

from datetime import UTC, datetime

import fsspec
import pyarrow as pa
import pyarrow.parquet as pq
import pytest
import sqlalchemy as sa

from pipeline.extract import google_sheets, postgres, s3_parquet
from pipeline.extract.__main__ import extract
from pipeline.sources import find


@pytest.fixture
def landing(tmp_path, monkeypatch):
    folder = tmp_path / "landing"
    folder.mkdir()
    monkeypatch.setenv("LANDING_BUCKET_URL", folder.as_uri())
    monkeypatch.setenv("EXTRACT_PIPELINES_DIR", str(tmp_path / "server_1"))
    return folder


def landed(landing, source, table) -> pa.Table:
    files = sorted((landing / source / table).rglob("*.parquet"))
    return pa.concat_tables([pq.read_table(f) for f in files], promote_options="default")


def file_contents(landing) -> dict:
    return {f: f.read_bytes() for f in landing.rglob("*") if f.is_file()}


def test_postgres_brings_only_changed_rows(landing, tmp_path, monkeypatch):
    engine = sa.create_engine(f"sqlite:///{tmp_path / 'app.db'}")
    monkeypatch.setattr(postgres, "connect", lambda source: engine)
    source, users = find("supabase", "users")
    source = source.model_copy(update={"db_schema": None})  # SQLite has no schemas
    october, november = datetime(2026, 10, 1, tzinfo=UTC), datetime(2026, 11, 1, tzinfo=UTC)
    with engine.begin() as db:
        db.exec_driver_sql("CREATE TABLE Users (user_id TEXT, email TEXT, updated_at TIMESTAMP)")
        for i in range(3):
            db.execute(
                sa.text("INSERT INTO Users VALUES (:id, :email, :at)"),
                {"id": f"u{i}", "email": f"u{i}@example.com", "at": october},
            )

    assert extract(source, users) == {"rows": 3}
    assert extract(source, users) == {"rows": 0}  # nothing changed
    before = file_contents(landing)

    with engine.begin() as db:
        change = sa.text(
            "UPDATE Users SET email = 'new@example.com', updated_at = :at WHERE user_id = 'u1'"
        )
        db.execute(change, {"at": november})
    assert extract(source, users) == {"rows": 1}

    # A new server has an empty disk. It gets its bookmark back from landing.
    monkeypatch.setenv("EXTRACT_PIPELINES_DIR", str(tmp_path / "server_2"))
    assert extract(source, users) == {"rows": 0}

    rows = landed(landing, "supabase", "users")
    assert rows.num_rows == 4  # 3 originals and 1 newer version
    assert rows["_dlt_load_id"].null_count == rows["_dlt_id"].null_count == 0
    # Landing is append-only: nothing that was there has changed or gone.
    after = file_contents(landing)
    assert all(after[file] == content for file, content in before.items())


def test_s3_brings_only_new_files(landing, tmp_path, monkeypatch):
    monkeypatch.setattr(s3_parquet, "connect", lambda source: fsspec.filesystem("file"))
    source, events = find("bootcamp_s3", "app_events")
    bucket = tmp_path / "bucket"
    source = source.model_copy(update={"bucket_url": bucket.as_uri()})

    def add_file(day: str, ids: list[str]):
        folder = bucket / events.prefix / f"day={day}"
        folder.mkdir(parents=True)
        pq.write_table(pa.table({"event_id": ids}), folder / "part-000.parquet")

    add_file("01", ["a", "b"])
    assert extract(source, events) == {"rows": 2}
    assert extract(source, events) == {"rows": 0}
    add_file("02", ["c"])
    assert extract(source, events) == {"rows": 1}

    rows = landed(landing, "bootcamp_s3", "app_events")
    assert sorted(rows["event_id"].to_pylist()) == ["a", "b", "c"]
    assert {"_source_file", "_source_modified_at", "_dlt_load_id"} <= set(rows.column_names)


def test_sheets_bring_a_full_copy_as_text(landing, monkeypatch):
    sheet = [["campaign_promo_id", "Promo Code", "start_date"], ["p1", "HI", "2026-09-26"]]
    monkeypatch.setattr(google_sheets, "sheet_values", lambda source, table: sheet)
    promos = find("sheets", "marketing_campaigns_promos")

    assert extract(*promos) == {"rows": 1}
    assert extract(*promos) == {"rows": 1}

    rows = landed(landing, "sheets", "marketing_campaigns_promos")
    assert rows.num_rows == 2
    assert "promo_code" in rows.column_names
    assert rows.schema.field("start_date").type == pa.string()


def test_sheet_blank_rows_are_dropped():
    assert google_sheets.to_rows([["id"], ["a"], [""], [" "]]) == [{"id": "a"}]


@pytest.mark.parametrize("sheet", [[["id", "id"], ["a", "b"]], [["id", ""], ["a", "b"]], [["id"]]])
def test_a_broken_sheet_fails(sheet):
    with pytest.raises(ValueError, match="the sheet has"):
        google_sheets.to_rows(sheet)
