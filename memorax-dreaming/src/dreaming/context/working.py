"""A disposable, task-local view over an authorized L1 prefix."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Literal

from dreaming.agent.task import TaskSnapshot


def check_key(key: str) -> None:
    if not key.strip() or key.strip() != key or len(key) > 120:
        raise ValueError("Invalid memory key")


@dataclass(frozen=True)
class Entry:
    key: str
    text: str
    kind: Literal["task", "tentative", "discovery", "recent"]
    index: int
    expires: int | None


class WorkingMemory:
    """Bound to one task revision. Expiry uses event positions so replay is deterministic."""

    def __init__(self, snapshot: TaskSnapshot, *, capacity: int = 32):
        if not 1 <= capacity <= 128:
            raise ValueError("Invalid working memory capacity")
        self.capacity = capacity
        self._entries: dict[str, Entry] = {}
        self.snapshot = snapshot
        self.closed = False
        self._remember_latest(max(0, len(snapshot.events) - 16))

    def _remember_latest(self, start: int) -> None:
        for i in range(len(self.snapshot.events) - 1, start - 1, -1):
            event = self.snapshot.events[i]
            if text := event.user_text:
                self._put(Entry("@recent", text[:1200], "recent", i, i + 16))
                break

    def advance(self, snapshot: TaskSnapshot) -> None:
        if self.closed or not snapshot.extends(self.snapshot):
            raise ValueError("Rebind working memory on a task, scope, revision or prefix change")
        start = len(self.snapshot.events)
        self.snapshot = snapshot
        self._remember_latest(max(start, len(snapshot.events) - 16))
        self._entries = {
            k: v
            for k, v in self._entries.items()
            if v.expires is None or v.expires >= len(snapshot.events)
        }

    def _put(self, entry: Entry) -> None:
        old = self._entries.get(entry.key)
        if old and old.index > entry.index:
            raise ValueError("Older event cannot replace newer working memory")
        self._entries[entry.key] = entry
        if len(self._entries) > self.capacity:
            oldest = min(self._entries.values(), key=lambda v: (v.kind == "task", v.index))
            del self._entries[oldest.key]

    def update(
        self,
        key: str,
        text: str,
        index: int,
        *,
        kind: Literal["task", "tentative", "discovery"] = "tentative",
        ttl: int = 32,
    ) -> None:
        if self.closed:
            raise ValueError("Closed working memory")
        check_key(key)
        self.snapshot.event_ref(index)
        if key.startswith("@") or not 1 <= len(text.strip()) <= 1200 or not 1 <= ttl <= 512:
            raise ValueError("Invalid working memory update")
        if kind not in ("task", "tentative", "discovery"):
            raise ValueError("Unknown working memory kind")
        # Task instructions are verbatim user excerpts, never inferred by a tool.
        if kind == "task" and text.strip() not in self.snapshot.events[index].user_text:
            raise ValueError("Task constraint requires a verbatim user excerpt")
        expires = None if kind == "task" else index + ttl
        if expires is not None and expires < len(self.snapshot.events):
            raise ValueError("Working memory has expired")
        self._put(Entry(key, text.strip(), kind, index, expires))

    def close(self) -> None:
        self.closed = True
        self._entries.clear()

    def forget(self, key: str) -> None:
        self._entries.pop(key, None)

    def entries(self) -> list[Entry]:
        return sorted(
            self._entries.values(), key=lambda v: (v.kind == "task", v.index), reverse=True
        )
