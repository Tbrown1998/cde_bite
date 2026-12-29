"""The loader against a fake Snowflake cursor."""

from pipeline.load import load_table


class FakeCursor:
    def __init__(self, copy_result):
        self.copy_result = copy_result
        self.statements = []

    def execute(self, sql):
        self.statements.append(" ".join(sql.split()))

    def fetchall(self):
        return self.copy_result


def test_counts_files_and_rows():
    # file, status, rows_parsed, rows_loaded, ...
    cur = FakeCursor([("a.parquet", "LOADED", 10, 10), ("b.parquet", "LOADED", 5, 5)])
    assert load_table(cur, "supabase", "orders") == {"files": 2, "rows": 15}


def test_nothing_new():
    cur = FakeCursor([("Copy executed with 0 files processed.",)])
    assert load_table(cur, "supabase", "orders") == {"files": 0, "rows": 0}


def test_every_statement_is_for_this_table():
    cur = FakeCursor([])
    load_table(cur, "supabase", "orders")
    assert all("CDEBITE_RAW.BRONZE.SUPABASE__ORDERS" in sql for sql in cur.statements)
    copy = cur.statements[-1]
    assert copy.startswith("COPY INTO")
    assert "FROM @CDEBITE_RAW.LANDING.LANDING_FILES/supabase/orders/" in copy
    assert "ON_ERROR = ABORT_STATEMENT" in copy
    assert "FORCE" not in copy
