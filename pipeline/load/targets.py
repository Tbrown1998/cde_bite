"""Which bronze table each registry table loads into, and where its files are."""

from __future__ import annotations

from dataclasses import dataclass

from pipeline.extract.registry import Registry


@dataclass(frozen=True)
class Target:
    source: str  # registry source, also the dataset folder in landing
    table: str  # registry table, also the table folder in landing
    bronze_table: str  # table name inside CDEBITE_RAW.BRONZE
    stage_path: str  # folder under the landing stage, ending in /


def target_for(source: str, table: str) -> Target:
    """supabase.users -> SUPABASE__USERS, reading supabase/users/ in landing.

    The double underscore keeps the source and table apart even when either name has
    an underscore of its own (bootcamp_s3__app_events).
    """
    return Target(
        source=source,
        table=table,
        bronze_table=f"{source}__{table}".upper(),
        stage_path=f"{source}/{table}/",
    )


def targets(registry: Registry, source: str, tables: list[str] | None = None) -> list[Target]:
    src = registry.source(source)
    wanted = tables or [t.name for t in src.tables]
    for name in wanted:
        src.table(name)  # fail fast on a table that isn't in the registry
    return [target_for(src.name, name) for name in wanted]
