"""Which bronze table each registry table loads into, and where its files are."""

from __future__ import annotations

from dataclasses import dataclass

from pipeline.extract.registry import Registry


@dataclass(frozen=True)
class Target:
    source: str
    table: str
    bronze_table: str
    stage_path: str  # ends in /


def target_for(source: str, table: str) -> Target:
    """supabase.users -> SUPABASE__USERS, reading supabase/users/ in landing."""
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
        src.table(name)  # fail fast on unknown tables
    return [target_for(src.name, name) for name in wanted]
