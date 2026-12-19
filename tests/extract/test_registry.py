"""The registry rules: the real file passes, each kind of mistake fails."""

from __future__ import annotations

import copy

import pytest
import yaml
from pydantic import ValidationError

from pipeline.extract.registry import REGISTRY_PATH, Registry


def raw() -> dict:
    return yaml.safe_load(REGISTRY_PATH.read_text())


def test_real_registry_is_valid(registry: Registry) -> None:
    assert [s.name for s in registry.sources] == ["supabase", "bootcamp_s3", "sheets"]
    assert sum(len(s.tables) for s in registry.sources) == 12


def test_every_table_has_a_key(registry: Registry) -> None:
    for source in registry.sources:
        for table in source.tables:
            assert table.primary_key, f"{source.name}.{table.name}"


def broken(edit) -> dict:
    data = copy.deepcopy(raw())
    edit(data)
    return data


@pytest.mark.parametrize(
    ("edit", "message"),
    [
        (lambda d: d["sources"][0]["tables"][0].pop("cursor"), "needs a cursor"),
        (lambda d: d["sources"][0]["tables"][5].update(cursor="x"), "only incremental"),
        (lambda d: d["sources"][0]["tables"][5].update(load="new_files"), "prefix"),
        (lambda d: d["sources"][1]["tables"][0].update(prefix="no_slash"), "prefix ending"),
        (lambda d: d["sources"][2]["tables"][0].update(load="incremental", cursor="x"), "can't"),
        (lambda d: d["sources"][0]["secrets"].pop("credentials"), "secrets must be"),
        (lambda d: d["sources"][0]["secrets"].update(credentials="/abs"), "under SSM_PREFIX"),
        (lambda d: d["sources"][0].pop("schema"), "schema is required"),
        (lambda d: d["sources"][1].pop("bucket"), "bucket is required"),
        (lambda d: d["sources"][0]["tables"].append(d["sources"][0]["tables"][0]), "unique"),
        (lambda d: d["sources"].append(d["sources"][0]), "source names must be unique"),
        (lambda d: d["sources"][0]["tables"][0].update(name="Users"), "pattern"),
        (lambda d: d["sources"][0]["tables"][0].update(primary_key=[]), "at least 1"),
        (lambda d: d["sources"][0]["tables"][0].update(typo=1), "Extra inputs"),
        (lambda d: d["landing"].update(layout="{table_name}/{ext}"), "needs {load_id}"),
    ],
)
def test_mistakes_fail(edit, message: str) -> None:
    with pytest.raises(ValidationError, match=message):
        Registry.model_validate(broken(edit))
