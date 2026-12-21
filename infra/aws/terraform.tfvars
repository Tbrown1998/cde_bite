# Release: 12-char commit SHA published to ECR. Empty keeps the host off.
image_tag = "946679980790"

# terraform -chdir=infra/snowflake output -raw storage_aws_iam_user_arn
snowflake_iam_user_arn = "arn:aws:iam::740021355567:user/6n3f2000-s"
