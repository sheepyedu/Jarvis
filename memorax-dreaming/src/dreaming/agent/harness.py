"""Opt-in foreground hooks. The task host chooses when to request reflection."""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable
from dataclasses import dataclass, field
from time import monotonic
from typing import TYPE_CHECKING

from .lead import Budget, DreamingLead
from .notes import Notebook
from .origins import Archive
from .session import DreamingAgent
from .task import (
    Readers,
    Suggestion,
    TaskSkill,
    TaskSnapshot,
    commit_reflection,
    reflect_task,
)

logger = logging.getLogger(__name__)


if TYPE_CHECKING:
    from dreaming.context.search import MemorySearch
    from dreaming.context.working import WorkingMemory
    from dreaming.wiki.explorer import LibrarySkill


@dataclass
class _Step:
    snapshot: TaskSnapshot
    focus: str
    submitted: float = field(default_factory=monotonic)
    taken: bool = False
    suggestion: Suggestion | None = None
    ready_seconds: float | None = None


class TaskHarness:
    """Own one background reflection per foreground task. Never block a model step."""

    def __init__(
        self,
        settings,
        store,
        *,
        budget: Budget | None = None,
        archive: Archive | None = None,
        calls_per_step: int = 6,
    ):
        if not 1 <= calls_per_step <= 48:
            raise ValueError("Invalid live tool allowance")
        self.calls_per_step = calls_per_step
        self.lead = DreamingLead(budget or Budget())
        self.archive = archive
        self.settings = settings
        self.store = store
        self._pending: asyncio.Task[Suggestion | None] | None = None
        self._live: asyncio.Task[None] | None = None
        self._step: _Step | None = None
        self._wake = asyncio.Event()
        self._idle = asyncio.Event()
        self._idle.set()
        self._stopped = False
        self._working: WorkingMemory | None = None

    def foreground(self, snapshot: TaskSnapshot, *, library: LibrarySkill | None = None):
        """Bind read-only foreground tools to a host-authorized baseline and task prefix."""
        from .recall import ForegroundMemory

        return ForegroundMemory(
            self.store, snapshot.scope, library=library, snapshot=snapshot, archive=self.archive
        )

    def context(
        self,
        snapshot: TaskSnapshot,
        *,
        search: MemorySearch | None = None,
        library: LibrarySkill | None = None,
        deadline_ms: int = 150,
    ):
        """Opt in to V2 at a foreground decision. This never starts a reflection."""
        from dreaming.context.manager import ContextManager
        from dreaming.context.working import WorkingMemory

        memory = self.foreground(snapshot, library=library)
        if self._step and not snapshot.extends(self._step.snapshot):
            raise ValueError("Context must extend the latest observed task prefix")
        if self._working is None:
            self._working = WorkingMemory(snapshot)
        else:
            self._working.advance(snapshot)
        if self._step and snapshot != self._step.snapshot:
            self._step.taken = True
            self._step.suggestion = None
        return ContextManager(memory, working=self._working, search=search, deadline_ms=deadline_ms)

    def start(
        self,
        snapshot: TaskSnapshot,
        *,
        readers: Readers | None = None,
        library: LibrarySkill | None = None,
    ) -> bool:
        """One-shot research. Use observe for a continuous, single-context task."""
        if self._pending is not None or self._live is not None or self._stopped:
            return False
        self._pending = asyncio.create_task(
            reflect_task(
                self.settings,
                self.store,
                snapshot,
                readers=dict(readers or {}),
                library=library,
                lead=self.lead,
                archive=self.archive,
            )
        )
        return True

    def observe(
        self,
        snapshot: TaskSnapshot,
        *,
        focus: str = "",
        readers: Readers | None = None,
        library: LibrarySkill | None = None,
    ) -> bool:
        """Offer an append-only prefix without waiting. Mount capabilities on the first call."""
        if self._working and not self._working.closed:
            self._working.advance(snapshot)
        if self._stopped:
            # A final ready hint can outlive the tool budget, but never its checkpoint.
            if self._step and snapshot != self._step.snapshot:
                self._step = None
            return False
        if self._pending is not None:
            return False
        if self._step:
            if not snapshot.extends(self._step.snapshot):
                self._invalidate()
                raise ValueError("Changed task, revision or history requires a new harness")
            if readers is not None or library is not None:
                raise ValueError("Live capabilities are fixed at the first observation")
            if snapshot == self._step.snapshot:
                return False
        if library and library.scope != snapshot.scope:
            raise ValueError("Wrong library scope")
        # Only the latest pending prefix matters. It includes all intervening events.
        self._step = _Step(snapshot, focus[:1200])
        self._idle.clear()
        self._wake.set()
        if self._live is None:
            self._live = asyncio.create_task(self._follow(TaskSkill(snapshot, readers), library))
        return True

    async def _offer(self, suggestion: Suggestion, library: LibrarySkill | None):
        """Deliver independently of later note edits, only while this decision is still open."""
        step = self._step
        if not step or step.taken or suggestion.cursor != step.snapshot.cursor:
            return
        if library and any(r.kind == "chunk" for r in suggestion.sources):
            async with self.store.transaction() as conn:
                await library.verify(conn, set(suggestion.sources))
        # The host may have acted or submitted a newer prefix during verification.
        if step is self._step and not step.taken:
            step.suggestion = suggestion
            step.ready_seconds = monotonic() - step.submitted

    async def _follow(self, task: TaskSkill, library: LibrarySkill | None):
        try:
            book = await Notebook.load(self.store, task.snapshot.scope)
            agent = DreamingAgent(
                book, task=task, library=library, archive=self.archive, store=self.store
            )
            task.on_proposal = lambda suggestion: self._offer(suggestion, agent.library)
            budget = self.lead.budget
            agent.left = budget.chars
            self.lead.reports.clear()
            start = 0
            chars = agent.left
            step = self._step
            assert step is not None
            prompt = agent.prepare_step(
                step.snapshot, start, step.focus, min(self.calls_per_step, budget.calls)
            )
            prompt += "\nHost inventory (untrusted metadata only): " + self.lead.inventory(agent)
            async with agent.live_thread(self.settings, prompt) as server:

                def is_current() -> bool:
                    return step is self._step

                while True:
                    self._wake.clear()
                    calls = agent.calls
                    await agent.reflect_step(server, prompt, is_current)
                    await commit_reflection(self.store, book, agent.library)
                    end = len(step.snapshot.events)
                    self.lead.reports.append(
                        {
                            "role": "task",
                            "events": (start, end),
                            "calls": agent.calls - calls,
                            "chars": chars - agent.left,
                            "opened": agent.coverage.counts(),
                            "seconds": monotonic() - step.submitted,
                            "proposed": task.suggestion is not None,
                            "ready_seconds": step.ready_seconds,
                            "superseded": step is not self._step,
                            "late": step.taken and step.ready_seconds is None,
                        }
                    )
                    # Bound turns even if the model replies DONE without using tools.
                    if (
                        agent.calls >= budget.calls
                        or not agent.left
                        or len(self.lead.reports) >= budget.calls
                    ):
                        self._stopped = True
                        break
                    if step is self._step:
                        self._idle.set()
                        await self._wake.wait()
                    start, step = end, self._step
                    assert step is not None
                    chars = agent.left
                    prompt = agent.prepare_step(
                        step.snapshot,
                        start,
                        step.focus,
                        min(self.calls_per_step, budget.calls - agent.calls),
                    )
        except Exception as error:  # noqa: BLE001 - foreground continues without a hint
            if self._step:
                self._step.suggestion = None
            logger.warning("Live task reflection failed (%s)", type(error).__name__)
        finally:
            task.on_proposal = None
            self._stopped = True
            self._idle.set()

    async def wait_idle(self):
        """For controlled playback and diagnostics only. Foreground decisions never wait."""
        await self._idle.wait()

    def _invalidate(self):
        self._stopped = True
        self._step = None
        self._idle.set()
        if self._live and not self._live.done() and not self._live.cancelling():
            self._live.cancel()

    def before_step(self, current: TaskSnapshot) -> str | None:
        """Take at most one ready, still-current suggestion as untrusted context."""
        suggestion = self.take_suggestion(current)
        return suggestion.text if suggestion else None

    def bind_step(self, snapshot: TaskSnapshot) -> Callable[[], Suggestion | None]:
        """Bind a foreground consumer to one checkpoint. Old consumers cannot affect new ones."""
        step = self._step
        if step is None or step.snapshot != snapshot:
            raise ValueError("Bind only the current live task snapshot")

        def take():
            return self.take_suggestion(snapshot) if self._step is step else None

        return take

    def take_suggestion(self, current: TaskSnapshot) -> Suggestion | None:
        """At the decision boundary, consume the opportunity even if live inference is late."""
        if step := self._step:
            if not current.extends(step.snapshot):
                self._invalidate()
                return None
            step.taken = True
            suggestion, step.suggestion = step.suggestion, None
            return suggestion if current == step.snapshot else None
        pending = self._pending
        if pending is None or not pending.done():
            return None
        self._pending = None
        if pending.cancelled():
            return None
        if (error := pending.exception()) is not None:
            logger.warning("Task reflection failed (%s)", type(error).__name__)
            return None
        suggestion = pending.result()
        return suggestion if suggestion and suggestion.for_next_step(current) else None

    async def close(self):
        self._invalidate()
        if self._working is not None:
            self._working.close()
        if self._live:
            await asyncio.gather(self._live, return_exceptions=True)
            self._live = None
            self._idle.set()
        pending, self._pending = self._pending, None
        if pending is not None:
            pending.cancel()
            await asyncio.gather(pending, return_exceptions=True)
