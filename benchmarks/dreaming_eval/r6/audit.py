"""Separate page types, widths and support in actual tool-return intervals."""

from __future__ import annotations

import asyncio
import json
import sqlite3
import sys
import tempfile
from collections import Counter, defaultdict
from contextlib import closing
from pathlib import Path

from jarvis_connectors.dreamhost.anchors import amounts
from jarvis_connectors.dreamhost.ledger import Project


def check(s):
    # The integer document number may change between releases; map it on the
    # prefix actually being audited, and only classify this run's last edits.
    vault = s.vault()
    docs = {d.id: (i, d) for i, d in vault.docs.items()}
    chunks = s.chunks
    pages = {p.wiki_id: p for p in s.pages}
    locations = defaultdict(list)
    for key, c in chunks.items():
        i, d = docs[c.document_id]
        for value, a, b in amounts(c.text):
            locations[value].append((key, i, d.offsets[key] + a, d.offsets[key] + b))
    events = s.metrics["events"]
    totals = defaultdict(Counter)
    rows = []
    for p in s.pages:
        direct = {r.key for r in p.citations}
        linked = {
            r.key
            for target in p.links
            if target in pages
            for r in pages[target].citations
        }
        last = next(
            (
                i
                for i in reversed(range(len(events)))
                if events[i].get("page") == p.page_id
                and events[i].get("version") == p.version
            ),
            None,
        )
        edit = events[last] if last is not None else {}
        width = "index" if not direct else "small" if len(direct) <= 16 else "wide"
        phase = (
            "no_current_edit"
            if last is None
            else "post"
            if edit.get("compactions")
            else "pre"
        )
        counts = Counter()
        for token, _, _ in amounts(p.body):
            support = [x for x in locations[token] if x[0] in direct]
            if support:
                counts["cited"] += 1
                if last is not None:
                    status = "not_reopened"
                    for e in events[:last]:
                        if not e.get("ok"):
                            continue
                        if any(
                            d == i and x <= a and b <= y
                            for d, x, y in e.get("ranges", ())
                            for _, i, a, b in support
                        ):
                            status = (
                                "current"
                                if (e["context"], e["compactions"])
                                == (edit["context"], edit["compactions"])
                                else "earlier_context"
                            )
                    counts[status] += 1
            elif not direct and any(k in linked for k, *_ in locations[token]):
                counts["via_link"] += 1
            else:
                counts["other" if locations[token] else "missing"] += 1
        totals[width].update(counts)
        totals[phase].update(counts)
        totals["all"].update(counts)
        rows.append(
            {
                "page": p.page_id,
                "version": p.version,
                "kind": p.page_type,
                "phase": phase,
                "refs": len(direct),
                "counts": counts,
            }
        )
    return {"pages": rows, "counts": totals}


async def audit(folder):
    key = next(
        f.read_text()
        for f in (folder / "key", folder / "project", folder.parent / "base" / "key")
        if f.exists()
    )
    p = Project(folder, key)
    out = []
    for n in range(1, p.version().head + 1):
        with tempfile.TemporaryDirectory() as d:
            q = Project(Path(d), key)
            with p.connection() as db, closing(sqlite3.connect(q.path)) as dest:
                db.backup(dest)
            with q.connection(write=True) as db:
                db.execute("DELETE FROM releases WHERE id>?", (n,))
                db.execute("UPDATE project SET head=?", (n,))
            s = await q.snapshot()
            out.append(check(s))
    return out


if __name__ == "__main__":
    print(json.dumps(asyncio.run(audit(Path(sys.argv[1]))), indent=2))
