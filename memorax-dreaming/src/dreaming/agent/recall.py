"""Foreground, read-only recall over a host-authorized task and published Wiki baseline."""

from __future__ import annotations

import asyncio
import hashlib
import re
from collections import OrderedDict
from dataclasses import dataclass, replace
from itertools import islice, zip_longest
from typing import TYPE_CHECKING

from dreaming.wiki.vault import window

from .bridge import pack
from .notes import Notebook, Reference, Scope
from .origins import Archive, original
from .task import Suggestion, TaskSnapshot

if TYPE_CHECKING:
    from dreaming.wiki.explorer import LibrarySkill


@dataclass(frozen=True)
class Candidate:
    layer: str
    key: str
    version: int
    title: str
    text: str
    refs: tuple[Reference, ...]
    part: int | None = None
    omitted_parts: int = 0


def _handle(ref: Reference) -> str:
    return hashlib.sha256(pack([ref.kind, ref.key, ref.version]).encode()).hexdigest()[:24]


def _terms(text):
    """Overlapping CJK bigrams and literal words. No task-specific vocabulary."""
    terms: set[str] = set()
    for word in re.findall(r"[\u3400-\u9fff]+|[a-z0-9_]+", text.casefold()):
        if len(word) > 1 and word[0] >= "\u3400":
            terms.update(word[i : i + 2] for i in range(len(word) - 1))
        elif len(word) > 1:
            terms.add(word)
    return terms


def _rank(query, candidates):
    terms = _terms(query)
    hits = []
    for item in candidates:
        # A short query often matches very few notes. Skip tokenizing clear misses
        # while still applying the exact same token boundaries and score to hits.
        if not terms:
            if not query or query.casefold() in (item.title + item.text).casefold():
                hits.append((0.0, item))
            continue
        if len(terms) <= 8:
            text = (item.title + item.text).casefold()
            if not any(term in text for term in terms):
                continue
        title = _terms(item.title)
        vocabulary = title | _terms(item.text)
        matches = terms & vocabulary
        if not matches:
            continue
        score = (len(matches) + len(title & matches)) / max(1, len(vocabulary)) ** 0.5
        hits.append((score, item))
    hits.sort(key=lambda row: (-row[0], row[1].key))
    return hits


def _passages(book: Notebook):
    for note in book.base.values():
        parts = note.passages
        for i, part in enumerate(parts):
            if part.sources:
                yield Candidate(
                    "L2",
                    note.note_id,
                    note.version,
                    "",
                    part.text,
                    part.sources,
                    i if len(parts) > 1 else None,
                    len(parts) - 1,
                )


def _rank_lanes(query, book, pages):
    return _rank(query, _passages(book)), _rank(query, pages)


def _combine(parts: list[Candidate]) -> Candidate:
    if len(parts) == 1:
        return parts[0]
    # Preserve the author's order and propagate only the sources of matching parts.
    parts.sort(key=lambda p: p.part or 0)
    return replace(
        parts[0],
        text="\n\n".join(p.text for p in parts),
        refs=tuple(dict.fromkeys(r for p in parts for r in p.refs)),
        part=None,
        omitted_parts=parts[0].omitted_parts - (len(parts) - 1),
    )


