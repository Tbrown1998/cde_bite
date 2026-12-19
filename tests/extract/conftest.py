"""Shared fixtures: a landing folder on local disk and fresh dlt working folders.

The tests never touch AWS, Supabase or Google. Landing is a temp folder, Postgres is
SQLite, the bootcamp bucket is a folder of Parquet files and a sheet is a list of rows.
"""

from __future__ import annotations

from pathlib import Path

import pytest

from pipeline.extract.pipeline import landing_destination
from pipeline.extract.registry import Registry, load_registry


@pytest.fixture
def registry() -> Registry:
    return load_registry()


@pytest.fixture
def landing(tmp_path: Path) -> Path:
    path = tmp_path / "landing"
    path.mkdir()
    return path


@pytest.fixture
def destination(registry: Registry, landing: Path):
    return landing_destination(registry, bucket_url=landing.as_uri())


@pytest.fixture
def host(tmp_path: Path):
    """A dlt working folder per 'host'. Call it again to simulate a brand new host."""
    counter = {"n": 0}

    def new_host() -> Path:
        counter["n"] += 1
        path = tmp_path / f"host{counter['n']}"
        path.mkdir()
        return path

    return new_host


def landed_files(landing: Path) -> set[str]:
    return {str(p.relative_to(landing)) for p in landing.rglob("*") if p.is_file()}


def data_files(landing: Path, source: str, table: str) -> list[Path]:
    return sorted((landing / source / table).rglob("*.parquet"))
