"""Storage contract and single-process reference implementation.

Values are immutable. A transaction stages new heads and history in private maps
and swaps them into view together only on successful exit. No process globals.
"""

from __future__ import annotations

import asyncio
from collections.abc import Iterable
from contextlib import AbstractAsyncContextManager, asynccontextmanager
from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Protocol
from uuid import UUID

if TYPE_CHECKING:
    from .agent.knowledge import Learning
    from .agent.notes import Change, Note, Scope
    from .context.directives import Directive
    from .wiki.evidence import EvidenceChunk
    from .wiki.pipeline import WikiChanges, WikiPage


class StorageConflictError(RuntimeError):
    """The host must reload current state before retrying this assignment."""


class Visibility(Protocol):
    async def current_chunks(self, scope: Scope, chunks: Iterable[EvidenceChunk]) -> set[str]:
        """Return IDs still readable at this exact scope, input, revision and text."""
        ...


class Transaction(Visibility, Protocol):
    async def write_note(self, scope: Scope, change: Change) -> None: ...
    async def write_learning(self, scope: Scope, item: Learning) -> None: ...
    async def write_directive(self, scope: Scope, item: Directive) -> None: ...


class Store(Visibility, Protocol):
    """Provide this interface for task reflection, consolidation and context."""

    def transaction(self) -> AbstractAsyncContextManager[Transaction]: ...
    async def load_notes(self, scope: Scope, *, note_id: str | None = None) -> dict[str, Note]: ...
    async def load_learnings(
        self, scope: Scope, *, slot: str | None = None
    ) -> dict[str, Learning]: ...
    async def load_directives(self, scope: Scope) -> dict[str, Directive]: ...
    async def page_versions(self, scope: Scope, ids: Iterable[UUID]) -> dict[UUID, int]: ...


@dataclass
class _State:
    notes: dict = field(default_factory=dict)
    learnings: dict = field(default_factory=dict)
    directives: dict = field(default_factory=dict)
    chunks: dict = field(default_factory=dict)
    pages: dict = field(default_factory=dict)
    history: dict = field(default_factory=dict)

    def copy(self):
        # Each historical chain is a tuple. No stored object is updated in place.
        return _State(**{key: values.copy() for key, values in vars(self).items()})

    async def current_chunks(self, scope, chunks):
        return {c.chunk_id for c in chunks if self.chunks.get((scope, c.chunk_id)) == c}

    async def write_note(self, scope, change):
        note = change.note
        key = scope, note.note_id
        chain = self.notes.get(key, ())
        if chain and chain[-1] == note:
            return  # replay of an already-committed checkpoint
        if len(chain) != change.expected or (chain and chain[-1].text is None):
            raise StorageConflictError("Dreaming note changed during reflection")
        for rev in (*change.earlier, note):
            if rev.note_id != note.note_id or rev.version != len(chain) + 1:
                raise StorageConflictError("Invalid note revision chain")
            chain += (rev,)
        self.notes[key] = chain

    async def write_learning(self, scope, item):
        key = scope, item.slot
        chain = self.learnings.get(key, ())
        if item.version != len(chain) + 1 or (chain and chain[-1].kind != item.kind):
            raise StorageConflictError("Learning changed during consolidation")
        self.learnings[key] = (*chain, item)

    async def write_directive(self, scope, item):
        key = scope, item.slot
        previous = self.directives.get(key)
        if previous and previous != item and previous.sequence >= item.sequence:
            raise StorageConflictError("A newer or different explicit event already exists")
        self.directives[key] = item


class MemoryStore:
    """In-memory store for a single event loop. Restarting discards all state."""

    def __init__(self):
        self._state = _State()
        self._lock = asyncio.Lock()

    @asynccontextmanager
    async def transaction(self):
        async with self._lock:
            pending = self._state.copy()
            yield pending
            self._state = pending

    async def load_notes(self, scope, *, note_id=None):
        return {
            key: chain[-1]
            for (owner, key), chain in sorted(
                self._state.notes.items(), key=lambda pair: pair[0][1]
            )
            if scope == owner and (note_id is None or note_id == key) and chain[-1].text is not None
        }

    def note_history(self, scope, note_id):
        return self._state.notes.get((scope, note_id), ())

    async def load_learnings(self, scope, *, slot=None):
        # Include tombstones. Editors must see the current version before reuse.
        return {
            key: chain[-1]
            for (owner, key), chain in sorted(
                self._state.learnings.items(), key=lambda pair: pair[0][1]
            )
            if scope == owner and (slot is None or key == slot)
        }

    def learning_history(self, scope, slot):
        return self._state.learnings.get((scope, slot), ())

    async def load_directives(self, scope):
        items = [v for (owner, _), v in self._state.directives.items() if owner == scope]
        return {v.slot: v for v in sorted(items, key=lambda v: (-v.sequence, v.slot))}

    async def set_library(self, scope, chunks, pages=()):
        """Replace one scope's authorized baseline. Pass only verified L1 and published pages."""
        async with self.transaction() as tx:
            tx.chunks = {k: c for k, c in tx.chunks.items() if k[0] != scope}
            tx.pages = {k: p for k, p in tx.pages.items() if k[0] != scope}
            for c in chunks:
                if (c.primary_industry, c.primary_track) != (scope.industry, scope.track):
                    raise ValueError("Wrong chunk scope")
                if (scope, c.chunk_id) in tx.chunks:
                    raise ValueError("Duplicate chunk ID")
                tx.chunks[scope, c.chunk_id] = c
            for page in pages:
                if getattr(page, "scope", scope) != scope or (scope, page.wiki_id) in tx.pages:
                    raise ValueError("Wrong page scope or duplicate page ID")
                tx.pages[scope, page.wiki_id] = page

    async def current_chunks(self, scope, chunks):
        return await self._state.current_chunks(scope, chunks)

    async def page_versions(self, scope, ids):
        pages = self._state.pages
        return {i: pages[scope, i].version for i in ids if (scope, i) in pages}

    def wiki_pages(self, scope) -> tuple[WikiPage, ...]:
        return tuple(page for (owner, _), page in self._state.pages.items() if owner == scope)

    async def commit_wiki(self, scope: Scope, changes: WikiChanges) -> None:
        """Example atomic publication boundary for the delta returned by research()."""
        from .wiki.evidence import require_current

        if changes.notebook.scope != scope:
            raise ValueError("Wrong notebook scope")
        async with self.transaction() as tx:
            await require_current(tx, scope, changes.evidence)
            verified = {(c.chunk_id, str(c.revision)) for c in changes.evidence}
            refs = changes.notebook.references_to_verify()
            for edit in changes.pages:
                page = edit.page
                key = scope, page.wiki_id
                old = tx.pages.get(key)
                if page.scope != scope or page.version != edit.expected + 1:
                    raise ValueError("Invalid page scope or version")
                if (old.version if old else 0) != edit.expected or (not old and key in tx.history):
                    raise StorageConflictError("Wiki page changed during research")
                refs.update(page.citations)
                tx.history[key] = (*tx.history.get(key, ()), edit)
                if edit.withdrawn:
                    tx.pages.pop(key)
                else:
                    tx.pages[key] = page
            if any((r.key, r.version) not in verified for r in refs if r.kind == "chunk"):
                raise StorageConflictError("Unverified Wiki or note citation")
            pages = [p for (owner, _), p in tx.pages.items() if owner == scope]
            if len({p.page_id for p in pages}) != len(pages) or any(
                (scope, link) not in tx.pages for p in pages for link in p.links
            ):
                raise StorageConflictError("Wiki IDs or links changed during research")
            await changes.notebook.persist(tx)
