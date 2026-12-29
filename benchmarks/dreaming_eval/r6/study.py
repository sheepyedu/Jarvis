"""Run production defaults. Store databases and raw inputs ONLY in the private work dir."""

import asyncio
import hashlib
import json
import os
import secrets
import shutil
import sys
from pathlib import Path

from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import study


def inventory():
    home = Path(os.getenv("CODEX_HOME", Path.home() / ".codex"))
    rows = {}
    for path, _, files in os.walk(home, followlinks=False):
        for name in files:
            p = Path(path) / name
            try:
                stat = p.lstat()
            except FileNotFoundError:
                continue
            rows[str(p.relative_to(home))] = [stat.st_size, stat.st_mtime_ns]
    return rows


def diff(a, b):
    salt = secrets.token_bytes(32)
    rows = []
    for k in sorted(a.keys() | b.keys()):
        if a.get(k) == b.get(k):
            continue
        top = k.split("/")[0]
        group = (
            top
            if top
            in {
                "sessions",
                "archived_sessions",
                "tmp",
                "log",
                "skills",
                "auth.json",
                "config.toml",
                "history.jsonl",
                "models_cache.json",
            }
            else "other"
        )
        if (
            top.split("_")[0] in {"state", "memories", "queue", "goals", "logs"}
            and ".sqlite" in top
        ):
            group = "sqlite"
        rows.append(
            {
                "path_id": hashlib.sha256(salt + k.encode()).hexdigest()[:16],
                "group": group,
                "before": a.get(k),
                "after": b.get(k),
            }
        )
    return {"before": len(a), "after": len(b), "changed": rows}


async def run(pool, root, mode):
    base = root / mode
    if mode in ("standard", "conflicts") and not base.exists():
        from corpus import corpus

        frozen = root / "medium"
        if not frozen.exists():
            project = Project.create(frozen, "medium")
            project.add(project.version(), corpus(pool))
            (frozen / "key").write_text(project.id)
        shutil.copytree(frozen, base)
    if (base / "key").exists():
        p = Project(base, (base / "key").read_text())
    else:
        p = Project.create(base, mode)
        p.ingest(
            [
                next(pool.rglob("clip_" + name + ".md"))
                for name in ("83e392e9", "42980653")
            ]
        )
        (base / "key").write_text(p.id)
    for n in range(p.version().head + 1, 4 if mode == "long" else 2):
        before = inventory()

        def progress(e):
            print(json.dumps(e), flush=True)

        meta = await study(
            p, progress=progress, **({"conflicts": True} if mode == "conflicts" else {})
        )
        delta = diff(before, inventory())
        s = await p.snapshot()
        docs = [
            {
                "n": i,
                "chars": len(d.text),
                "covered": s.covered(d.id),
                "spans": s.coverage.spans.get(d.id, []),
                "touched": sum(
                    any(
                        a < d.offsets[c.chunk_id] + len(c.text)
                        and b > d.offsets[c.chunk_id]
                        for a, b in s.coverage.spans.get(d.id, [])
                    )
                    for c in d.chunks
                ),
                "chunks": len(d.chunks),
            }
            for i, d in s.vault().docs.items()
        ]
        report = {
            "metrics": meta,
            "documents": docs,
            "pages": len(s.pages),
            "home": delta,
        }
        (root / f"{mode}{n}.json").write_text(json.dumps(report, indent=2) + "\n")
        print(mode, n, "published", meta["gain"], len(s.pages), flush=True)
        if mode == "long" and all(d["covered"] == d["chars"] for d in docs):
            break


if __name__ == "__main__":
    os.umask(0o077)
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "r5"))
    asyncio.run(run(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]))
