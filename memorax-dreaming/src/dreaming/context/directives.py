"""An optional index to the latest explicit user event for each preference slot.

Only the authenticated L1 writer can record a pointer. No inferred state, transcripts
or prompts are stored here. The sequence belongs to the source, not the job clock.
"""

from __future__ import annotations

from dataclasses import dataclass
from hashlib import sha256

from dreaming.agent.notes import Reference, Scope
from dreaming.agent.task import TaskSnapshot, TraceEvent

from .working import check_key


@dataclass(frozen=True)
class Directive:
    slot: str
    sequence: int
    ref: Reference
    digest: str
    withdrawn: bool

    def verify(self, text: str) -> str | None:
        # TaskSnapshot.from_items stores canonical ResponseItem JSON. Other hosts
        # can provide redacted plain user text. Match the exact original excerpt.
        for kind in ("user", "message"):
            value = TraceEvent(kind, text).user_text
            if value and sha256(value.encode()).hexdigest() == self.digest:
                return value
        return None


async def index_user_event(
    conn, snapshot: TaskSnapshot, slot: str, index: int, sequence: int, *, withdrawn: bool = False
) -> None:
    """Call from the host after authorizing explicit intent, alongside L1 append."""
    check_key(slot)
    ref = snapshot.event_ref(index)
    value = snapshot.events[index].user_text
    if not value or sequence < 0 or slot.startswith("@"):
        raise ValueError("Expected an explicit user event and stable slot")
    digest = sha256(value.encode()).hexdigest()
    await conn.write_directive(snapshot.scope, Directive(slot, sequence, ref, digest, withdrawn))


async def load_directives(store, scope: Scope) -> dict[str, Directive]:
    return await store.load_directives(scope)
