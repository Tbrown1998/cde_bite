# Snowflake's AWS user for my storage integration (one per Snowflake account, not secret).
# From: terraform -chdir=infra/snowflake output -raw storage_aws_iam_user_arn
snowflake_iam_user_arn = "arn:aws:iam::740021355567:user/6n3f2000-s"
