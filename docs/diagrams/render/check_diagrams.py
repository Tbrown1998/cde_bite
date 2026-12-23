"""Fails when a diagram source changed but its pictures weren't redrawn (manifest.json hashes)."""

from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path

DIAGRAMS = Path(__file__).resolve().parent.parent
RENDERER_FILES = ("render.mjs", "theme.json")


def main() -> int:
    manifest_path = DIAGRAMS / "manifest.json"
    manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else {}
    sources = {
        p.stem: p
        for p in sorted((DIAGRAMS / "src").glob("*.mmd")) + sorted((DIAGRAMS / "src").glob("*.svg"))
    }
    problems: list[str] = []

    renderer = hashlib.sha256(
        "\n".join((DIAGRAMS / "render" / f).read_text() for f in RENDERER_FILES).encode()
    ).hexdigest()
    if manifest.get("_renderer") != renderer:
        problems.append("render.mjs or theme.json changed since the pictures were drawn")

    for name, path in sources.items():
        entry = manifest.get(name)
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        if entry is None:
            problems.append(f"{name}: never rendered")
            continue
        if entry.get("sha256") != digest:
            problems.append(f"{name}: source changed since its pictures were drawn")
        wanted = ["png", "svg"] + (["gif"] if entry.get("animated") else [])
        for kind in wanted:
            if not (DIAGRAMS / kind / f"{name}.{kind}").exists():
                problems.append(f"{name}: {kind}/{name}.{kind} is missing")

    for name in manifest:
        if name != "_renderer" and name not in sources:
            problems.append(f"{name}: in manifest.json but its source in src/ is gone")

    if problems:
        print("Diagrams out of date. Run: bash docs/diagrams/render/render-diagrams.sh")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    print(f"All {len(sources)} diagrams match their sources.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
