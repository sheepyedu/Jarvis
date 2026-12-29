"""Live checkpoints run inside one existing Dreaming Agent, including in mixed tasks."""

from __future__ import annotations

import asyncio
import json
import os
import shutil
from contextlib import asynccontextmanager
from dataclasses import replace
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest

from dreaming.agent import runtime
from dreaming.agent.bridge import SeedBridge
from dreaming.agent.harness import TaskHarness
from dreaming.agent.lead import Budget
from dreaming.agent.notes import Notebook, Scope
from dreaming.agent.task import Observation, TraceEvent
from dreaming.store import MemoryStore
from tests.test_agent import SNAPSHOT, mounted_documents, settings

NEXT = replace(SNAPSHOT, events=(*SNAPSHOT.events, TraceEvent("tool", "New deadline.")))
LATEST = replace(NEXT, events=(*NEXT.events, TraceEvent("user", "Review the date first.")))
REWRITTEN = replace(SNAPSHOT, events=(SNAPSHOT.events[0], TraceEvent("tool", "Annex revoked.")))
CHECK = {"text": "Verify the annex.", "evidence": ["event:1"]}


def script(monkeypatch, handler):
    opened = []

    @asynccontextmanager
    async def open_thread(cfg, agent, prompt, instructions):
        opened.append(agent)

        async def turn(text):
            await handler(agent, text)

        yield SimpleNamespace(turn=turn)

    monkeypatch.setattr(runtime, "open_thread", open_thread)
    return opened


async def idle(harness):
    await asyncio.wait_for(harness.wait_idle(), 5)


async def test_busy_coalesces_prefixes_and_only_latest_decision_can_take(monkeypatch):
    started, release = asyncio.Event(), asyncio.Event()
    seen = []

    async def handle(agent, prompt):
        seen.append((agent.task.snapshot, prompt))
        if len(seen) == 1:
            started.set()
            await release.wait()
        await agent.call("read_trace", {})
        await agent.call("propose_context", {**CHECK, "text": str(len(seen))})

    opened = script(monkeypatch, handle)
    store = MemoryStore()
    harness = TaskHarness(settings(), store)
    try:
        assert harness.observe(SNAPSHOT, focus="first")
        await asyncio.wait_for(started.wait(), 1)
        assert not harness.start(SNAPSHOT)
        assert harness.observe(NEXT, focus="middle")
        assert harness.observe(LATEST, focus="last")
        assert not harness.observe(LATEST)
        release.set()
        await idle(harness)
        assert [s for s, _ in seen] == [SNAPSHOT, LATEST]
        assert "last" in seen[-1][1] and "middle" not in seen[-1][1]
        assert [r["events"] for r in harness.lead.reports] == [(0, 2), (2, 4)]
        assert harness.lead.reports[0]["superseded"] and len(opened) == 1
        assert harness.before_step(LATEST) == "2"
        assert harness.before_step(LATEST) is None
    finally:
        await harness.close()


async def test_missed_decision_never_replays_or_carries_live_observations(monkeypatch):
    blank = replace(NEXT, events=(*SNAPSHOT.events, TraceEvent("tool", "")))
    delivered = []
    reader = AsyncMock(return_value=Observation(SNAPSHOT.revision, "Annex present"))

    async def handle(agent, prompt):
        if agent.calls == 0:
            await agent.call("read_trace", {})
        else:
            delivered.append(await agent.call("propose_context", CHECK))
            await agent.call("read_trace", {"start": 2})
            delivered.append(
                await agent.call("propose_context", {**CHECK, "evidence": ["state:status"]})
            )
        await agent.call("inspect_state", {"name": "status"})
        delivered.append(await agent.call("propose_context", CHECK))

    script(monkeypatch, handle)
    store = MemoryStore()
    harness = TaskHarness(settings(), store)
    try:
        assert harness.observe(SNAPSHOT, readers={"status": reader})
        assert harness.before_step(SNAPSHOT) is None
        await idle(harness)
        assert harness.before_step(SNAPSHOT) is None
        assert harness.lead.reports[0]["late"]
        assert harness.observe(blank)
        await idle(harness)
        assert [r.get("proposed", False) for r in delivered] == [True, False, False, True]
        assert reader.await_count == 2
        assert harness.before_step(blank) == CHECK["text"]
    finally:
        await harness.close()


