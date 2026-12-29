"""Reads the first tab of one Google Sheet. Every cell stays text; dbt does the typing."""

import json

import dlt
import gspread

from pipeline.sources import Source, Table
from pipeline.ssm import secret


def sheet_values(source: Source, table: Table) -> list[list[str]]:
    key = json.loads(secret(source.secrets["service_account_key"]))
    sheet_ids = json.loads(secret(source.secrets["sheet_ids"]))
    client = gspread.service_account_from_dict(key, scopes=gspread.auth.READONLY_SCOPES)
    return client.open_by_key(sheet_ids[table.name]).sheet1.get_all_values()


def to_rows(values: list[list[str]]) -> list[dict[str, str]]:
    header = [name.strip() for name in values[0]]
    if "" in header or len(set(header)) < len(header):
        raise ValueError(f"the sheet has a blank or repeated header: {header}")
    rows = [dict(zip(header, row, strict=True)) for row in values[1:] if "".join(row).strip()]
    if not rows:
        raise ValueError("the sheet has a header but no rows")
    return rows


def read(source: Source, table: Table):
    rows = to_rows(sheet_values(source, table))
    return dlt.resource(
        rows,
        name=table.name,
        primary_key=table.primary_key,
        write_disposition="append",
        # Say "text" for every column, so dlt never guesses that one is a date.
        columns={name: {"data_type": "text", "nullable": True} for name in rows[0]},
    )
