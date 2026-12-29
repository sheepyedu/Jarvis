"""Opt-in foreground context for one immutable task checkpoint."""

from __future__ import annotations

import asyncio
import hashlib
from collections import OrderedDict
from collections.abc import Callable
from functools import partial

from dreaming.agent.bridge import pack
from dreaming.agent.knowledge import Learning, load_learnings
from dreaming.agent.recall import Candidate, ForegroundMemory, _handle, _rank
from dreaming.wiki.vault import window

from .assembly import PREVIEW_LIMIT, assemble, continuation, interleave
from .directives import Directive, load_directives
from .search import MemorySearch, RawHit
from .working import WorkingMemory


def _drain(task: asyncio.Task) -> None:
    if not task.cancelled():
        task.exception()


def _search_handle(hit: RawHit, query: str, limit: int) -> str:
    # Keep the shared evidence ID for deduplication. Bind expansion to this exact
    # request and body, even if another query returns the same chunk later.
    identity = pack([hit.kind, hit.key, hit.version])
    key = hashlib.sha256(identity.encode()).hexdigest()[:24]
    receipt = hashlib.sha256(pack([query, limit]).encode())
    receipt.update(hit.text.encode())
    return f"{key}:search:{receipt.hexdigest()[:24]}"


async def _parallel(lanes, deadline: float):
    """Late lanes cannot delay the first packet or publish into a later decision."""
    tasks = {name: asyncio.create_task(job) for name, job in lanes.items()}
    try:
        done, _ = await asyncio.wait(tasks.values(), timeout=deadline)
        results, degraded = {}, []
        for name, task in tasks.items():
            if task not in done or task.cancelled() or task.exception() is not None:
                degraded.append(name)
            else:
                results[name] = task.result()
        return results, degraded
    finally:
        for task in tasks.values():
            if not task.done():
                task.cancel()
            task.add_done_callback(_drain)


