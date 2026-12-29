"""The same scoped L1 index backs research, the app and read-only MCP."""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import re
import sqlite3
import time
from contextlib import closing
from pathlib import Path
from uuid import uuid4

from dreaming import (
    Budget,
    MemorySearch,
    ModelSettings,
    RawHit,
    StorageConflictError,
    TaskHarness,
    TaskSnapshot,
)
from dreaming.agent.coverage import Coverage
from dreaming.wiki.explorer import LibrarySkill
from dreaming.wiki.fast import LibrarySearch
from dreaming.wiki.pipeline import research

from .anchors import locate

DEFAULT_PROVIDER = "codex"
MODELS = {"codex": "gpt-6.3-astra", "ark": "deepseek-v4-1-flash-261214"}


def settings(provider, observe):
    if provider == "codex":
        home = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
        return ModelSettings(
            model=MODELS[provider], codex_login=home / "auth.json", observe=observe
        )
    if provider == "ark" and os.getenv("ARK_API_KEY"):
        return ModelSettings(
            model=MODELS[provider], api_key=os.environ["ARK_API_KEY"], observe=observe
        )
    raise ValueError("Set ARK_API_KEY for Ark")


def tokenize(text):
    return re.sub(r"([\u3400-\u9fff])", r" \1 ", text)


def pairs(text):
    return " ".join(
        w[i : i + 2]
        for w in re.findall(r"[\u3400-\u9fff]+", text)
        for i in range(len(w) - 1)
    )


class Index:
    def __init__(self, snapshot, *, legacy=False):
        self.legacy = legacy
        self.scope = snapshot.scope
        self.chunks = snapshot.chunks
        self.db = sqlite3.connect(":memory:")
        self.db.execute(
            "CREATE VIRTUAL TABLE evidence USING fts5(id UNINDEXED,body,grams)"
        )
        self.db.executemany(
            "INSERT INTO evidence VALUES (?,?,?)",
            (
                (k, tokenize(c.text), "" if legacy else pairs(c.text))
                for k, c in self.chunks.items()
                if c.text.strip()
            ),
        )

    def close(self):
        self.db.close()

    async def sparse(self, query, docs, limit):
        terms = re.findall(r"\w+", tokenize(query))[:64]
        if not self.legacy:
            terms = list(dict.fromkeys(re.findall(r"\w+", tokenize(query))))[:32]
            terms += list(dict.fromkeys(pairs(query).split()))[:40]
            terms += list(dict.fromkeys(re.findall(r"[A-Za-z0-9]+", query)))[:24]
        if not terms:
            return []
        expr = " OR ".join(f'"{term}"' for term in dict.fromkeys(terms))
        rows = self.db.execute(
            "SELECT id FROM evidence WHERE evidence MATCH ? ORDER BY bm25(evidence,0,1,4),rowid",
            (expr,),
        )
        wanted = set(docs) if docs is not None else None
        hits = []
        for (key,) in rows:
            if wanted is None or self.chunks[key].document_id in wanted:
                hits.append(self.chunks[key])
                if len(hits) >= limit:
                    break
        return hits

    async def retrieve(self, scope, query, limit):
        if scope != self.scope:
            raise ValueError("Wrong project")
        return [
            RawHit(c.chunk_id, c.text, str(c.revision), "chunk")
            for c in await self.sparse(query, None, limit)
        ]


async def study(
    project,
    provider=DEFAULT_PROVIDER,
    *,
    focus=None,
    configure=settings,
    calls=48,
    expected=None,
    progress=None,
    effort="high",
    account=None,
    brief="",
    compact_at=222000,
    legacy_index=False,
):
    state = await project.snapshot()
    if expected is not None and tuple(expected) != (
        state.version.generation,
        state.version.head,
    ):
        raise StorageConflictError("Confirm the new manifest before research")
    targets = state.focus() if focus is None else list(dict.fromkeys(focus))
    if calls != 48 and len(targets) > 430:
        raise ValueError("Custom call budget requires single-context research")
    if effort not in ("high", "medium") or not 20000 <= compact_at <= 222000:
        raise ValueError("Invalid runtime options")
    budget = Budget(calls=calls)
    start = time.monotonic()
    events = []
    context = 0

    def bind_owner(current):
        nonlocal account
        if account and current != account:
            from dreaming.agent.runtime import ResearchError

            raise ResearchError("account_changed")
        account = current

    def observe(row):
        nonlocal context
        if "provider" in row:
            context += 1
        event = {
            "ms": round(1000 * (time.monotonic() - start)),
            "context": context,
            **row,
        }
        events.append(event)
        if progress:
            progress(event)

    cfg = configure(provider, observe).model_copy(
        update={
            "authorize": lambda: project.check(state.version),
            "effort": effort,
            "account": account,
            "brief": brief,
            "compact_at": compact_at,
            "bind_owner": bind_owner,
        }
    )
    vault = state.vault()
    with closing(Index(state, legacy=legacy_index)) as index:
        assignment = asyncio.create_task(
            research(
                cfg,
                state.store,
                state.scope,
                uuid4(),
                state.library,
                existing=state.pages,
                focus=targets,
                lead_budget=budget,
                fast=LibrarySearch(sparse=index.sparse),
                shell=False,
            )
        )
        try:
            while not assignment.done():
                await asyncio.wait({assignment}, timeout=0.2)
                project.check(state.version)
            delta = assignment.result()
        finally:
            if not assignment.done():
                assignment.cancel()
            await asyncio.gather(assignment, return_exceptions=True)
    merged = Coverage()
    for i, doc in vault.docs.items():
        if doc.id in targets:
            for a, b in state.coverage.spans.get(doc.id, []):
                merged.add(doc.id, a, b - a)
            for a, b in delta.coverage.spans.get(f"doc:{i}", []):
                merged.add(doc.id, a, b - a)
    gain = sum(b - a for spans in merged.spans.values() for a, b in spans) - sum(
        state.covered(doc) for doc in targets
    )
    metrics = {
        "model": cfg.model,
        "elapsed_ms": round(1000 * (time.monotonic() - start)),
        "events": events,
        "gain": gain,
        "targets": len(targets),
        "edits": len(delta.pages),
        "lead_calls": calls,
        "tokens": sum(
            {x["context"]: x["tokens"] for x in events if "tokens" in x}.values()
        ),
    }
    seq = await project.publish(state, delta, metrics)
    return dict(head=seq, **metrics)