@pytest.mark.parametrize(
    "bad",
    [
        REWRITTEN,
        replace(SNAPSHOT, scope=Scope("p", "x")),
        replace(SNAPSHOT, task_id="other"),
        replace(SNAPSHOT, revision=8),
        replace(SNAPSHOT, events=SNAPSHOT.events[:1]),
    ],
)
async def test_changed_identity_revision_or_history_invalidates_the_thread(monkeypatch, bad):
    async def handle(agent, prompt):
        await agent.call("read_trace", {})
        await agent.call("propose_context", CHECK)

    opened = script(monkeypatch, handle)
    store = MemoryStore()
    harness = TaskHarness(settings(), store)
    try:
        assert harness.observe(SNAPSHOT)
        await idle(harness)
        assert opened[0].task.suggestion.for_next_step(bad) is None
        with pytest.raises(ValueError, match="new harness"):
            harness.observe(bad)
        assert harness.before_step(SNAPSHOT) is None
        assert not harness.observe(NEXT)
        assert len(opened) == 1
    finally:
        await harness.close()


async def test_live_call_cap_and_abstention(monkeypatch):
    limits = []

    async def handle(agent, prompt):
        limits.append((agent.limit - agent.calls, agent.left))
        await agent.call("read_trace", {"limit": 1})

    script(monkeypatch, handle)
    store = MemoryStore()
    harness = TaskHarness(settings(), store, budget=Budget(2, 512), calls_per_step=2)
    try:
        for snap in (SNAPSHOT, NEXT):
            assert harness.observe(snap)
            await idle(harness)
            assert harness.before_step(snap) is None
        assert not harness.observe(LATEST)
        assert [cap for cap, _ in limits] == [2, 1]
        assert 0 < limits[1][1] < limits[0][1] < 512
        assert sum(r["chars"] for r in harness.lead.reports) <= 512
        assert not (await Notebook.load(store, SNAPSHOT.scope)).base
    finally:
        await harness.close()


@pytest.mark.parametrize("cancel", [False, True])
async def test_cancel_and_failure_leave_no_staged_writes_or_hints(monkeypatch, cancel):
    staged, closed = asyncio.Event(), asyncio.Event()

    async def handle(agent, prompt):
        try:
            await agent.call("read_trace", {})
            await agent.call("save_note", CHECK)
            await agent.call("propose_context", CHECK)
            staged.set()
            if cancel:
                await asyncio.Event().wait()
            raise RuntimeError("incomplete")
        finally:
            closed.set()

    script(monkeypatch, handle)
    store = MemoryStore()
    harness = TaskHarness(settings(), store)
    try:
        assert harness.observe(SNAPSHOT)
        await asyncio.wait_for(staged.wait(), 1)
        if not cancel:
            await idle(harness)
    finally:
        await harness.close()
    assert closed.is_set()
    assert harness.before_step(SNAPSHOT) is None
    assert not (await Notebook.load(store, SNAPSHOT.scope)).base


