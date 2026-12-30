"""The host owns L1 retrieval. Bind each query and every re-read to the same scope."""

from __future__ import annotations

from collections.abc import Awaitable, Callable, Sequence
from dataclasses import dataclass, field
from typing import Literal

from dreaming.agent.notes import Scope


@dataclass(frozen=True)
class RawHit:
    key: str
    text: str = field(repr=False)
    version: str
    kind: Literal["chunk", "raw"]

    def __post_init__(self):
        if (
            not self.key
            or not self.text.strip()
            or not self.version
            or self.kind not in ("chunk", "raw")
        ):
            raise ValueError("Expected a versioned raw event or document chunk")


Search = Callable[[Scope, str, int], Awaitable[Sequence[RawHit]]]


@dataclass(frozen=True)
class MemorySearch:
    """Return authorized original text in host rank order, never a generated summary."""

    scope: Scope
    retrieve: Search

    async def __call__(self, query: str, limit: int) -> list[RawHit]:
        query = query.strip()
        if not 1 <= len(query) <= 3000 or not 1 <= limit <= 50:
            raise ValueError("Invalid raw search request")
        hits = await self.retrieve(self.scope, query, limit)
        return list(hits[:limit])
