"""Reads the new Parquet files of one table from the S3 source bucket."""

import dlt
import pyarrow as pa
import pyarrow.parquet as pq
from dlt.common.configuration.specs import AwsCredentials
from dlt.sources.filesystem import filesystem

from pipeline.sources import Source, Table
from pipeline.ssm import REGION, secret


def connect(source: Source) -> AwsCredentials:
    return AwsCredentials(
        aws_access_key_id=secret(source.secrets["access_key_id"]),
        aws_secret_access_key=secret(source.secrets["secret_access_key"]),
        region_name=REGION,
    )


@dlt.transformer(standalone=True)
def parquet_rows(files):
    """Every row of each file, plus where the row came from."""
    for file in files:
        with file.open() as f:
            rows = pq.read_table(f)
        url = pa.array([file["file_url"]] * rows.num_rows)
        modified = pa.array(
            [file["modification_date"]] * rows.num_rows, pa.timestamp("us", tz="UTC")
        )
        rows = rows.append_column("_source_file", url)
        yield rows.append_column("_source_modified_at", modified)


def read(source: Source, table: Table):
    files = filesystem(
        bucket_url=f"{source.bucket_url}/{table.prefix}",
        file_glob="**/*.parquet",
        credentials=connect(source),
        # Files land up to 55 days late, so go by modification time, not the date in the path.
        incremental=dlt.sources.incremental("modification_date"),
    ).with_name(f"{table.name}_files")
    files.apply_hints(primary_key="file_url")

    rows = (files | parquet_rows()).with_name(table.name)
    rows.apply_hints(write_disposition="append", primary_key=table.primary_key)
    return rows
