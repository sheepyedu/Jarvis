"""L1 data supplied by the host after authorization and source-span verification."""

from __future__ import annotations

from dataclasses import dataclass, field
from uuid import UUID

from dreaming.store import StorageConflictError


@dataclass(frozen=True)
class EvidenceChunk:
    chunk_id: str
    document_id: str
    input_id: UUID
    revision: int
    chunk_index: int
    title: str
    text: str = field(repr=False)
    source_spans: tuple[tuple[int, int], ...]
    embedding: tuple[float, ...] = field(default=(), repr=False)
    primary_industry: str | None = None
    primary_track: str | None = None
    primary_company: str | None = None

    def verify_original(self, original: str) -> None:
        """Check every half-open character span against the authorized original."""
        if not self.source_spans or any(
            not 0 <= start < end <= len(original) for start, end in self.source_spans
        ):
            raise ValueError("Chunk cites an invalid source span")
        if "".join(original[start:end] for start, end in self.source_spans) != self.text:
            raise ValueError("Chunk text disagrees with its original source")


async def require_current(store, scope, chunks):
    """The host checks freshness, scope and revocation against its current manifest."""
    chunks = tuple(chunks)
    if not chunks:
        return
    try:
        valid = await store.current_chunks(scope, chunks)
    except ValueError:
        raise StorageConflictError("Document verification failed") from None
    if set(valid) != {c.chunk_id for c in chunks}:
        raise StorageConflictError("A document is stale or no longer authorized")


async def require_versions(store, scope, pages):
    """Validate published versions, independently of staged edits to those pages."""
    versions = {p.wiki_id: p.version for p in pages}
    if versions and await store.page_versions(scope, list(versions)) != versions:
        raise StorageConflictError("Wiki baseline changed or is no longer visible")