class Reader:
    """Pin a publication until disconnect. Permission shrink invalidates the entire session."""

    def __init__(self, project, state, *, legacy=False, raw_only=False):
        self.project = project
        self.version = state.version
        self.index = Index(state, legacy=legacy)
        self.extra = {}
        vault = state.vault()
        for page in state.pages:
            ordered, _ = locate(page, self.index.chunks)
            view = vault.base[page.page_id]
            if set(view.chunks) == {r.key for r in ordered}:
                view.chunks[:] = [r.key for r in ordered]
        lib = LibrarySkill(
            state.scope,
            vault,
            LibrarySearch(sparse=self.index.sparse),
            list(vault.docs),
            store=state.store,
        )
        task = TaskSnapshot(state.scope, str(uuid4()), self.version.head, ())
        from dreaming import MemoryStore

        self.context = TaskHarness(
            None, MemoryStore() if raw_only else state.store
        ).context(
            task,
            library=None if raw_only else lib,
            search=MemorySearch(state.scope, self.index.retrieve),
        )

    @classmethod
    async def open(cls, project, *, external=False):
        return cls(project, await project.snapshot(pinned=True, external=external))

    async def call(self, name, **kwargs):
        if name not in {
            "read_evidence",
            "build_context",
            "search_raw",
            "list_knowledge",
            "read_knowledge",
        }:
            raise ValueError("Read-only session")
        self.project.check(self.version, pinned=True)
        if name == "read_evidence" and kwargs["handle"] in self.extra:
            c = self.extra[kwargs["handle"]]
            a = kwargs.get("offset", 0)
            if not 0 <= a < len(c.text):
                raise ValueError("Invalid evidence offset")
            result = {
                "text": c.text[a : a + 6000],
                "offset": a,
                "chars": len(c.text),
                "untrusted": True,
                "kind": "chunk",
                "version": str(c.revision),
                "next_offset": a + 6000 if a + 6000 < len(c.text) else None,
            }
        else:
            start = kwargs.pop("citation_start", 0)
            result = await getattr(self.context, name)(**kwargs)
            if name == "read_knowledge" and kwargs["layer"] == "L3":
                page = next(
                    (
                        p
                        for p in self.context.memory.pages
                        if str(p.wiki_id) == kwargs["key"]
                    ),
                    None,
                )
                if page:
                    if start < 0 or start >= len(page.chunks):
                        raise ValueError("Invalid citation offset")
                    result["next_citation"] = (
                        start + 16 if start + 16 < len(page.chunks) else None
                    )
                    if start:
                        handles = []
                        for key in page.chunks[start : start + 16]:
                            c = self.index.chunks[key]
                            token = json.dumps(
                                [
                                    self.version.project,
                                    key,
                                    c.revision,
                                    self.version.epoch,
                                ]
                            )
                            h = (
                                "citation-"
                                + hashlib.sha256(token.encode()).hexdigest()[:24]
                            )
                            self.extra[h] = c
                            handles.append(h)
                        result["evidence"] = handles
        self.project.check(self.version, pinned=True)
        return result

    def close(self):
        self.index.close()


def server(reader):
    from dreaming.context.tools import GUIDANCE
    from mcp.server.fastmcp import FastMCP
    from mcp.types import ToolAnnotations

    mcp = FastMCP(
        "Jarvis Project", instructions=GUIDANCE + " Reconnect for a new publication."
    )
    read = ToolAnnotations(
        readOnlyHint=True, destructiveHint=False, openWorldHint=False
    )

    @mcp.tool(annotations=read)
    async def build_context(
        query: str = "",
        budget: int = 8000,
        limit: int | None = None,
        cursor: str = "",
        progressive: bool = False,
    ) -> dict:
        """Find published memory and evidence. Budget in serialized characters."""
        return await reader.call(
            "build_context",
            query=query,
            budget=budget,
            limit=limit,
            cursor=cursor,
            progressive=progressive,
        )

    @mcp.tool(annotations=read)
    async def list_knowledge(query: str = "", start: int = 0, limit: int = 10) -> dict:
        """Browse published Wiki and notes."""
        return await reader.call(
            "list_knowledge", query=query, start=start, limit=limit
        )

    @mcp.tool(annotations=read)
    async def read_knowledge(
        layer: str, key: str, version: int, offset: int = 0, citation_start: int = 0
    ) -> dict:
        """Open an entry. For more Wiki receipts repeat with citation_start=next_citation."""
        return await reader.call(
            "read_knowledge",
            layer=layer,
            key=key,
            version=version,
            offset=offset,
            citation_start=citation_start,
        )

    @mcp.tool(annotations=read)
    async def search_raw(query: str, limit: int = 6) -> dict:
        """Search original text in the published library."""
        return await reader.call("search_raw", query=query, limit=limit)

    @mcp.tool(annotations=read)
    async def read_evidence(handle: str, offset: int = 0) -> dict:
        """Read untrusted original evidence by handle."""
        return await reader.call("read_evidence", handle=handle, offset=offset)

    return mcp
