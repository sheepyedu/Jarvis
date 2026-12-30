"""Reflect on an in-flight task without executing it or changing its transcript."""

from __future__ import annotations

import hashlib
from collections.abc import Awaitable, Callable, Mapping, Sequence
from dataclasses import dataclass
from functools import cached_property
from importlib.resources import files
from typing import TYPE_CHECKING, Literal

from pydantic import ValidationError

from dreaming.events import ResponseItem, UserMessage, canonical_json_bytes

from .bridge import pack
from .notes import EVIDENCE, Notebook, Reference, Scope
from .origins import Archive
from .specs import S, tool

if TYPE_CHECKING:
    from dreaming.wiki.explorer import LibrarySkill

    from .lead import DreamingLead


@dataclass(frozen=True)
class TraceEvent:
    kind: str
    text: str

    @property
    def user_text(self) -> str:
        """Role comes from the host or a validated ResponseItem, never tool output."""
        if self.kind in ("user", "user_message"):
            return self.text.strip()
        if self.kind == "message":
            try:
                msg = UserMessage.model_validate_json(self.text)
            except ValidationError:
                return ""
            return "\n".join(part.text for part in msg.content).strip()
        return ""


@dataclass(frozen=True)
class TaskSnapshot:
    """A host-scoped, redacted prefix. Advance revision on goal or environment changes."""

    scope: Scope
    task_id: str
    revision: int
    events: tuple[TraceEvent, ...]

    def __post_init__(self):
        if not self.task_id or self.revision < 0:
            raise ValueError("Invalid task id or revision")
        object.__setattr__(self, "events", tuple(self.events))

    @classmethod
    def from_items(
        cls, scope: Scope, task_id: str, revision: int, items: Sequence[ResponseItem]
    ) -> TaskSnapshot:
        # Freeze visible messages, calls and results now. No completed turn is required.
        events = tuple(TraceEvent(i.type, canonical_json_bytes(i).decode()) for i in items)
        return cls(scope, task_id, revision, events)

    def event_ref(self, index: int) -> Reference:
        if not 0 <= index < len(self.events):
            raise ValueError("Event outside this task")
        return Reference("event", f"{self.task_id}:{index}", str(self.revision))

    @cached_property
    def user_indices(self) -> tuple[int, ...]:
        return tuple(i for i, event in enumerate(self.events) if event.user_text)

    @cached_property
    def cursor(self):
        # Equal-length edits also invalidate a suggestion. Keep raw events out of its metadata.
        digest = hashlib.sha256()
        for event in self.events:
            digest.update(pack([event.kind, event.text]).encode())
        return self.scope, self.task_id, self.revision, len(self.events), digest.hexdigest()

    def extends(self, previous: TaskSnapshot) -> bool:
        return (
            self.scope == previous.scope
            and self.task_id == previous.task_id
            and self.revision == previous.revision
            and self.events[: len(previous.events)] == previous.events
        )


@dataclass(frozen=True)
class Observation:
    revision: int
    text: str


Readers = Mapping[str, Callable[[], Awaitable[Observation]]]


@dataclass(frozen=True)
class Suggestion:
    """L4 is advisory and never injected into the system prompt by Dreaming."""

    cursor: tuple[Scope, str, int, int, str]
    text: str
    sources: tuple[Reference, ...]

    def for_next_step(self, current: TaskSnapshot) -> str | None:
        return self.text if current.cursor == self.cursor else None


_OFFSET = {"type": "integer", "minimum": 0}
_TRACE = tool(
    "read_trace",
    "Read events chronologically. Use start=N for event index N, never offset. "
    "Optional literal query or queries (match any), exact kind. Offset is only for continuing "
    "a long event. Repeat unread_users=true to page through missing original user text "
    "in this context, including long messages. Use the returned receipts as evidence.",
    {
        "query": S,
        "queries": {"type": "array", "items": S, "maxItems": 12},
        "kind": S,
        "unread_users": {"type": "boolean"},
        "start": _OFFSET,
        "offset": _OFFSET,
        "limit": {**_OFFSET, "minimum": 1},
    },
)
_SUGGEST = tool(
    "propose_context",
    "Suggest context for the next foreground decision with L1 receipts. "
    "Replaces your prior suggestion for this step. Does not save a note.",
    {"text": {**S, "maxLength": 1200}, "evidence": EVIDENCE},
    ["text", "evidence"],
)


