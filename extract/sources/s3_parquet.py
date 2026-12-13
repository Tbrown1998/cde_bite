"""Parquet files from the bootcamp's S3 bucket with dlt's filesystem source.

The bucket belongs to another AWS account, so I read it with the bootcamp access key
from SSM. dlt remembers the newest file modification time it has loaded and lists
only files newer than that next time; the file URL is the key, so two files with the
same modification time are both loaded once.
"""

from __future__ import annotations

import os
from collections.abc import Iterator

import dlt
import pyarrow as pa
import pyarrow.parquet as pq
from dlt.common.configuration.specs import AwsCredentials
from dlt.common.storages.fsspec_filesystem import FileItemDict
from dlt.extract.resource import DltResource
from dlt.sources.filesystem import filesystem
from fsspec import AbstractFileSystem

from extract.registry import Source
from extract.secrets import REGION, secret


def bootcamp_credentials(source: Source) -> AwsCredentials:
    secret_key = secret(source.secrets["secret_access_key"])
    if os.environ.get("CDEBITE_DRILL") == "bad_credential":
        # Failure drill (the DAG sets this for one table only): a secret key that no longer
        # matches its access key, like one rotated in AWS but not in SSM. S3 rejects every
        # request with SignatureDoesNotMatch, which is what the alert should show.
        secret_key = secret_key[:-4] + "DRIL"
    return AwsCredentials(
        aws_access_key_id=secret(source.secrets["access_key_id"]),
        aws_secret_access_key=secret_key,
        region_name=REGION,
    )


@dlt.transformer(standalone=True)
def parquet_rows(files: list[FileItemDict]) -> Iterator[pa.Table]:
    """Each file as an Arrow table, plus where it came from and when it landed there."""
    for file in files:
        with file.open() as f:
            table = pq.read_table(f)
        rows = table.num_rows
        table = table.append_column("_source_file", pa.array([file["file_url"]] * rows))
        modified = pa.array([file["modification_date"]] * rows, pa.timestamp("us", tz="UTC"))
        yield table.append_column("_source_modified_at", modified)


def s3_parquet_resources(
    source: Source,
    credentials: AwsCredentials | AbstractFileSystem,
    tables: list[str] | None = None,
    bucket_url: str | None = None,
) -> Iterator[DltResource]:
    base = (bucket_url or f"s3://{source.bucket}").rstrip("/")
    for table in source.tables:
        if tables and table.name not in tables:
            continue
        files = filesystem(
            bucket_url=f"{base}/{table.prefix}",
            file_glob="**/*.parquet",
            credentials=credentials,
            incremental=dlt.sources.incremental("modification_date"),
        ).with_name(f"{table.name}_files")
        files.apply_hints(primary_key="file_url")
        rows = files | parquet_rows()
        rows = rows.with_name(table.name)
        rows.apply_hints(write_disposition="append", primary_key=table.primary_key)
        yield rows
