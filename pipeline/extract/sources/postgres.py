"""Tables from a Postgres database (Supabase) with dlt's sql_database source.

The pyarrow backend reads each table in Arrow batches and keeps the Postgres types
(uuid, numeric precision, timestamptz). Incremental tables add a WHERE on the cursor,
so a run only reads rows that changed since the highest value dlt saw last time.
"""

from __future__ import annotations

from collections.abc import Iterator

import dlt
import sqlalchemy as sa
from dlt.extract.resource import DltResource
from dlt.sources.sql_database import sql_table

from pipeline.extract.registry import Source
from pipeline.extract.secrets import secret_json


def supabase_engine(source: Source) -> sa.Engine:
    """An engine for the Supabase session pooler, with credentials from SSM."""
    creds = secret_json(source.secrets["credentials"])
    url = sa.URL.create(
        "postgresql+psycopg2",
        username=creds["username"],
        password=creds["password"],
        host=creds["host"],
        port=int(creds.get("port", 5432)),
        database=creds["database_name"],
        query={"sslmode": "require", "application_name": "cdebite-extract"},
    )
    return sa.create_engine(url, pool_pre_ping=True)


def source_table_names(engine: sa.Engine, schema: str | None) -> dict[str, str]:
    """Lower-case name to the table's real name, since the source may capitalise them."""
    return {name.lower(): name for name in sa.inspect(engine).get_table_names(schema=schema)}


def postgres_resources(
    source: Source, engine: sa.Engine, tables: list[str] | None = None
) -> Iterator[DltResource]:
    real_names = source_table_names(engine, source.db_schema)
    for table in source.tables:
        if tables and table.name not in tables:
            continue
        if table.name not in real_names:
            raise LookupError(f"{source.name}: table {table.name} not found in {source.db_schema}")
        resource = sql_table(
            credentials=engine,
            table=real_names[table.name],
            schema=source.db_schema,
            backend="pyarrow",
            reflection_level="full_with_precision",
            primary_key=table.primary_key,
            write_disposition="append",
            incremental=dlt.sources.incremental(table.cursor) if table.cursor else None,
        )
        yield resource.with_name(table.name)