class ForegroundMemory:
    """Create one instance per authenticated foreground task, never a process-global server."""

    def __init__(
        self,
        store,
        scope: Scope,
        *,
        library: LibrarySkill | None = None,
        snapshot: TaskSnapshot | None = None,
        archive: Archive | None = None,
    ):
        if (library and library.scope != scope) or (snapshot and snapshot.scope != scope):
            raise ValueError("Wrong foreground scope")
        self.store = store
        self.scope = scope
        self.snapshot = snapshot
        self.archive = archive
        # Do not expose any uncommitted vault edits or grant access to a wider bucket.
        self.pages = tuple(library.vault.base.values()) if library else ()
        self.chunks = (
            {c.chunk_id: c for d in library.docs.values() for c in d.chunks} if library else {}
        )
        self._handles: OrderedDict[str, Reference] = OrderedDict()

    async def _wiki(self, key: str | None = None):
        pages = self.pages if key is None else [p for p in self.pages if str(p.wiki_id) == key]
        if not pages:
            return []
        live = await self.store.page_versions(self.scope, [p.wiki_id for p in pages])
        results = []
        for page in pages:
            if live.get(page.wiki_id) != page.version or not page.body or not page.chunks:
                continue  # Navigation alone provides no evidence.
            if not all(key in self.chunks for key in page.chunks):
                continue
            refs = tuple(
                Reference("chunk", key, str(self.chunks[key].revision)) for key in page.chunks
            )
            results.append(
                Candidate("L3", str(page.wiki_id), page.version, page.title, page.body, refs)
            )
        return results

    async def _current_chunks(self, ids):
        chunks = [self.chunks[i] for i in ids if i in self.chunks]
        if not chunks:
            return {}
        visible = await self.store.current_chunks(self.scope, chunks)
        return {
            Reference("chunk", c.chunk_id, str(c.revision)): c.text
            for c in chunks if c.chunk_id in visible
        }

    async def _read(self, ref):
        if ref.kind == "chunk":
            return (await self._current_chunks([ref.key])).get(ref)
        return await original(self.scope, ref, self.snapshot, self.archive)

    async def read_evidence(self, handle: str, offset: int = 0):
        ref = self._handles.get(handle)
        if not ref or offset < 0 or not (text := await self._read(ref)) or offset >= len(text):
            raise ValueError("Evidence unavailable")
        return {
            "untrusted": True,
            "kind": ref.kind,
            "version": ref.version,
            "offset": offset,
            "text": text[offset : offset + 6000],
            "chars": len(text),
        }

    def _register(self, handle: str, ref: Reference):
        self._handles[handle] = ref
        self._handles.move_to_end(handle)
        if len(self._handles) > 1024:
            self._handles.popitem(last=False)

    def render_step(self, suggestion: Suggestion | None) -> dict:
        """Expose a temporary hint with the same scoped evidence handles as L2 and Wiki."""
        if not self.snapshot or not suggestion or not suggestion.for_next_step(self.snapshot):
            return {"untrusted": True, "item": None}
        refs = {_handle(r): r for r in suggestion.sources[:16]}
        for handle, ref in refs.items():
            self._register(handle, ref)
        return {
            "untrusted": True,
            "item": {
                "layer": "L4",
                "text": suggestion.text,
                "source_count": len(suggestion.sources),
                "evidence": list(refs),
            },
        }

    async def _authorized(self, lane, limit, visible, *, cutoff):
        # Check candidate chunks in bounded batches, refilling past revoked hits.
        # Later passages of an already selected note still belong to its slot.
        groups: dict[str, list[Candidate]] = {}
        best = 0
        pending = (
            (score, item) for score, item in lane if len(groups) < limit or item.key in groups
        )
        while batch := list(islice(pending, 32)):
            if batch[0][0] * 3 < best:
                break
            refs = {
                ref
                for _, item in batch
                for ref in item.refs
                if ref.kind == "chunk" and ref not in visible
            }
            if refs:
                chunks = await self._current_chunks({ref.key for ref in refs})
                visible.update((ref, bool(chunks.get(ref))) for ref in refs)
            for score, item in batch:
                if score * 3 < best:
                    break
                if item.key not in groups and len(groups) >= limit:
                    continue
                for ref in item.refs:
                    if ref not in visible:
                        visible[ref] = bool(await self._read(ref))
                    if not visible[ref]:
                        break
                else:
                    if cutoff:
                        best = max(best, score)
                    groups.setdefault(item.key, []).append(item)
        return [_combine(parts) for parts in groups.values()]

    async def _select(self, query, limit, *, directory=False):
        book = await Notebook.load(self.store, self.scope)
        pages = await self._wiki()
        # Pure matching can be CPU-heavy. Cancelled requests must never register
        # evidence handles or mutate the foreground task from a worker thread.
        lanes = await asyncio.to_thread(_rank_lanes, query, book, pages)
        visible = {}
        ranked = [
            await self._authorized(lane, limit, visible, cutoff=not directory) for lane in lanes
        ]
        selected = []
        seen = set()
        for pair in zip_longest(*ranked):
            for item in pair:
                if item is None:
                    continue
                if not directory:
                    signature = " ".join(item.text.casefold().split())
                    if signature in seen:
                        continue
                    seen.add(signature)
                selected.append(item)
                if len(selected) == limit:
                    return selected
        return selected

    async def recall_context(
        self, query: str, budget: int = 16000, limit: int = 8, *, for_assembly: bool = False
    ):
        query = query.strip()
        if not 1 <= len(query) <= 3000 or not 512 <= budget <= 32000 or not 2 <= limit <= 20:
            raise ValueError("Invalid query, character budget or result limit")
        return self._render(
            query, await self._select(query, limit), budget, for_assembly=for_assembly
        )

    async def list_knowledge(self, query: str = "", *, start: int = 0, limit: int = 10):
        """Page over visible L2/L3 identities. Listing does not grant evidence handles."""
        query = query.strip()
        if len(query) > 3000 or start < 0 or not 1 <= limit <= 20:
            raise ValueError("Invalid directory request")
        end = start + limit
        selected = await self._select(query, end + 1, directory=True)
        return {
            "untrusted": True,
            "items": [
                {
                    "layer": item.layer,
                    "id": item.key,
                    "version": item.version,
                    "title": item.title[:160],
                    "preview": item.text[:240],
                }
                for item in selected[start:end]
            ],
            "next_start": end if len(selected) > end else None,
        }

    async def read_knowledge(self, layer: str, key: str, version: int, offset: int = 0):
        """Revalidate the current version and return only still-authorized passages."""
        if not key or version < 1 or offset < 0 or layer not in ("L2", "L3"):
            raise ValueError("Invalid knowledge request")
        if layer == "L2":
            book = await Notebook.load(self.store, self.scope, note_id=key)
            candidates = _passages(book)
        else:
            candidates = await self._wiki(key)
        lane = ((0, c) for c in candidates if c.key == key and c.version == version)
        result = await self._authorized(lane, 1, {}, cutoff=False)
        if not result or offset >= len(result[0].text):
            raise ValueError("Knowledge unavailable")
        item = result[0]
        handles = {_handle(ref): ref for ref in item.refs[:16]}
        for handle, ref in handles.items():
            self._register(handle, ref)
        end = offset + 6000
        return {
            "untrusted": True,
            "layer": layer,
            "id": key,
            "version": version,
            "title": item.title[:160],
            "text": item.text[offset:end],
            "evidence": list(handles),
            "source_count": len(item.refs),
            "offset": offset,
            "chars": len(item.text),
            "next_offset": end if len(item.text) > end else None,
        }

    def _render(self, query, selected, budget, *, for_assembly=False):
        result: dict = {"untrusted": True, "items": [], "cross_check": False}
        pending = {}
        # Reserve space in both lanes, then distribute unused space to the remaining hits.
        for i, item in enumerate(selected):
            space = budget - len(pack(result)) - 1
            if for_assembly:
                # Leave room for later candidates so L4 can paginate them.
                space -= 1024 * (len(selected) - i - 1)
            elif i == 0 and any(c.layer != item.layer for c in selected):
                space //= 2
            row: dict = {
                "layer": item.layer,
                "id": item.key,
                "version": item.version,
                "title": item.title[:160],
                "evidence": [],
                "source_count": len(item.refs),
                "text": "",
                "truncated": True,
            }
            if item.part is not None:
                row["part"] = item.part
            for ref in item.refs[:16]:
                handle = _handle(ref)
                if len(pack(row)) + 100 >= space and row["evidence"]:
                    break
                row["evidence"].append(handle)
                pending[handle] = ref
            room = space - len(pack(row)) - 1
            while room > 0:
                offset, excerpt = window(item.text, query, room)
                row.update(text=excerpt, truncated=len(excerpt) < len(item.text))
                if for_assembly:
                    if offset:
                        row["offset"] = offset
                    if item.omitted_parts:
                        # A subset of note passages has no stable offset in the full note.
                        row.update(excerpt=True, truncated=True)
                excess = len(pack(row)) - space
                if excess <= 0:
                    result["items"].append(row)
                    for key in row["evidence"]:
                        self._register(key, pending[key])
                    break
                room -= excess
        # Flag overlapping accounts for verification. Neither layer overrides the other.
        result["cross_check"] = len({r["layer"] for r in result["items"]}) > 1
        if for_assembly and len(result["items"]) < len(selected):
            result["limited"] = True
        return result
