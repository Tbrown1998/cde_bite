"""Reads my secrets from AWS SSM Parameter Store. They stay in memory."""

import os

import boto3

REGION = os.environ.get("AWS_REGION", "eu-central-1")


def secret(name: str) -> str:
    prefix = os.environ.get("SSM_PREFIX", "/cdebite/shared")
    ssm = boto3.client("ssm", region_name=REGION)
    response = ssm.get_parameter(Name=f"{prefix}/{name}", WithDecryption=True)
    return response["Parameter"]["Value"]
