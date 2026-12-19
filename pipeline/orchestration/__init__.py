"""Pipeline bookkeeping: the run audit and Slack alerts.

Two halves, for two Python environments:
  runner.py      imported by the Airflow DAG (Airflow's Python): starts every piece of
                 work as a separate process and reads its JSON result
  run_audit.py,  run in the pipeline's own environment through `python -m pipeline.orchestration`
  alerts.py      (they need the Snowflake connector, boto3 and Slack)
"""