class ContextManager:
    """Bind once per step. Only the caller may advance or replace the authorized snapshot."""

    def __init__(
        self,
        memory: ForegroundMemory,
        *,
        search: MemorySearch | None = None,
        working: WorkingMemory | None = None,
        deadline_ms: int = 150,
    ):
        if memory.snapshot is None or (search is not None and search.scope != memory.scope):
            raise ValueError("Context requires a snapshot and matching retrieval scope")
        if not 1 <= deadline_ms <= 60000:
            raise ValueError("Invalid context deadline")
        self.memory = memory
        self.snapshot = memory.snapshot
        self.search = search
        self.working = working or WorkingMemory(self.snapshot)
        self.deadline_ms = deadline_ms
        self._verified: dict[str, Directive] = {}
        self._raw: OrderedDict[str, tuple[str, int]] = OrderedDict()
        self._pages: OrderedDict[str, tuple[str, int, bool, bool]] = OrderedDict()
        self.check_current()

    def check_current(self):
        if (
            self.working.closed
            or self.memory.snapshot != self.snapshot
            or self.working.snapshot != self.snapshot
        ):
            raise ValueError("Rebind context for the new checkpoint")

    def _row(self, layer, kind, key, text, refs, **meta):
        for ref in refs[:16]:
            self.memory._register(_handle(ref), ref)
        return {
            "layer": layer,
            "kind": kind,
            "id": key,
            "text": text,
            "evidence": [_handle(r) for r in refs[:16]],
            "source_count": len(refs),
            **meta,
        }

    async def _explicit(self, deadline):
        # Load the mask first. An unreadable correction must never reveal an old value.
        directives = await load_directives(self.memory.store, self.memory.scope)
        capacity = asyncio.Semaphore(8)

        async def resolve(change):
            async with capacity:
                raw = await self.memory._read(change.ref)
                return change.verify(raw) if raw else None

        requests = {key: resolve(c) for key, c in directives.items() if not c.withdrawn}
        if not requests:
            return directives, {}, False
        # Finish just before the outer wait so one cold archive doesn't discard
        # the corrections already verified against the current prefix.
        values, failed = await _parallel(
            requests, max(0, deadline - asyncio.get_running_loop().time())
        )
        return directives, {k: v for k, v in values.items() if v}, bool(failed)

    async def _learnings(self, query: str, limit: int, *, browse=False):
        book = await load_learnings(self.memory.store, self.memory.scope)
        profiles, searchable = [], []
        for entry in book.values():
            if not entry.text or not entry.refs:
                continue
            item = Candidate("L3", entry.slot, entry.version, entry.slot, entry.text, entry.refs)
            if entry.kind in ("profile", "preference"):
                if not browse:
                    profiles.append(item)
            else:
                searchable.append(item)
        ranked = await asyncio.to_thread(_rank, query, searchable)
        if profiles:
            matches = await asyncio.to_thread(_rank, query, profiles)
            ids = {item.key for _, item in matches}
            ranked = interleave(matches + [(0, i) for i in profiles if i.key not in ids], ranked)
        visible = await self.memory._authorized(ranked, limit, {}, cutoff=False)
        return [book[item.key] for item in visible]

    def _state(self, explicit, learnings: list[Learning]):
        directives, values = explicit
        working, prefs, learned = [], [], []
        slots = set()
        for item in self.working.entries():
            if item.kind == "task":
                slots.add(item.key)
            elif item.key in directives:
                continue
            ref = self.snapshot.event_ref(item.index)
            row = self._row("L4", item.kind, item.key, item.text, (ref,), event=item.index)
            if item.kind == "recent" and len(item.text) < len(
                self.snapshot.events[item.index].user_text
            ):
                row["truncated"] = True
            working.append(row)

        by_key = {v.slot: v for v in learnings}
        for key, value in values.items():
            change = directives[key]
            # An older consolidation job, even if published later, cannot acknowledge
            # an event it never read. Only fold an exact, evidenced replacement.
            self._verified[_handle(change.ref)] = change
            old = by_key.get(key)
            if (
                old
                and old.kind in ("preference", "profile")
                and change.ref in old.refs
                and old.text == value
            ):
                continue
            if key not in slots:
                prefs.append(self._row("L4", "explicit", key, value, (change.ref,)))
        for entry in learnings:
            if entry.slot in slots:
                continue
            if (change := directives.get(entry.slot)) and (
                change.ref not in entry.refs or values.get(entry.slot) != entry.text
            ):
                continue
            key = (
                entry.slot if entry.kind in ("profile", "preference") else "learning:" + entry.slot
            )
            row = self._row("L3", entry.kind, key, entry.text, entry.refs, version=entry.version)
            if entry.kind in ("profile", "preference"):
                prefs.append(row)
            else:
                learned.append(row)
        task = [row for row in working if row["kind"] == "task"]
        rest = [row for row in working if row["kind"] != "task"]
        return task, interleave(prefs, rest), learned

    async def _search(self, query, limit):
        """Include excerpt selection in the deadline, with no side effects for late results."""
        if self.search is None:
            raise ValueError("Search unavailable")
        hits = await self.search(query, limit)
        return await asyncio.to_thread(
            lambda: [(hit, *window(hit.text, query, 2400)) for hit in hits[:limit]]
        )

    def _raw_rows(self, hits, query, limit, receipts):
        rows = []
        for hit, offset, excerpt in hits:
            handle = _search_handle(hit, query, limit)
            receipts[handle] = (query, limit)
            rows.append(
                {
                    "layer": "L1",
                    "kind": "raw",
                    "id": hit.key,
                    "version": hit.version,
                    "text": excerpt,
                    "offset": offset,
                    "truncated": len(excerpt) < len(hit.text),
                    "evidence": [handle],
                }
            )
        return rows

    def _remember_raw(self, rows, receipts):
        # Only visible handles consume the checkpoint's bounded revalidation cache.
        for row in rows:
            if row["kind"] == "raw":
                handle = row["evidence"][0]
                self._raw[handle] = receipts[handle]
                self._raw.move_to_end(handle)
                if len(self._raw) > 256:
                    self._raw.popitem(last=False)

    async def build_context(
        self,
        query: str = "",
        budget: int = 8000,
        limit: int | None = None,
        *,
        count: Callable[[str], int] = len,
        cursor: str = "",
        progressive: bool = False,
    ) -> dict:
        """Push context. Budget defaults to compact JSON characters, or pass a tokenizer."""
        self.check_current()
        query = query.strip()
        deepen = progressive
        if cursor:
            page = self._pages.get(cursor)
            if not page or (query and query != page[0]) or (limit is not None and limit != page[1]):
                raise ValueError("Invalid context cursor. Rebuild with the original query.")
            query, limit, progressive, deepen = page
        if limit is None:
            limit = 10
        if not 1 <= len(query) <= 3000 or not 512 <= budget <= 32000 or not 2 <= limit <= 20:
            raise ValueError("Invalid query, budget or limit")
        page_limit = limit
        if progressive:
            limit = min(limit, PREVIEW_LIMIT)
        wait = self.deadline_ms / 1000
        deadline = asyncio.get_running_loop().time() + wait
        lanes = {
            "directives": self._explicit(asyncio.get_running_loop().time() + wait * 0.9),
            "learnings": self._learnings(query, limit),
            "knowledge": self.memory.recall_context(
                query, budget=32000, limit=limit, for_assembly=True
            ),
        }
        if self.search is not None:
            lanes["raw"] = self._search(query, limit)
        result, degraded = await _parallel(lanes, wait)
        self.check_current()
        receipts = {}
        extra = [] if progressive else None
        # Preserve the exact original Search request. A larger top_k can change its ranking.
        # A saturated raw lane may use the remaining time for one deeper, same-scope read.
        if deepen and page_limit > limit and len(result.get("raw", ())) >= limit:
            remaining = deadline - asyncio.get_running_loop().time()
            if remaining > 0:
                more, _ = await _parallel({"raw": self._search(query, 3 * limit)}, remaining)
                self.check_current()
                extra = self._raw_rows(more.get("raw", []), query, 3 * limit, receipts)
        directives, values, incomplete = result.get("directives", ({}, {}, False))
        if incomplete:
            degraded.append("directives")
        learnings = result.get("learnings", [])
        if "directives" not in result:
            learnings = [v for v in learnings if v.kind in ("skill", "experience")]
        task, state, learned = self._state((directives, values), learnings)
        raw = self._raw_rows(result.get("raw", []), query, limit, receipts)
        knowledge = [
            dict(item, kind="note" if item["layer"] == "L2" else "wiki")
            for item in result.get("knowledge", {}).get("items", [])
        ]
        rows = task + interleave(state, raw, knowledge, learned)
        limited = [
            lane
            for lane, hits in (("knowledge", knowledge), ("raw", raw), ("learnings", learnings))
            if len(hits) >= limit or (lane == "knowledge" and result.get(lane, {}).get("limited"))
        ]
        build = partial(
            assemble,
            rows,
            query=query,
            cursor=cursor,
            budget=budget,
            limit=page_limit,
            count=count,
            degraded=degraded,
            limited=limited,
        )
        if progressive:
            packet = await asyncio.to_thread(build, extra_raw=extra)
            self.check_current()
        else:
            packet = build()
        self._remember_raw(packet["items"], receipts)
        if token := packet["next_cursor"]:
            # Remember only the request. Each page repeats the same authorized
            # reads under the usual deadline and verifies the candidate set.
            self._pages[token] = (query, page_limit, progressive, bool(extra))
            self._pages.move_to_end(token)
            if len(self._pages) > 32:
                self._pages.popitem(last=False)
        return packet

    async def search_raw(self, query: str, limit: int = 6):
        self.check_current()
        query = query.strip()
        if not 1 <= limit <= 12:
            raise ValueError("Invalid or unavailable raw search")
        hits = await self._search(query, limit)
        self.check_current()
        receipts = {}
        rows = self._raw_rows(hits, query, limit, receipts)
        self._remember_raw(rows, receipts)
        for row in rows:
            if row["truncated"]:
                continuation(row)
        return {"untrusted": True, "items": rows}

    async def read_evidence(self, handle: str, offset: int = 0):
        result = await self._evidence_page(handle, offset)
        end = result["offset"] + len(result["text"])
        result["next_offset"] = end if end < result["chars"] else None
        return result

    async def _evidence_page(self, handle, offset):
        self.check_current()
        if change := self._verified.get(handle):
            text = await self.memory._read(change.ref)
            self.check_current()
            if not text or not change.verify(text) or not 0 <= offset < len(text):
                raise ValueError("Evidence unavailable")
            return {
                "untrusted": True,
                "kind": "event",
                "version": change.ref.version,
                "offset": offset,
                "text": text[offset : offset + 6000],
                "chars": len(text),
            }
        if self.search is not None and (receipt := self._raw.get(handle)):
            # Revalidate through the same public request. No cached body or storage fallback.
            query, limit = receipt
            hits = await self.search(query, limit)
            self.check_current()
            for hit in hits:
                if _search_handle(hit, query, limit) != handle:
                    continue
                text = hit.text
                if not 0 <= offset < len(text):
                    break
                return {
                    "untrusted": True,
                    "kind": hit.kind,
                    "version": hit.version,
                    "offset": offset,
                    "text": text[offset : offset + 6000],
                    "chars": len(text),
                }
            raise ValueError("Evidence unavailable")
        result = await self.memory.read_evidence(handle, offset)
        self.check_current()
        return result

    async def list_knowledge(self, query="", *, start=0, limit=10):
        """Interleave the L2/Wiki catalog and reusable L3 skills and experiences."""
        self.check_current()
        if not 0 <= start <= 10000 or not 1 <= limit <= 20 or len(query) > 3000:
            raise ValueError("Invalid knowledge page")
        end = start + limit
        entries = await self.memory._select(query.strip(), end + 1, directory=True)
        learned = await self._learnings(query.strip(), end + 1, browse=True)
        self.check_current()
        candidates = [
            {
                "layer": x.layer,
                "id": x.key,
                "version": x.version,
                "title": x.title[:160],
                "preview": x.text[:240],
            }
            for x in entries
        ]
        more = [
            {
                "layer": "L3",
                "id": "learning:" + x.slot,
                "version": x.version,
                "title": x.slot,
                "kind": x.kind,
                "preview": x.text[:240],
            }
            for x in learned
        ]
        rows = interleave(candidates, more)
        return {
            "untrusted": True,
            "items": rows[start:end],
            "next_start": end if len(rows) > end else None,
        }

    async def read_knowledge(self, layer, key, version, offset=0):
        self.check_current()
        if layer != "L3" or not key.startswith("learning:"):
            result = await self.memory.read_knowledge(layer, key, version, offset)
            self.check_current()
            return result
        slot = key.removeprefix("learning:")
        book = await load_learnings(self.memory.store, self.memory.scope, slot=slot)
        item = book.get(slot)
        if (
            not item
            or not item.text
            or not item.refs
            or item.version != version
            or not 0 <= offset < len(item.text)
            or item.kind not in ("experience", "skill")
        ):
            raise ValueError("Knowledge unavailable")
        for ref in item.refs:
            if not await self.memory._read(ref):
                raise ValueError("Knowledge unavailable")
        self.check_current()
        return self._row(
            "L3",
            item.kind,
            key,
            item.text[offset : offset + 6000],
            item.refs,
            untrusted=True,
            version=version,
            offset=offset,
            chars=len(item.text),
            next_offset=offset + 6000 if offset + 6000 < len(item.text) else None,
        )
