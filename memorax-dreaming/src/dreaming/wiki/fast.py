"""Optional host recall and reranking, confined to a frozen set of L1 chunks."""

from __future__ import annotations

import asyncio
from collections.abc import Awaitable, Callable, Iterable
from dataclasses import dataclass

from .evidence import EvidenceChunk, require_current

Hits = Iterable[EvidenceChunk | str]
Search = Callable[[str, list[str], int], Awaitable[Hits]]
Rerank = Callable[[str, list[EvidenceChunk], int], Awaitable[Hits]]


def _select(hits, allowed, limit):
    """Never use the callback's text, even for a whitelisted chunk ID."""
    selected = {}
    for hit in hits:
        key = hit.chunk_id if isinstance(hit, EvidenceChunk) else hit
        if not isinstance(key, str) or key not in allowed:
            continue
        chunk = allowed[key]
        if isinstance(hit, EvidenceChunk) and hit != chunk:
            continue
        selected[key] = chunk
        if len(selected) == limit:
            break
    return list(selected.values())


@dataclass(frozen=True)
class LibrarySearch:
    """Two optional ranked lanes and a host reranker, all scoped by the caller.

    The dense/sparse callbacks accept (query, document_ids, limit). The reranker
    accepts (query, candidate_chunks, limit). Each returns ranked IDs or chunks.
    """

    dense: Search | None = None
    sparse: Search | None = None
    rerank: Rerank | None = None
    recall_k: int = 50
    rrf_k: float = 60.0
    rerank_candidates: int = 20

    def __post_init__(self):
        if self.dense is None and self.sparse is None:
            raise ValueError("At least one recall callback is required")
        if min(self.recall_k, self.rerank_candidates, self.rrf_k) < 1:
            raise ValueError("Invalid retrieval budget")

    async def rank(self, query, doc_ids, allowed, k, scope, store):
        async def recall(lane):
            return await lane(query, list(doc_ids), self.recall_k)

        async with asyncio.TaskGroup() as group:
            requests = [
                group.create_task(recall(lane))
                for lane in (self.dense, self.sparse)
                if lane is not None
            ]
        # Each ID counts once per lane. Stable ties follow first occurrence.
        scores = {}
        for request in requests:
            rows = _select(request.result(), allowed, self.recall_k)
            for rank, chunk in enumerate(rows, 1):
                cid = chunk.chunk_id
                scores[cid] = scores.get(cid, 0.0) + 1.0 / (self.rrf_k + rank)

        # Give each document one place before filling with sibling chunks.
        first, rest = {}, []
        for cid in sorted(scores, key=scores.get, reverse=True):
            chunk = allowed[cid]
            if chunk.document_id in first:
                rest.append(chunk)
            else:
                first[chunk.document_id] = chunk
        ranked = [*first.values(), *rest]
        if self.rerank is None or not ranked:
            return ranked[:k]
        candidates = ranked[: self.rerank_candidates]
        if store is not None:
            await require_current(store, scope, candidates)
        window = {c.chunk_id: c for c in candidates}
        return _select(await self.rerank(query, candidates, k), window, k)


async def search(fast, query, doc_ids, docs, k, scope, store):
    allowed = {c.chunk_id: c for d in docs.values() if d.id in doc_ids for c in d.chunks}
    try:
        if isinstance(fast, LibrarySearch):
            rows = await fast.rank(query, doc_ids, allowed, k, scope, store)
        else:
            rows = _select(await fast(query, list(doc_ids), k), allowed, k)
    except ValueError:
        # Host exceptions can include credentials or parts of the private index.
        raise RuntimeError("Fast search unavailable") from None
    if store is not None:
        await require_current(store, scope, rows)
    return rows
