"""The source registry (config/sources.yml): its rules, and loading it.

Run `python -m extract.registry` to check the file. Pre-commit and CI do that on
every change, so a broken registry never reaches a scheduled run.
"""

from __future__ import annotations

import sys
from pathlib import Path
from typing import Literal

import yaml
from pydantic import BaseModel, ConfigDict, Field, ValidationError, model_validator

REGISTRY_PATH = Path(__file__).resolve().parents[1] / "config" / "sources.yml"

Name = Field(pattern=r"^[a-z][a-z0-9_]*$", max_length=63)
LoadType = Literal["incremental", "full_refresh_append", "new_files"]
SourceKind = Literal["postgres", "s3_parquet", "google_sheets"]

# The secrets each kind of source needs, by role.
REQUIRED_SECRETS: dict[str, set[str]] = {
    "postgres": {"credentials"},
    "s3_parquet": {"access_key_id", "secret_access_key"},
    "google_sheets": {"service_account_key", "sheet_ids"},
}
# The load types each kind of source supports.
ALLOWED_LOADS: dict[str, set[str]] = {
    "postgres": {"incremental", "full_refresh_append"},
    "s3_parquet": {"new_files"},
    "google_sheets": {"full_refresh_append"},
}


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)


class Table(Strict):
    name: str = Name
    primary_key: list[str] = Field(min_length=1)
    load: LoadType
    cursor: str | None = None
    prefix: str | None = None

    @model_validator(mode="after")
    def cursor_matches_load(self) -> Table:
        if self.load == "incremental" and not self.cursor:
            raise ValueError(f"{self.name}: an incremental table needs a cursor column")
        if self.load != "incremental" and self.cursor:
            raise ValueError(f"{self.name}: only incremental tables take a cursor")
        if self.load == "new_files" and not (self.prefix and self.prefix.endswith("/")):
            raise ValueError(f"{self.name}: new_files needs a prefix ending in /")
        if self.load != "new_files" and self.prefix:
            raise ValueError(f"{self.name}: only new_files tables take a prefix")
        return self


class Source(Strict):
    name: str = Name
    kind: SourceKind
    description: str = Field(min_length=10)
    secrets: dict[str, str]
    tables: list[Table] = Field(min_length=1)
    # "schema" is a pydantic method name, so the field takes an alias
    db_schema: str | None = Field(default=None, alias="schema")
    bucket: str | None = None

    @model_validator(mode="after")
    def fits_its_kind(self) -> Source:
        missing = REQUIRED_SECRETS[self.kind] - set(self.secrets)
        extra = set(self.secrets) - REQUIRED_SECRETS[self.kind]
        if missing or extra:
            raise ValueError(
                f"{self.name}: secrets must be exactly {sorted(REQUIRED_SECRETS[self.kind])}"
            )
        for role, path in self.secrets.items():
            if path.startswith("/") or not path.strip():
                raise ValueError(f"{self.name}: secret {role} must be a path under SSM_PREFIX")
        if (self.kind == "postgres") != bool(self.db_schema):
            raise ValueError(f"{self.name}: schema is required for postgres and only for it")
        if (self.kind == "s3_parquet") != bool(self.bucket):
            raise ValueError(f"{self.name}: bucket is required for s3_parquet and only for it")
        names = [t.name for t in self.tables]
        if len(names) != len(set(names)):
            raise ValueError(f"{self.name}: table names must be unique")
        for t in self.tables:
            if t.load not in ALLOWED_LOADS[self.kind]:
                raise ValueError(f"{self.name}.{t.name}: {self.kind} can't load as {t.load}")
        return self

    def table(self, name: str) -> Table:
        for t in self.tables:
            if t.name == name:
                return t
        raise KeyError(f"{self.name} has no table {name}")


class Landing(Strict):
    layout: str
    file_format: Literal["parquet"]

    @model_validator(mode="after")
    def keeps_file_names_unique(self) -> Landing:
        for placeholder in ("{table_name}", "{load_id}", "{file_id}", "{ext}"):
            if placeholder not in self.layout:
                raise ValueError(f"landing.layout needs {placeholder}")
        return self


class Registry(Strict):
    version: Literal[1]
    landing: Landing
    sources: list[Source] = Field(min_length=1)

    @model_validator(mode="after")
    def unique_sources(self) -> Registry:
        names = [s.name for s in self.sources]
        if len(names) != len(set(names)):
            raise ValueError("source names must be unique")
        return self

    def source(self, name: str) -> Source:
        for s in self.sources:
            if s.name == name:
                return s
        known = ", ".join(s.name for s in self.sources)
        raise KeyError(f"no source {name!r} in the registry (known: {known})")


def load_registry(path: Path = REGISTRY_PATH) -> Registry:
    with path.open(encoding="utf-8") as f:
        return Registry.model_validate(yaml.safe_load(f))


def main(argv: list[str]) -> int:
    paths = [Path(p) for p in argv] or [REGISTRY_PATH]
    failed = False
    for path in paths:
        try:
            reg = load_registry(path)
        except (ValidationError, OSError, yaml.YAMLError) as err:
            print(f"FAIL {path}\n{err}")
            failed = True
            continue
        tables = sum(len(s.tables) for s in reg.sources)
        print(f"OK   {path}: {len(reg.sources)} sources, {tables} tables")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
