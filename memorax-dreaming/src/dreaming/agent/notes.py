"""Host-scoped notes. Revisions inherit exact passages, never session permissions."""

from __future__ import annotations

from dataclasses import asdict, dataclass
from typing import Literal
from uuid import uuid4

from pydantic import TypeAdapter

from .specs import I, S, tool


@dataclass(frozen=True)
class Scope:
    project_id: str
    user_id: str
    industry: str | None = None
    track: str | None = None

    def __post_init__(self):
        if not self.project_id or not self.user_id:
            raise ValueError("A project and user are required")


@dataclass(frozen=True, order=True)
class Reference:
    kind: Literal["chunk", "event", "observation"]
    key: str
    version: str


@dataclass(frozen=True)
class Passage:
    text: str
    sources: tuple[Reference, ...]


@dataclass(frozen=True)
class Note:
    note_id: str
    version: int
    text: str | None
    sources: tuple[Reference, ...]
    parts: tuple[Passage, ...] = ()

    def __post_init__(self):
        if self.parts and (
            self.text != "\n\n".join(p.text for p in self.parts)
            or set(self.sources) != {ref for p in self.parts for ref in p.sources}
            or any(not p.text.strip() or not p.sources for p in self.parts)
        ):
            raise ValueError("Note body or evidence differs from its passages")

    @property
    def passages(self):
        if self.text is None:
            return ()
        return self.parts or (Passage(self.text, self.sources),)


@dataclass(frozen=True)
class Change:
    expected: int
    note: Note
    earlier: tuple[Note, ...] = ()
    fresh: tuple[Reference, ...] | None = None


_CHANGES = TypeAdapter(list[Change])
EVIDENCE = {"type": "array", "items": S, "minItems": 1, "uniqueItems": True}
_INDEX = {**I, "minimum": 0}
_NEW = {"text": S, "evidence": EVIDENCE}
_VERSION = {"note_id": S, "version": I}
TOOLS = [
    tool(
        "search_notes",
        "Read notes in this scope, with zero-based parts and sources. Optional substring and offset.",
        {"query": S, "start": _INDEX},
    ),
    tool(
        "read_evidence",
        "Reopen one source by its zero-based position in a previously read note's sources. "
        "Only current, authorized L1 text returns a new receipt. Optional character offset.",
        {**_VERSION, "source": _INDEX, "offset": _INDEX},
        ["note_id", "version", "source"],
    ),
    tool(
        "save_note",
        "Create a note with text + evidence, or a list of independently evidenced parts. "
        "To edit, first read it, give note_id, version and keep (old part indices to copy exactly). "
        "Omitted parts retire. keep=[] replaces everything. Supply fresh L1 receipts for each "
        "new/changed passage. Never rewrite retained facts using unrelated receipts.",
        {
            **_VERSION,
            **_NEW,
            "keep": {"type": "array", "items": _INDEX, "uniqueItems": True},
            "parts": {
                "type": "array",
                "items": {
                    "type": "object",
                    "properties": _NEW,
                    "required": list(_NEW),
                    "additionalProperties": False,
                },
            },
        },
    ),
    tool("forget_note", "Retire a note you read by its id and version.", _VERSION, list(_VERSION)),
]


class Notebook:
    """Stage every revision across contexts. The host owns scope and commit."""

    def __init__(self, scope: Scope, notes=()):
        self.scope = scope
        self.base = {n.note_id: n for n in notes}
        self.changes: dict[str, Change] = {}

    @classmethod
    async def load(cls, store, scope: Scope, *, note_id: str | None = None) -> Notebook:
        notes = await store.load_notes(scope, note_id=note_id)
        return cls(scope, notes.values())

    def snapshot(self) -> list:
        return _CHANGES.dump_python(list(self.changes.values()), mode="json")

    def restore(self, changes: list):
        self.changes = {c.note.note_id: c for c in _CHANGES.validate_python(changes)}

    def current(self, key: str) -> Note | None:
        return self.changes[key].note if key in self.changes else self.base.get(key)

    def search(self, query, start):
        notes = (self.current(k) for k in dict.fromkeys([*self.base, *self.changes]))
        hits = [
            n for n in notes if n is not None and n.text and query.casefold() in n.text.casefold()
        ]
        rows = []
        for n in hits[start : start + 20]:
            rows.append(
                {
                    "note_id": n.note_id,
                    "version": n.version,
                    "text": n.text,
                    "sources": [asdict(r) for r in n.sources],
                    "parts": [
                        {
                            "index": i,
                            "text": p.text,
                            "sources": [n.sources.index(r) for r in p.sources],
                        }
                        for i, p in enumerate(n.passages)
                    ],
                }
            )
        return {"total": len(hits), "results": rows}

    def stage(self, note: Note, *, fresh: set[Reference] | None = None):
        old = self.base.get(note.note_id)
        staged = self.changes.get(note.note_id)
        expected = staged.expected if staged else (old.version if old else 0)
        earlier = (*staged.earlier, staged.note) if staged else ()
        if not expected and note.text is None:
            self.changes.pop(note.note_id, None)
        else:
            refs = set(note.sources) if fresh is None else fresh.copy()
            if staged:
                refs.update(staged.fresh if staged.fresh is not None else staged.note.sources)
            self.changes[note.note_id] = Change(expected, note, earlier, tuple(sorted(refs)))

    def references_to_verify(self):
        # Exact inherited passages can belong to earlier, unmounted batches.
        # They never confer read rights. Every newly written passage must be checked.
        return {
            ref
            for change in self.changes.values()
            for ref in (change.fresh if change.fresh is not None else change.note.sources)
        }

    async def persist(self, conn):
        """CAS the head and append immutable history inside the owner's transaction."""
        for key, change in sorted(self.changes.items()):
            await conn.write_note(self.scope, change)


