"""Secrets from SSM Parameter Store, decrypted into memory only.

On my laptop boto3 signs in with my AWS profile; on the Airflow host it uses the
instance role, which may read only the parameters my pipeline needs.
"""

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
    """One parameter's value. Cached for the life of the process, never written to disk."""
    ssm = boto3.client("ssm", region_name=REGION)
    resp = ssm.get_parameter(Name=f"{ssm_prefix()}/{path}", WithDecryption=True)
    return resp["Parameter"]["Value"]


def secret_json(path: str) -> Any:
    return json.loads(secret(path))
