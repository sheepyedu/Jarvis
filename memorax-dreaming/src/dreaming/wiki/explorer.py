"""Session-local research tools and read receipts over the shared Wiki."""

from __future__ import annotations

import asyncio
import subprocess
from collections import defaultdict
from dataclasses import dataclass, field
from importlib.resources import files

from dreaming.agent.notes import Reference, Scope
from dreaming.agent.sandbox import SHELL, container_shell

from .evidence import require_current, require_versions
from .fast import LibrarySearch, Search, search
from .specs import AGENDA, INDEX, TOOLS
from .vault import Vault, window


def batches(docs, agenda, starting):
    groups = defaultdict(list)
    for n in starting:
        groups[docs[n].matter].append(n)

    def key(m):
        if agenda["order"] == "size":
            return len(groups[m]), m
        if agenda["order"] == "folder":
            return docs[groups[m][0]].path.split("/")[-1].partition("-")[2], m
        return m

    result = []
    target = agenda["target_files"]
    for matter in sorted(groups, key=key):
        # Keep a matter together where possible, even if not every file fits
        # in the preceding batch. A single large matter must still be paged.
        group = groups[matter]
        if result and len(result[-1]) + len(group) <= target:
            result[-1].extend(group)
        else:
            result.extend(group[i : i + target] for i in range(0, len(group), target))
    return result


_RESEARCH = files(__package__).joinpath("research.md").read_text(encoding="utf-8")
_READ_ONLY = {
    "fast_search",
    "list_sources",
    "read_sources",
    "scan_sources",
    "catalog",
    "search_wiki",
    "list_wiki",
    "read_wiki",
}


