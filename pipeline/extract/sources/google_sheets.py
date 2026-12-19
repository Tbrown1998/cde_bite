"""Google Sheets with gspread, as raw text.

Every cell stays the exact string typed in the sheet. The sheets mix date formats and
unpadded hours, so typing happens in dbt where I can test it, not here where a bad
guess would be frozen into landing. Each run lands a full copy (full refresh append).
"""

from __future__ import annotations

from collections.abc import Iterator
from typing import Any, Protocol

import dlt
import gspread
from dlt.extract.resource import DltResource

from pipeline.extract.registry import Source
from pipeline.extract.secrets import secret_json


class SheetReader(Protocol):
    def __call__(self, sheet_id: str) -> list[list[str]]: ...


def gspread_reader(source: Source) -> SheetReader:
    """Reads the first worksheet of a sheet with my read-only service account."""
    key = secret_json(source.secrets["service_account_key"])
    client = gspread.service_account_from_dict(key, scopes=gspread.auth.READONLY_SCOPES)

    def read(sheet_id: str) -> list[list[str]]:
        return client.open_by_key(sheet_id).sheet1.get_all_values()

    return read


def sheet_rows(values: list[list[str]], table: str) -> list[dict[str, Any]]:
    """Header row to column names, every other non-empty row to a record of strings."""
    if not values:
        raise ValueError(f"sheet for {table} is empty")
    header = [h.strip() for h in values[0]]
    if not all(header) or len(set(header)) != len(header):
        raise ValueError(f"sheet for {table} has blank or repeated headers: {header}")
    rows = []
    for raw in values[1:]:
        if not any(cell.strip() for cell in raw):
            continue  # gspread returns trailing blank rows
        padded = list(raw) + [""] * (len(header) - len(raw))
        rows.append(dict(zip(header, padded[: len(header)], strict=True)))
    return rows


def google_sheets_resources(
    source: Source,
    reader: SheetReader,
    sheet_ids: dict[str, str],
    tables: list[str] | None = None,
) -> Iterator[DltResource]:
    for table in source.tables:
        if tables and table.name not in tables:
            continue
        if table.name not in sheet_ids:
            raise LookupError(f"no sheet ID for {table.name} in {source.secrets['sheet_ids']}")

        def rows(sid: str = sheet_ids[table.name], name: str = table.name) -> Iterator[Any]:
            records = sheet_rows(reader(sid), name)
            if not records:
                return
            # Pin every column to text so dlt never guesses a timestamp from a string.
            text = {col: {"data_type": "text", "nullable": True} for col in records[0]}
            yield dlt.mark.with_hints(records, dlt.mark.make_hints(columns=text))

        yield dlt.resource(
            rows,
            name=table.name,
            primary_key=table.primary_key,
            write_disposition="append",
        )
