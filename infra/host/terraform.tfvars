# The release the host runs: the first 12 characters of a commit on main whose image CD
# published to ECR (the Image workflow's summary shows it). Empty keeps the host off.
# The next instance runs it; bash scripts/airflow-host.sh roll replaces a running one now.
image_tag = "1eb94bb1d18e"
