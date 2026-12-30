"""Exact half-open character intervals returned by the host, independent of citation rights."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import ClassVar

from .specs import tool


@dataclass
class Coverage:
    spans: dict[str, list[tuple[int, int]]] = field(default_factory=dict)

    def add(self, key, start, size):
        if size <= 0:
            return
        spans = self.spans.setdefault(key, [])
        spans.append((start, start + size))
        merged: list[tuple[int, int]] = []
        for a, b in sorted(spans):
            if merged and merged[-1][1] >= a:
                merged[-1] = merged[-1][0], max(merged[-1][1], b)
            else:
                merged.append((a, b))
        self.spans[key] = merged

    def counts(self):
        return {
            kind: sum(key.startswith(kind + ":") for key in self.spans) for kind in ("doc", "event")
        }

    specs: ClassVar = [
        tool(
            "source_coverage",
            "Inspect read and missing character ranges [start,end) per source across this run. "
            "No citation rights. start is the position in this listing.",
            {
                "start": {"type": "integer", "minimum": 0},
                "kind": {"enum": ["doc", "event"], "type": "string"},
            },
        )
    ]

    async def perform(self, session, fn, args):
        def sources():
            if session.task and args.get("kind") != "doc":
                for i, event in enumerate(session.task.snapshot.events):
                    yield f"event:{i}", len(event.text)
            if session.library and args.get("kind") != "event":
                for i, doc in session.library.docs.items():
                    yield f"doc:{i}", len(doc.text)

        start = args.get("start", 0)
        items = list(sources())
        rows = []
        for key, length in items[start : start + 60]:
            seen = self.spans.get(key, [])
            gaps = []
            pos = 0
            for a, b in seen:
                if pos < a:
                    gaps.append((pos, a))
                pos = b
            if pos < length:
                gaps.append((pos, length))
            rows.append({"source": key, "chars": length, "read": seen, "missing": gaps})
        return {"results": rows, "total": len(items)}

    def record(self, session, fn, row):
        pass  # Metadata never grants L1 access.