@dataclass
class LibrarySkill:
    scope: Scope
    vault: Vault
    fast: Search | LibrarySearch | None
    starting: list[int]
    role: str = "review"
    store: object | None = None
    seen: set[str] = field(default_factory=set, init=False)
    viewed: set[int] = field(default_factory=set, init=False)

    def __post_init__(self):
        self.docs = self.vault.docs
        self._ids = {doc.id: n for n, doc in self.docs.items()}
        if self.vault.scope is not None and self.vault.scope != self.scope:
            raise ValueError("Wrong Wiki scope")
        if any(
            (c.primary_industry, c.primary_track) != (self.scope.industry, self.scope.track)
            for doc in self.docs.values()
            for c in doc.chunks
        ):
            raise ValueError("Wrong document scope")
        self.vault.scope = self.scope
        self._chunks = {c.chunk_id: c for doc in self.docs.values() for c in doc.chunks}

    def instructions(self, *, read_only):
        purpose = (
            "You may consult the read-only document library and Wiki." if read_only else _RESEARCH
        )
        return purpose + (
            "\nFor L2 notes or next-step suggestions, use doc:N for text read from document N. "
            "A listing or Wiki page alone is not L1 evidence."
        )

    def tools(self, *, read_only):
        specs = [t for t in TOOLS if self.fast is not None or t["name"] != "fast_search"]
        if read_only:
            return [t for t in specs if t["name"] in _READ_ONLY]
        if self.role == "plan":
            specs.append(AGENDA)
        if self.role in ("review", "followup"):
            specs.append(INDEX)
        return specs

    def _grant(self, session, doc, start, size):
        session.covered(f"doc:{self._ids[doc.id]}", start, size)
        for chunk_id in doc.intersect(start, size):
            self.seen.add(chunk_id)
            session.grant(
                f"doc:{self._ids[doc.id]}",
                Reference("chunk", chunk_id, str(doc.chunks[0].revision)),
            )

    async def verify(self, conn, refs):
        refs = {r for r in refs if r.kind == "chunk"}
        ids = {r.key for r in refs}
        if ids:
            chunks = [c for doc in self.docs.values() for c in doc.chunks if c.chunk_id in ids]
            if refs != {Reference("chunk", c.chunk_id, str(c.revision)) for c in chunks}:
                raise ValueError("Unknown library reference")
            await require_current(conn, self.scope, chunks)

    def inventory(self):
        grouped = defaultdict(list)
        for doc in self.docs.values():
            grouped[doc.matter].append(doc.path.split("/")[-1])
        return [[m, len(names), names[:3], names[len(names) // 2]] for m, names in grouped.items()]

    def _candidates(self, session, needles):
        if not session.workspace:  # in-memory sessions and replay
            return self.docs.values()
        # Use one fixed-string pass over the immutable files, even when a
        # command returned hundreds of excerpts. No shell or model arguments.
        scan = subprocess.run(
            ["rg", "--no-config", "--no-ignore", "--text", "-Fl0", "-f", "-", "public"],
            cwd=session.workspace,
            input="\n".join(needles).encode(),
            stdout=subprocess.PIPE,
            timeout=90,
            check=False,
        )
        if scan.returncode not in (0, 1):
            raise RuntimeError("Cannot verify shell excerpts")
        paths = set(scan.stdout.decode().split("\0"))
        return (d for d in self.docs.values() if d.path in paths)

    def consume_shell(self, session, value):
        text = value[: session.left]
        session.left -= len(text)
        # Filenames, commands and fabricated document numbers cannot confer
        # citation rights. Match literal output against immutable source text.
        needles = set()
        for line in text.splitlines():
            for pos in range(0, len(line) - 23, 24):
                part = line[pos : pos + 32].strip()
                if len(part) >= 24 and "\0" not in part:
                    needles.add(part)
        if needles:
            hits = {}
            for doc in self._candidates(session, needles):
                for part in tuple(needles):
                    pos = doc.text.find(part)
                    if pos < 0:
                        continue
                    if part in hits or doc.text.find(part, pos + 1) >= 0:
                        hits.pop(part, None)
                        needles.remove(part)
                    else:
                        hits[part] = (doc, pos)
            for part, (doc, pos) in hits.items():
                self._grant(session, doc, pos, len(part))
        return text or "Read budget exhausted. Publish and finish."

    def _sources(self, fn, a):
        start = max(0, a.get("start", 0))
        if fn == "read_sources":
            ids = a["doc_ids"][:12]
            size = min(max(100, a.get("size", 5300)), 19000 // max(1, len(ids)))
            rows = []
            for n in ids:
                if n not in self.docs:
                    continue
                doc = self.docs[n]
                pos = start
                if needle := a.get("find"):
                    at = doc.text.lower().find(needle.lower(), start)
                    if at < 0:
                        rows.append({"doc_id": n, "path": doc.path, "note": "literal not found"})
                        continue
                    pos = max(0, at - size // 3)
                rows.append(
                    {
                        "doc_id": n,
                        "path": doc.path,
                        "start": pos,
                        "chars": len(doc.text),
                        "text": doc.text[pos : pos + size],
                    }
                )
            return {"results": rows}
        ids = self.docs
        if fn == "scan_sources":
            ids = a.get("doc_ids") or (
                [i for i, d in self.docs.items() if d.matter in a["matters"]]
                if a.get("matters")
                else self.starting
            )
        ids = [
            i
            for i in ids
            if i in self.docs and a.get("contains", "").lower() in self.docs[i].path.lower()
        ]
        if fn == "list_sources":
            selected = ids[start : start + min(140, max(1, a.get("limit", 100)))]
            return {"total": len(ids), "results": [[n, self.docs[n].path] for n in selected]}
        selected = ids[start : start + min(80, max(1, a.get("limit", 50)))]
        cap = min(36000 // max(1, len(selected)), max(100, a.get("size", 650)))
        head = cap * 4 // 5
        rows = []
        for n in selected:
            doc = self.docs[n]
            t = doc.text
            text = t if len(t) <= cap else t[:head] + " […] " + t[-(cap - head) :]
            rows.append({"doc_id": n, "path": doc.path, "chars": len(t), "text": text})
        end = start + len(rows)
        return {"results": rows, "total": len(ids), "next_offset": end if end < len(ids) else None}

    async def _search(self, a):
        query = a["query"].strip()
        if not 1 <= len(query) <= 3000:
            raise ValueError("Query must have 1–3000 characters")
        ids = {
            d.id: i
            for i, d in self.docs.items()
            if (not a.get("doc_ids") or i in a["doc_ids"])
            and (not a.get("matter") or d.matter == a["matter"])
        }
        if not ids:
            return []
        rows = []
        limit = min(8, max(1, a.get("k", 8)))
        for c in await search(self.fast, query, ids, self.docs, limit, self.scope, self.store):
            n = ids[c.document_id]
            doc = self.docs[n]
            pos, text = window(c.text, query, 2700)
            rows.append(
                {
                    "doc_id": n,
                    "path": doc.path,
                    "start": doc.offsets[c.chunk_id] + pos,
                    "text": text,
                }
            )
        return rows

    async def perform(self, session, fn, a):
        if fn == "set_agenda":
            if not a["guidance"].strip():
                raise ValueError("Guidance required")
            self.vault.agenda = a
            return {"saved": True, "contexts": len(batches(self.docs, a, self.starting))}
        if fn in ("create_wiki", "update_wiki", "merge_wiki", "delete_wiki", "create_index"):
            return self.vault.edit(fn, a, self.seen, self.viewed)
        if session.left < 600:
            raise ValueError("Read budget used up. Write and finish now.")
        if fn == SHELL["name"]:
            if not a["command"].strip():
                raise ValueError("Provide a Bash command")
            status, output = await container_shell(
                session.shell_image, session.workspace, a["command"]
            )
            text = await asyncio.to_thread(self.consume_shell, session, output)
            return {"exit_code": status, "output": text}
        if fn == "catalog":
            return {"results": self.inventory()}
        if fn == "fast_search":
            return {"results": await self._search(a)}
        if fn in ("list_wiki", "read_wiki", "search_wiki"):
            rows = self.vault.browse(fn, a)
            if self.store is not None:
                base = self.vault.base
                await require_versions(
                    self.store,
                    self.scope,
                    (base[row["page_id"]] for row in rows if row["page_id"] in base),
                )
                ids = {c for row in rows for c in self.vault.pages[row["page_id"]].chunks}
                await require_current(self.store, self.scope, [self._chunks[c] for c in ids])
            return {"results": rows}
        result = self._sources(fn, a)
        if self.store is not None and fn != "list_sources":
            ids = {row["doc_id"] for row in result["results"] if "text" in row}
            chunks = [c for i in ids for c in self.docs[i].chunks]
            await require_current(self.store, self.scope, chunks)
        return result

    def record(self, session, fn, row):
        if fn in ("list_wiki", "read_wiki", "search_wiki"):
            self.viewed.add(row["page_id"])
        if fn in ("read_sources", "scan_sources", "fast_search") and row.get("text", "").strip():
            doc = self.docs[row["doc_id"]]
            size = len(row["text"])
            if fn == "scan_sources" and row["text"] != doc.text:
                cap = size - len(" […] ")
                size = cap * 4 // 5
                self._grant(session, doc, len(doc.text) - (cap - size), cap - size)
            self._grant(session, doc, row.get("start", 0), size)
