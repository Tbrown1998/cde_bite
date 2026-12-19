# The release the host runs: the first 12 characters of a commit on main whose image CD
# published to ECR (the Image workflow's summary shows it). Empty keeps the host off.
# The next instance runs it; bash scripts/airflow-host.sh roll replaces a running one now.
image_tag = "946679980790"

# Snowflake's AWS user for my storage integration (one per Snowflake account, not secret).
# From: terraform -chdir=infra/snowflake output -raw storage_aws_iam_user_arn
snowflake_iam_user_arn = "arn:aws:iam::740021355567:user/6n3f2000-s"
