#!/usr/bin/env python3
"""Store my 4 sheet IDs in SSM so the Airflow host can find the sheets.

Reads GOOGLE_SHEET_IDS from my git-ignored .env, opens each sheet with my read-only
service account to learn which registry table it is (by the sheet's title), and
writes a JSON map of table name to sheet ID to /cdebite/shared/google/sheet_ids as a
SecureString on my data key. The IDs stay out of this public repo.

    uv run python scripts/store-sheet-ids.py
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

import boto3
import gspread

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from pipeline.extract.registry import load_registry  # noqa: E402
from pipeline.extract.secrets import REGION, secret_json, ssm_prefix  # noqa: E402

KEY_ALIAS = "alias/cdebite-data"
TAGS = {
    "Project": "cdebite",
    "Environment": "shared",
    "Owner": "Tbrown1998",
    "ManagedBy": "manual",
    "Component": "extract",
    "Repo": "cde_bite",
}


def env_sheet_ids() -> list[str]:
    env = Path(__file__).resolve().parents[1] / ".env"
    text = env.read_text() if env.exists() else ""
    match = re.search(r'^GOOGLE_SHEET_IDS="?([^"\n]*)"?$', text, re.MULTILINE)
    ids = match.group(1).split() if match else []
    if not ids:
        sys.exit("GOOGLE_SHEET_IDS is empty in .env")
    return ids


def snake(name: str) -> str:
    return re.sub(r"[^0-9a-z]+", "_", name.strip().lower()).strip("_")


def main() -> int:
    source = load_registry().source("sheets")
    wanted = {t.name for t in source.tables}
    key = secret_json(source.secrets["service_account_key"])
    client = gspread.service_account_from_dict(key, scopes=gspread.auth.READONLY_SCOPES)

    mapping: dict[str, str] = {}
    for sheet_id in env_sheet_ids():
        title = snake(client.open_by_key(sheet_id).title)
        if title not in wanted:
            sys.exit(f"sheet titled {title!r} isn't a table in the registry: {sorted(wanted)}")
        mapping[title] = sheet_id
    missing = wanted - set(mapping)
    if missing:
        sys.exit(f"no sheet in .env for {sorted(missing)}")

    name = f"{ssm_prefix()}/{source.secrets['sheet_ids']}"
    ssm = boto3.client("ssm", region_name=REGION)
    ssm.put_parameter(
        Name=name,
        Description="Table name to Google Sheet ID for my dlt sheets pipeline",
        Value=json.dumps(mapping, sort_keys=True),
        Type="SecureString",
        KeyId=KEY_ALIAS,
        Overwrite=True,
    )
    ssm.add_tags_to_resource(
        ResourceType="Parameter",
        ResourceId=name,
        Tags=[{"Key": k, "Value": v} for k, v in TAGS.items()],
    )
    for table in sorted(mapping):
        print(f"  {table:<34} -> sheet ...{mapping[table][-6:]}")
    print(f"Stored {len(mapping)} sheet IDs in {name} ({KEY_ALIAS})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
