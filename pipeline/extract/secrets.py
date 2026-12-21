"""SSM SecureString values, kept in memory only."""

from __future__ import annotations

import json
import os
from functools import cache
from typing import Any

import boto3

REGION = os.environ.get("AWS_REGION", "eu-central-1")


def ssm_prefix() -> str:
    return os.environ.get("SSM_PREFIX", "/cdebite/shared").rstrip("/")


@cache
def secret(path: str) -> str:
    ssm = boto3.client("ssm", region_name=REGION)
    resp = ssm.get_parameter(Name=f"{ssm_prefix()}/{path}", WithDecryption=True)
    return resp["Parameter"]["Value"]


def secret_json(path: str) -> Any:
    return json.loads(secret(path))
