"""Copy what's new in one table into the landing bucket, as Parquet.

python -m pipeline.extract supabase orders
"""

import json
import os
import sys

import dlt

from pipeline.extract import google_sheets, postgres, s3_parquet
from pipeline.sources import Source, Table, find

READERS = {
    "postgres": postgres.read,
    "s3_parquet": s3_parquet.read,
    "google_sheets": google_sheets.read,
}

# dlt settings: stamp every row with its load, and send no usage pings.
os.environ["NORMALIZE__PARQUET_NORMALIZER__ADD_DLT_ID"] = "true"
os.environ["NORMALIZE__PARQUET_NORMALIZER__ADD_DLT_LOAD_ID"] = "true"
os.environ["RUNTIME__DLTHUB_TELEMETRY"] = "false"


def extract(source: Source, table: Table) -> dict[str, int]:
    pipeline = dlt.pipeline(
        # dlt finds its bookmarks by these names, so renaming one means a full reload.
        pipeline_name=f"cdebite_{source.name}",
        dataset_name=source.name,
        pipelines_dir=os.environ.get("EXTRACT_PIPELINES_DIR"),
        destination=dlt.destinations.filesystem(
            bucket_url=os.environ["LANDING_BUCKET_URL"],
            layout="{table_name}/{YYYY}/{MM}/{DD}/{load_id}.{file_id}.{ext}",
            max_state_files=0,  # keep every state file: landing refuses deletes
        ),
    )

    @dlt.source(name=source.name, max_table_nesting=0)
    def one_table():
        return READERS[source.kind](source, table)

    pipeline.run(one_table(), loader_file_format="parquet").raise_on_failed_jobs()
    counts = pipeline.last_trace.last_normalize_info.row_counts
    return {"rows": counts.get(table.name, 0)}


if __name__ == "__main__":
    print(json.dumps(extract(*find(*sys.argv[1:3]))))
