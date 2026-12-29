"""Resolve only explicitly authorized L1 versions. Never infer archive access from a note."""

from __future__ import annotations

from collections.abc import Awaitable, Callable
from typing import TYPE_CHECKING

from .notes import Reference, Scope

if TYPE_CHECKING:
    from .task import TaskSnapshot

Archive = Callable[[Scope, Reference], Awaitable[str | None]]


async def original(
    scope: Scope, ref: Reference, snapshot: TaskSnapshot | None, archive: Archive | None
) -> str | None:
    if snapshot and snapshot.scope != scope:
        raise ValueError("Wrong task scope")
    if ref.kind == "event" and snapshot:
        task_id, _, index = ref.key.rpartition(":")
        if task_id == snapshot.task_id:
            if (
                ref.version != str(snapshot.revision)
                or not index.isascii()
                or not index.isdigit()
                or int(index) >= len(snapshot.events)
            ):
                return None
            return snapshot.events[int(index)].text
    if (
        ref.kind == "observation"
        and snapshot
        and ref.key.rpartition(":")[0] == snapshot.task_id
        and ref.version != str(snapshot.revision)
    ):
        return None
    if archive is not None:
        return await archive(scope, ref)
    return None