class NoteSkill:
    specs = TOOLS

    def __init__(self, notebook):
        self.notebook = notebook
        self.viewed = {}
        self.reopened = {}

    def record(self, session, fn, row):
        if fn == "search_notes":
            self.viewed[row["note_id"]] = row["version"]
        elif fn == "read_evidence" and row["text"].strip():
            ref = self.reopened[row["receipt"]]
            session.grant(row["receipt"], ref)
            session.cover_original(ref, row["offset"], len(row["text"]))

    async def perform(self, session, fn, args):
        if fn == "search_notes":
            if session.left <= 0:
                raise ValueError("Read budget exhausted")
            return self.notebook.search(args.get("query", ""), args.get("start", 0))
        key = args.get("note_id")
        if (key is None) != ("version" not in args):
            raise ValueError(
                "For a new note omit note_id, version and keep. To revise, use the exact ID and version returned by search_notes."
            )
        old = self.notebook.current(key) if key is not None else None
        if key is not None and (
            not old
            or not old.text
            or self.viewed.get(key) != old.version
            or old.version != args["version"]
        ):
            raise ValueError(
                "Use search_notes first and copy its exact note_id and version. Omit both for a new note."
            )
        if fn == "read_evidence":
            if old is None:
                raise ValueError("Read a note before reopening evidence")
            i = args["source"]
            if session.left <= 0 or i >= len(old.sources):
                raise ValueError("Evidence unavailable")
            ref = old.sources[i]
            text = await session.read_original(ref)
            start = args.get("offset", 0)
            if not text or not text[start : start + 6000].strip():
                raise ValueError("Evidence unavailable at this revision or offset")
            receipt = f"source:{key}:{old.version}:{i}"
            self.reopened[receipt] = ref
            return {
                "results": [
                    {
                        "receipt": receipt,
                        "text": text[start : start + 6000],
                        "offset": start,
                        "chars": len(text),
                    }
                ]
            }
        key = key or str(uuid4())
        version = old.version + 1 if old else 1
        fresh = set()
        if fn == "forget_note":
            note = Note(key, version, None, ())
        else:
            if bool(old) != ("keep" in args):
                raise ValueError(
                    "For revisions include keep=[indices of unchanged parts]. Use [] only for full replacement"
                )
            keep = args.get("keep", [])
            if old and any(i >= len(old.passages) for i in keep):
                raise ValueError(
                    f"keep takes part indices 0 to {len(old.passages) - 1}. Source indices are separate."
                )
            parts = [old.passages[i] for i in keep] if old else []
            additions = args.get("parts", [])
            if "text" in args or "evidence" in args:
                if "parts" in args:
                    raise ValueError(
                        "Remove BOTH top-level text and evidence when using parts. "
                        'Use parts=[{"text":"new passage","evidence":["receipt"]}]. '
                        "Retain existing passages by index in keep."
                    )
                if not all(k in args for k in _NEW):
                    raise ValueError(
                        "Supply text with this session's evidence array. To keep old passages only, omit text and evidence."
                    )
                additions = [args]
            for item in additions:
                text = item["text"].strip()
                if not text or "\x00" in text:
                    raise ValueError("A nonempty note is required")
                refs = session.resolve(item["evidence"])
                fresh.update(refs)
                parts.append(Passage(text, refs))
            if not parts:
                raise ValueError("Supply a passage or use forget_note")
            if old and not additions and tuple(parts) == old.passages:
                return {"note_id": key, "version": old.version, "unchanged": True}
            refs = tuple(sorted({r for part in parts for r in part.sources}))
            note = Note(key, version, "\n\n".join(p.text for p in parts), refs, tuple(parts))
        self.notebook.stage(note, fresh=fresh)
        self.viewed[key] = note.version
        return {"note_id": key, "version": note.version, "retired": note.text is None}
