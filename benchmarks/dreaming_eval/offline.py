"""No network or models. Import probes and fixed reader policy on two whole original files."""

import asyncio
import json
import logging
import sys
import tempfile
import time
from contextlib import closing
from dataclasses import replace
from pathlib import Path
from unittest.mock import patch

from dreaming import MemorySearch, TaskHarness, TaskSnapshot
from run import PROBES, prepare

from jarvis_connectors.dreamhost.ledger import Project
from jarvis_connectors.dreamhost.service import Index, study
from jarvis_connectors.dreamhost.sources import extract


async def controlled(cfg, session, prompt, instructions):
    # Identical 5,300-character read policy in every run. Only host partition/focus differ.
    n = session.library.starting[0]
    read = await session.call("read_sources", {"doc_ids": [n]})
    assert "error" not in read
    page = await session.call(
        "create_wiki", {"title": "Probe", "body": "Probe", "sources": [n]}
    )
    assert "error" not in page


async def raw_only(pool, root):
    # Same local index, query, budget, and expansion. No published Wiki or notes.
    paths, _ = prepare(pool, root)
    p = Project.create(root, "L1")
    ids = p.ingest(paths)
    s = await p.snapshot()
    hits = {}
    with closing(Index(s)) as index:
        context = TaskHarness(None, s.store).context(
            TaskSnapshot(s.scope, "raw", 1, ()),
            search=MemorySearch(s.scope, index.retrieve),
        )
        for budget in (1100, 8000):
            rows = {}
            for name, query, gold in PROBES:
                packet = await context.build_context(query, budget=budget, limit=8)
                expanded = set()
                for item in packet["items"]:
                    for handle in item.get("evidence", []):
                        page = await context.read_evidence(handle)
                        expanded.update(
                            i
                            for i, k in enumerate(ids)
                            if s.sources[k].text == page["text"]
                        )
                rows[name] = {
                    "expanded": sorted(expanded),
                    "hit": all(i in expanded for i, _ in gold),
                }
            hits[budget] = rows
    return hits


async def run(pool, root):
    logging.disable(logging.WARNING)
    results = {}
    for ext in ["txt", "md", "csv", "xlsx", "docx", "pdf"]:
        rows = []
        paths = sorted(pool.rglob("*." + ext), key=lambda p: p.name)
        for path in paths[:5]:
            start = time.perf_counter()
            row = {"file": path.name, "bytes": path.stat().st_size}
            try:
                m = extract(path)
                chunks = [
                    c
                    for _, cs in m.library("00000000-0000-4000-a000-000000000001", 1)
                    for c in cs
                ]
                row.update(
                    chars=len(m.text),
                    anchors=len(m.anchors),
                    chunks=len(chunks),
                    complete="".join(c.text for c in chunks) == m.text,
                )
            except Exception as e:  # noqa: BLE001 - record failures by class only
                row["error"] = type(e).__name__
            rows.append({**row, "ms": round(1000 * (time.perf_counter() - start), 2)})
        results[ext] = {"count": len(paths), "probes": rows}
    whole = [
        extract(next(pool.rglob("clip_" + k + ".md"))) for k in ["83e392e9", "42980653"]
    ]
    report = {
        "raw_only": await raw_only(pool, root),
        "formats": results,
        "files": [m.title for m in whole],
        "total_chars": sum(len(m.text) for m in whole),
    }
    for split in (False, True):
        p = Project.create(root, "partition" if split else "whole")
        ids = p.add(
            p.version(),
            [(m.title, m if split else replace(m, section=5000000)) for m in whole],
        )
        state = await p.snapshot()
        keys = [d for d, cs in state.library.items() if str(cs[0].input_id) == ids[0]]
        gains = []
        with patch("dreaming.agent.runtime.research", controlled):
            for k in [keys[0], keys[int(split)]]:
                metrics = await study(p, "codex", focus=[k])
                gains.append(metrics["gain"])
        restored = await p.snapshot()
        report["split" if split else "whole"] = {
            "docs": len(state.library),
            "gains": gains,
            "covered": sum(restored.covered(d) for d in restored.library),
        }
    return report


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as d:
        result = asyncio.run(run(Path(sys.argv[1]), Path(d)))
        print(json.dumps(result, indent=2))
