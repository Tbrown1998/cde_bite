"""pipeline/sources.yml says what I mean it to say."""

import pytest
from pydantic import ValidationError

from pipeline.sources import Table, find, load_sources


def test_the_real_file():
    tables = {source.name: [table.name for table in source.tables] for source in load_sources()}
    assert list(tables) == ["supabase", "bootcamp_s3", "sheets"]
    assert sum(len(names) for names in tables.values()) == 12


def test_only_couriers_is_a_full_copy_in_supabase():
    supabase, _ = find("supabase", "orders")
    assert [table.name for table in supabase.tables if not table.cursor] == ["couriers"]


def test_a_typo_in_a_field_name_fails():
    with pytest.raises(ValidationError, match="curser"):
        Table(name="orders", primary_key=["order_id"], curser="updated_at")


def test_an_unknown_table_fails():
    with pytest.raises(SystemExit, match="isn't in pipeline/sources.yml"):
        find("supabase", "nope")
