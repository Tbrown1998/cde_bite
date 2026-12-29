"""Reads pipeline/sources.yml, the list of every table I pull. A typo in a field name fails here."""

from pathlib import Path

import yaml
from pydantic import BaseModel, ConfigDict


class Table(BaseModel):
    model_config = ConfigDict(extra="forbid")

    name: str
    primary_key: list[str]
    cursor: str | None = None  # postgres: bring only rows past the last value seen
    prefix: str | None = None  # s3_parquet: the table's folder in the bucket


class Source(BaseModel):
    model_config = ConfigDict(extra="forbid")

    name: str
    kind: str
    description: str
    secrets: dict[str, str]
    tables: list[Table]
    db_schema: str | None = None
    bucket_url: str | None = None


def load_sources() -> list[Source]:
    text = Path(__file__).with_name("sources.yml").read_text(encoding="utf-8")
    return [Source(**source) for source in yaml.safe_load(text)["sources"]]


def find(source_name: str, table_name: str) -> tuple[Source, Table]:
    for source in load_sources():
        for table in source.tables:
            if (source.name, table.name) == (source_name, table_name):
                return source, table
    raise SystemExit(f"{source_name} {table_name} isn't in pipeline/sources.yml")