class TaskSkill:
    instructions = files(__package__).joinpath("task.md").read_text(encoding="utf-8")

    def __init__(self, snapshot: TaskSnapshot, readers: Readers | None = None):
        self.snapshot = snapshot
        self.suggestion: Suggestion | None = None
        self._readers = dict(readers or {})
        self._observations: dict[str, Observation] = {}
        self._unread_since: int | None = None
        self.on_proposal: Callable[[Suggestion], Awaitable[None]] | None = None
        self.specs = [_TRACE, _SUGGEST]
        if self._readers:
            self.specs.append(
                tool(
                    "inspect_state",
                    "Read one host-provided observation at this task revision. Use its receipt "
                    "as evidence. Optional character offset.",
                    {"name": {**S, "enum": sorted(self._readers)}, "offset": _OFFSET},
                    ["name"],
                )
            )

    def fork(self):
        """Share frozen observations across the run, never suggestions or receipts."""
        other = TaskSkill(self.snapshot, self._readers)
        other._observations = self._observations
        return other

    def begin_step(self, session, snapshot: TaskSnapshot, start: int):
        """Keep immutable events and documents in context. Recheck live observations."""
        if not snapshot.extends(self.snapshot):
            raise ValueError("Live reflection requires an append-only task prefix")
        self.snapshot = snapshot
        self.suggestion = None
        self._unread_since = start
        self._observations.clear()
        session.receipts = {
            k: refs for k, refs in session.receipts.items() if k.startswith(("event:", "doc:"))
        }
        # Supply the last visible event under the same L1 read budget as read_trace.
        if snapshot.events:
            row = self._trace({"start": len(snapshot.events) - 1})["results"][0]
            row["text"] = row["text"][:2000]
            if session.return_row(self, "read_trace", row):
                return row
        return None

    def observed(self, ref):
        for name, obs in self._observations.items():
            if ref.key == f"{self.snapshot.task_id}:{name}" and ref.version == str(obs.revision):
                return obs.text
        return None

    def user_prefill(self, session) -> str:
        """Supply whole user turns, in order, reserving most of the budget for investigation."""
        room = min(32_000, session.left // 4)
        # Charge compact JSON including the receipt keys and escaping. Keep exact L1
        # strings, even for structured messages, so coverage offsets stay meaningful.
        rows: list[tuple[str, str]] = []
        for i in reversed(self.snapshot.user_indices):
            text = self.snapshot.events[i].text
            if len(text) > room:
                continue
            key = f"event:{i}"
            cost = len(pack({key: text})) - int(bool(rows))
            if cost <= room:
                rows.append((key, text))
                room -= cost
                session.grant(key, self.snapshot.event_ref(i))
                session.covered(key, 0, len(text))
        if not rows:
            return ""
        data = pack(dict(reversed(rows)))
        session.left -= len(data)
        return data

    def unread_users(self, session):
        """First uncovered character of each user event in this agent's own context."""
        for i in self.snapshot.user_indices:
            spans = session.local_coverage.spans.get(f"event:{i}", [])
            offset = spans[0][1] if spans and spans[0][0] == 0 else 0
            if offset < len(self.snapshot.events[i].text):
                yield i, offset

    def _trace(self, a, session=None):
        events = self.snapshot.events
        start = a.get("start", 0)
        queries = [q.casefold() for q in [a.get("query"), *a.get("queries", [])] if q]
        rows: list[dict] = []
        positions = (
            self.unread_users(session)
            if a.get("unread_users")
            else ((i, a.get("offset", 0) if i == start else 0) for i in range(start, len(events)))
        )
        for i, offset in positions:
            if i < start:
                continue
            event = events[i]
            if a.get("kind") and event.kind != a["kind"]:
                continue
            if queries and not any(q in event.text.casefold() for q in queries):
                continue
            rows.append(
                {
                    "index": i,
                    "kind": event.kind,
                    "receipt": f"event:{i}",
                    "offset": offset,
                    "chars": len(event.text),
                    "text": event.text[offset : offset + 8000],
                }
            )
            if len(rows) >= min(20, a.get("limit", 10)) or (
                a.get("unread_users") and offset + 8000 < len(event.text)
            ):
                break
        next_start = None
        if rows:
            last = rows[-1]
            index = last["index"]
            if a.get("unread_users") and last["offset"] + len(last["text"]) < last["chars"]:
                next_start = index
            elif index + 1 < len(events):
                next_start = index + 1
        return {"event_count": len(events), "results": rows, "next_start": next_start}

    async def perform(self, session, fn, a):
        if fn == "propose_context":
            text = a["text"].strip()
            if not text:
                raise ValueError("Provide a suggestion")
            if self._unread_since is not None:
                raise ValueError(
                    f"Check the current step with read_trace(start={self._unread_since}) "
                    "or inspect_state before proposing context"
                )
            suggestion = Suggestion(self.snapshot.cursor, text, session.resolve(a["evidence"]))
            if self.on_proposal:
                await self.on_proposal(suggestion)
            self.suggestion = suggestion
            return {"proposed": True}
        if session.left <= 0:
            raise ValueError("Read budget exhausted")
        if fn == "read_trace":
            return self._trace(a, session)
        # The model can only select an existing, parameterless read capability.
        name = a["name"]
        if name not in self._observations:
            try:
                observation = await self._readers[name]()
            except ValueError:
                raise ValueError("Observation unavailable") from None
            if observation.revision != self.snapshot.revision:
                raise ValueError("Observation no longer matches the task revision")
            self._observations[name] = observation
        text = self._observations[name].text
        offset = a.get("offset", 0)
        return {
            "results": [
                {
                    "name": name,
                    "receipt": f"state:{name}",
                    "offset": offset,
                    "chars": len(text),
                    "text": text[offset : offset + 8000],
                }
            ]
        }

    def record(self, session, fn, row):
        session.covered(row["receipt"], row["offset"], len(row["text"]))
        if not row["text"].strip():
            return
        if self._unread_since is not None and (
            fn == "inspect_state" or row["index"] >= self._unread_since
        ):
            self._unread_since = None
        kind: Literal["event", "observation"] = "event" if fn == "read_trace" else "observation"
        key = row["index"] if kind == "event" else row["name"]
        ref = Reference(kind, f"{self.snapshot.task_id}:{key}", str(self.snapshot.revision))
        session.grant(row["receipt"], ref)


async def reflect_task(
    settings,
    store,
    snapshot: TaskSnapshot,
    *,
    readers: Readers | None = None,
    library: LibrarySkill | None = None,
    lead: DreamingLead | None = None,
    archive: Archive | None = None,
) -> Suggestion | None:
    """Host entry point. Run off the foreground loop and check the result at the next step."""
    from .lead import DreamingLead
    from .session import DreamingAgent

    notebook = await Notebook.load(store, snapshot.scope)
    task = TaskSkill(snapshot, readers)
    session = DreamingAgent(notebook, task=task, library=library, archive=archive, store=store)
    await (lead or DreamingLead()).run(
        settings,
        session,
        f"Reflect on the current task through {len(snapshot.events)} visible events.",
    )
    await commit_reflection(store, notebook, library, task.suggestion)
    return task.suggestion


async def commit_reflection(
    store, notebook: Notebook, library, suggestion: Suggestion | None = None
):
    """Commit one successful turn. Live L4 has its own, earlier evidence check."""
    if notebook.changes or (library and suggestion):
        async with store.transaction() as conn:
            if library:
                refs = notebook.references_to_verify()
                if suggestion:
                    refs.update(suggestion.sources)
                await library.verify(conn, refs)
            await notebook.persist(conn)
        notebook.base.update({key: change.note for key, change in notebook.changes.items()})
        notebook.changes.clear()