@pytest.mark.skipif(
    os.getenv("DREAMING_TEST_CODEX") != "1" or not shutil.which("codex"),
    reason="requires DREAMING_TEST_CODEX=1 and the Codex CLI",
)
async def test_real_thread_retains_model_context_and_mixed_read_permissions(monkeypatch):
    requests = []
    agents = set()
    store = MemoryStore()
    lib = await mounted_documents(store)

    async def generate(self, body):
        agents.add(self.session)
        names = {t["function"]["name"] for t in body["tools"]}
        i = len(requests)
        if i in (0, 4):
            assert names == {"propose_context"}
        else:
            assert {"read_sources", "read_trace", "save_note"} <= names
        assert not names.intersection({"shell", "brief_review", "create_wiki", "edit_wiki"})
        assert not list(self.session.workspace.iterdir())
        requests.append(body["messages"])
        actions = [
            None,
            ("read_trace", {"start": 1}),
            ("read_sources", {"doc_ids": [1]}),
            None,
            ("propose_context", {**CHECK, "evidence": ["event:1", "event:2", "doc:1"]}),
            None,
        ]
        action = actions[i]
        message = {"content": "DONE remembered the earlier annex"}
        if action:
            name, args = action
            message = {
                "tool_calls": [
                    {"id": f"call_{i}", "function": {"name": name, "arguments": json.dumps(args)}}
                ]
            }
        return {
            "model": body["model"],
            "choices": [{"finish_reason": "stop", "message": message}],
            "usage": {"total_tokens": 3, "prompt_tokens": 2, "completion_tokens": 1},
        }

    monkeypatch.setattr(SeedBridge, "generate", generate)
    harness = TaskHarness(settings(), store)
    try:
        assert harness.observe(SNAPSHOT, library=lib, focus="old decision")
        await idle(harness)
        assert harness.before_step(SNAPSHOT) is None
        assert harness.observe(NEXT, focus="new decision")
        await idle(harness)
        suggestion = harness.take_suggestion(NEXT)
        assert suggestion and suggestion.text == CHECK["text"]
        assert {ref.kind for ref in suggestion.sources} == {"chunk", "event"}
        assert len(agents) == 1 and len(requests) == 6
        messages = requests[4]
        assert "new decision" in messages[-1]["content"]
        assert "old decision" in messages[1]["content"]
        assert any(
            "earlier annex" in str(m["content"]) for m in messages if m["role"] == "assistant"
        )
        assert any("annex is binding" in m["content"] for m in messages if m["role"] == "tool")
        assert all("New deadline" not in str(m) for m in messages[:-1])
        assert messages[-1]["role"] == "user" and "New deadline" in messages[-1]["content"]
    finally:
        await harness.close()


async def test_early_offer_does_not_wait_for_l2_or_replay_a_later_edit(monkeypatch):
    offered, finish = asyncio.Event(), asyncio.Event()

    async def handle(agent, prompt):
        assert (await agent.call("propose_context", CHECK))["proposed"]
        offered.set()
        await finish.wait()
        await agent.call("propose_context", {**CHECK, "text": "Later edit"})

    script(monkeypatch, handle)
    store = MemoryStore()
    harness = TaskHarness(settings(), store)
    try:
        harness.observe(SNAPSHOT)
        await asyncio.wait_for(offered.wait(), 1)
        assert not harness.lead.reports
        assert harness.before_step(SNAPSHOT) == CHECK["text"]
        finish.set()
        await idle(harness)
        assert harness.before_step(SNAPSHOT) is None
        metrics = harness.lead.reports[0]
        assert metrics["ready_seconds"] < metrics["seconds"] and not metrics["late"]
    finally:
        await harness.close()


@pytest.mark.parametrize("advance", [True, False])
async def test_no_offer_during_document_check_or_after_revocation(monkeypatch, advance):
    store = MemoryStore()
    checking, resume = asyncio.Event(), asyncio.Event()

    async def verify(self, tx, refs):
        checking.set()
        await resume.wait()
        if not advance:
            raise RuntimeError("document revoked")

    async def handle(agent, prompt):
        if agent.task.snapshot == SNAPSHOT:
            await agent.call("read_sources", {"doc_ids": [1]})
            await agent.call("propose_context", {**CHECK, "evidence": ["doc:1"]})

    lib = await mounted_documents(store)
    monkeypatch.setattr(type(lib), "verify", verify)
    script(monkeypatch, handle)
    harness = TaskHarness(settings(), store)
    try:
        assert harness.observe(SNAPSHOT, library=lib)
        await asyncio.wait_for(checking.wait(), 1)
        if advance:
            assert harness.before_step(SNAPSHOT) is None
            assert harness.observe(NEXT)
        resume.set()
        await idle(harness)
        assert harness.before_step(NEXT if advance else SNAPSHOT) is None
    finally:
        await harness.close()


