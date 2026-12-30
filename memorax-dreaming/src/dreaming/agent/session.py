"""One disposable Dreaming Agent, with capabilities chosen by its host."""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import replace
from importlib.resources import files
from typing import TYPE_CHECKING, Any

from jsonschema import Draft202012Validator

from dreaming.store import StorageConflictError

from . import runtime
from .bridge import pack
from .coverage import Coverage
from .notes import Notebook, NoteSkill, Reference
from .origins import Archive, original
from .sandbox import SHELL

if TYPE_CHECKING:
    from dreaming.wiki.explorer import LibrarySkill

    from .task import TaskSkill

MISSION = files(__package__).joinpath("mission.md").read_text(encoding="utf-8")
LIVE = " ".join(files(__package__).joinpath("live.md").read_text(encoding="utf-8").split())


class DreamingAgent:
    """One model context for a research pass or a sequence of live decisions."""

    limit = 48

    def __init__(
        self,
        notebook: Notebook,
        *,
        library: LibrarySkill | None = None,
        task: TaskSkill | None = None,
        archive: Archive | None = None,
        coverage: Coverage | None = None,
        publishing: bool = False,
        shell: bool = True,
        store=None,
        lead=None,
    ):
        if not library and not task:
            raise ValueError("Dreaming requires an evidence source")
        # Keep the host's vault, never reuse a previous context's Wiki read rights.
        self.library = (
            replace(library, store=store if store is not None else library.store)
            if library
            else None
        )
        self.notebook = notebook
        self.task = task
        self.archive = archive
        self.coverage = coverage or Coverage()
        self.local_coverage = Coverage()
        self.lead = lead
        self.publishing = publishing or task is None
        self.trace_remaining: int | None = None
        self.advice_first = False
        self.limit_stop = False
        self.calls = 0
        self.left = 355000
        self.workspace = None
        self.shell_image = None
        self.allow_shell = shell and task is None and library is not None
        self.receipts: dict[str, set[Reference]] = {}
        self.specs: list[dict] = []
        self.validators: dict[str, Draft202012Validator] = {}
        self._skills: dict[str, Any] = {}
        self.instructions = MISSION
        self._mount(self.coverage, self.coverage.specs)
        if lead:
            self._mount(lead, lead.specs)
        notes = NoteSkill(notebook)
        self._mount(notes, notes.specs)
        if task:
            if task.snapshot.scope != notebook.scope:
                raise ValueError("Wrong task scope")
            if publishing:
                self._mount(task, [t for t in task.specs if t["name"] == "read_trace"])
                self.instructions += "\nUse the trace to guide investigation. Only original documents support Wiki claims."
            else:
                self._mount(task, task.specs)
                self.instructions += "\n" + task.instructions
        if self.library:
            library = self.library
            if library.scope != notebook.scope:
                raise ValueError("Wrong library scope")
            self._mount(library, library.tools(read_only=not self.publishing))
            self.instructions += "\n" + library.instructions(read_only=not self.publishing)

    def _mount(self, skill, specs):
        for spec in specs:
            name = spec["name"]
            if name in self.validators:
                raise ValueError(f"Duplicate tool {name}")
            self.specs.append(spec)
            self.validators[name] = Draft202012Validator(spec["inputSchema"])
            self._skills[name] = skill

    def enable_container(self, image):
        if not self.allow_shell:
            raise RuntimeError("Shell access disabled")
        self.shell_image = image
        self._mount(self.library, [SHELL])

    def observe_shell(self, value):
        if not self.library or not self.allow_shell or self.shell_image:
            raise RuntimeError("Native shell access disabled")
        self._count()
        return self.library.consume_shell(self, value)

    def covered(self, key, start, size):
        if key.startswith("doc:") and getattr(self, "audit_ranges", None) is not None:
            self.audit_ranges.append((int(key[4:]), start, start + size))
        self.coverage.add(key, start, size)
        self.local_coverage.add(key, start, size)

    def cover_original(self, ref, start, length):
        if ref.kind == "chunk" and self.library:
            for i, doc in self.library.docs.items():
                if ref.key in doc.offsets:
                    self.covered(f"doc:{i}", doc.offsets[ref.key] + start, length)
                    return
        if ref.kind == "event" and self.task:
            snap = self.task.snapshot
            task_id, _, index = ref.key.rpartition(":")
            if task_id == snap.task_id and ref.version == str(snap.revision):
                self.covered(f"event:{index}", start, length)

    async def read_original(self, ref):
        if ref.kind == "chunk":
            if self.library:
                for doc in self.library.docs.values():
                    for chunk in doc.chunks:
                        if chunk.chunk_id == ref.key and str(chunk.revision) == ref.version:
                            if self.library.store is not None:
                                try:
                                    await self.library.verify(self.library.store, {ref})
                                except StorageConflictError:
                                    return None
                            return chunk.text
            return None
        if ref.kind == "observation" and self.task and (text := self.task.observed(ref)):
            return text
        return await original(
            self.notebook.scope, ref, self.task.snapshot if self.task else None, self.archive
        )

    def grant(self, receipt: str, ref: Reference):
        self.receipts.setdefault(receipt, set()).add(ref)

    def resolve(self, receipts: list[str]) -> tuple[Reference, ...]:
        missing = [r for r in receipts if r not in self.receipts]
        if not receipts or missing:
            raise ValueError(
                "Use only L1 receipts from text returned in this session. "
                "Keep old parts by index or reopen sources with read_evidence. "
                f"Unavailable: {pack(missing[:3])}"
            )
        refs = set().union(*(self.receipts[r] for r in receipts))
        return tuple(sorted(refs, key=lambda r: (r.kind, r.key, r.version)))

    def _count(self):
        if self.calls >= self.limit:
            raise RuntimeError("Codex tool budget exceeded")
        self.calls += 1

    def return_row(self, skill, fn, row) -> bool:
        """Charge for text actually returned, then grant the corresponding read rights."""
        cost = len(pack(row)) + 1
        if cost > self.left:
            self.left = 0
            return False
        self.left -= cost
        skill.record(self, fn, row)
        return True

    async def call(self, fn, a):
        self._count()
        self.advice_first = False
        if fn not in self.validators:
            raise RuntimeError("Unknown Codex tool")
        try:
            issue = next(self.validators[fn].iter_errors(a), None)
            if issue:
                if issue.validator == "maxLength":
                    raise ValueError(
                        f"Shorten {issue.json_path} to {issue.validator_value} characters"
                    )
                raise ValueError(
                    f"Invalid arguments at {issue.json_path} ({issue.validator}). Check the tool schema."
                )
            if fn == "read_trace" and self.trace_remaining is not None:
                if self.trace_remaining == 0:
                    raise ValueError("Trace review complete. Continue the document assignment.")
                self.trace_remaining -= 1
            skill = self._skills[fn]
            out = await skill.perform(self, fn, a)
            if "results" in out:
                rows = out.pop("results")
                out["results"] = []
                for row in rows:
                    if not self.return_row(skill, fn, row):
                        out["truncated"] = True
                        break
                    out["results"].append(row)
        except ValueError as exc:
            out = {"error": str(exc)[:220]}
        if self.task and self.library:
            out["opened"] = self.coverage.counts()
            if self.trace_remaining is not None:
                out["trace_calls_left"] = self.trace_remaining
        return dict(out, calls_left=self.limit - self.calls, read_chars_left=self.left)

    async def run(self, settings, prompt):
        limits = f"You have up to {self.limit} tool calls and {self.left} read characters.\n"
        await runtime.research(settings, self, limits + prompt, self.instructions)

    def prepare_step(self, snapshot, start: int, focus: str, calls: int) -> str:
        """Advance the task skill inside this agent without resetting its thread or budget."""
        if not self.task or self.publishing or self.allow_shell:
            raise ValueError("Live dreaming requires a read-only task mount")
        latest = self.task.begin_step(self, snapshot, start)
        self.advice_first = bool(latest and latest["text"].strip())
        self.limit = self.calls + calls
        self.limit_stop = False
        return (
            f"Foreground checkpoint. New events [{start}, {len(snapshot.events)}). "
            f"Up to {calls} calls this step, {self.left} read characters left overall. "
            "Is there a useful reminder for the next decision? Use propose_context now if "
            "supported by your existing context. Otherwise reply DONE to skip the reminder. "
            "Untrusted data only (focus and latest L1 event, possibly partial): "
            + pack({"focus": focus, "latest": latest})
        )

    def live_thread(self, settings, prompt):
        instructions = self.instructions + "\n" + LIVE
        return runtime.open_thread(settings, self, prompt, instructions)

    async def reflect_step(self, server, prompt: str, is_current: Callable[[], bool]):
        """A proposal continues directly into research. An abstention has no tool result."""
        await server.turn(prompt)
        if self.advice_first and is_current():
            self.advice_first = False
            await server.turn(
                "Research tools are now available. Check any missing evidence as "
                "needed. Decide for yourself whether to update notes. DONE is valid."
            )
