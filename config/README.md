Pipeline metadata. [`sources.yml`](sources.yml) is the single list of every source table: its key,
how it loads (incremental on a cursor, full copy, or new files) and which SSM secrets it needs.

- My dlt pipelines in [extract/](../extract/README.md) read it to know what to pull.
- Airflow draws an extract, branch and load task per table from it, and dbt declares its sources from the same names.
- `python -m extract.registry` checks it against the rules in `extract/registry.py`. Pre-commit and
  CI run that on every change.