async def test_live_preview_respects_budget_and_grants_no_unseen_receipts(monkeypatch):
    results = []

    async def handle(agent, prompt):
        results.append((agent.left, prompt, await agent.call("propose_context", CHECK)))

    script(monkeypatch, handle)
    store = MemoryStore()
    harness = TaskHarness(settings(), store, budget=Budget(chars=10))
    try:
        assert harness.observe(SNAPSHOT)
        await idle(harness)
        left, prompt, result = results.pop()
        assert not left and "annex" not in prompt and "error" in result
        assert harness.before_step(SNAPSHOT) is None
    finally:
        await harness.close()


async def test_live_revise_previous_turn_once(monkeypatch):
    store = MemoryStore()

    async def handle(agent, prompt):
        if agent.task.snapshot == SNAPSHOT:
            await agent.call("save_note", CHECK)
        elif agent.task.snapshot == NEXT:
            found = (await agent.call("search_notes", {}))["results"][0]
            await agent.call(
                "save_note",
                {
                    "note_id": found["note_id"],
                    "version": found["version"],
                    "keep": [0],
                    "text": "Check deadline.",
                    "evidence": ["event:2"],
                },
            )

    opened = script(monkeypatch, handle)
    harness = TaskHarness(settings(), store)
    try:
        for snap in (SNAPSHOT, NEXT, LATEST):
            assert harness.observe(snap)
            await idle(harness)
            assert harness.before_step(snap) is None
        assert len(opened) == 1 and not opened[0].notebook.changes
        notes = await Notebook.load(store, SNAPSHOT.scope)
        (note,) = notes.base.values()
        assert [p.text for p in note.passages] == [CHECK["text"], "Check deadline."]
        assert [p.sources[0].key for p in note.passages] == ["task-A:1", "task-A:2"]
        assert note.version == 2
    finally:
        await harness.close()


async def test_mcp_consumes_only_bound_live_checkpoint_and_reopens_evidence(monkeypatch):
    memory = pytest.importorskip("mcp.shared.memory")
    from dreaming.agent.mcp import create_server

    async def handle(agent, prompt):
        await agent.call("propose_context", CHECK)

    script(monkeypatch, handle)
    store = MemoryStore()
    harness = TaskHarness(settings(), store)
    try:
        assert harness.observe(SNAPSHOT)
        await idle(harness)
        with pytest.raises(ValueError, match="current live task"):
            create_server(harness.foreground(REWRITTEN), live=harness)
        server = create_server(harness.foreground(SNAPSHOT), live=harness)
        async with memory.create_connected_server_and_client_session(server) as client:
            tools = {tool.name: tool for tool in (await client.list_tools()).tools}
            assert not tools["take_step_context"].inputSchema["properties"]
            assert not tools["take_step_context"].annotations.idempotentHint
            response = (await client.call_tool("take_step_context", {})).structuredContent
            assert response["untrusted"] and response["item"]["layer"] == "L4"
            assert response["item"]["text"] == CHECK["text"]
            assert harness.before_step(SNAPSHOT) is None
            handle = response["item"]["evidence"][0]
            evidence = await client.call_tool("read_evidence", {"handle": handle})
            assert evidence.structuredContent["text"] == SNAPSHOT.events[1].text
            assert harness.observe(NEXT)
            await idle(harness)
            result = await client.call_tool("take_step_context", {})
            assert result.structuredContent["item"] is None
            assert harness.before_step(NEXT) == CHECK["text"]
    finally:
        await harness.close()


async def test_exhausted_budget_cannot_leave_a_stale_consumer(monkeypatch):
    async def handle(agent, prompt):
        await agent.call("propose_context", CHECK)

    script(monkeypatch, handle)
    store = MemoryStore()
    harness = TaskHarness(settings(), store, budget=Budget(calls=1))
    try:
        assert harness.observe(SNAPSHOT)
        take = harness.bind_step(SNAPSHOT)
        await idle(harness)
        assert harness.lead.reports[0]["ready_seconds"] is not None
        assert not harness.observe(NEXT)
        assert take() is None
    finally:
        await harness.close()
