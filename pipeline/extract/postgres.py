"""Reads one Supabase (Postgres) table."""

import json

import dlt
import sqlalchemy as sa
from dlt.sources.sql_database import sql_table

from pipeline.sources import Source, Table
from pipeline.ssm import secret


def connect(source: Source) -> sa.Engine:
    login = json.loads(secret(source.secrets["credentials"]))
    return sa.create_engine(
        sa.URL.create(
            "postgresql+psycopg2",
            username=login["username"],
            password=login["password"],
            host=login["host"],
            port=int(login.get("port", 5432)),
            database=login["database_name"],
            query={"sslmode": "require", "application_name": "cdebite-extract"},
        )
    )


def read(source: Source, table: Table):
    engine = connect(source)
    # The source may write table names with capitals.
    names = {n.lower(): n for n in sa.inspect(engine).get_table_names(schema=source.db_schema)}
    return sql_table(
        credentials=engine,
        table=names[table.name],
        schema=source.db_schema,
        backend="pyarrow",  # keeps the Postgres types, so money stays a decimal
        reflection_level="full_with_precision",
        primary_key=table.primary_key,
        write_disposition="append",
        incremental=dlt.sources.incremental(table.cursor) if table.cursor else None,
    ).with_name(table.name)
