"""Capability, salience and handoff tests. All model responses are local fixtures."""

from __future__ import annotations

import asyncio
import json
import os
import shutil
from dataclasses import FrozenInstanceError, replace
from unittest.mock import AsyncMock
from uuid import uuid4

import pytest

from dreaming import ModelSettings
from dreaming.agent import runtime, sandbox
from dreaming.agent.bridge import SeedBridge
from dreaming.agent.harness import TaskHarness
from dreaming.agent.notes import Notebook, Scope
from dreaming.agent.session import DreamingAgent
from dreaming.agent.task import (
    Observation,
    TaskSkill,
    TaskSnapshot,
    TraceEvent,
    reflect_task,
)
from dreaming.events import FunctionCall, ToolOutput
from dreaming.store import MemoryStore, StorageConflictError
from dreaming.wiki.evidence import EvidenceChunk
from dreaming.wiki.explorer import LibrarySkill
from dreaming.wiki.pipeline import working_copy

SCOPE = Scope("p", "u")
SNAPSHOT = TaskSnapshot(
    SCOPE,
    "task-A",
    7,
    (TraceEvent("user", "Review the contract"), TraceEvent("tool", "The annex is binding.")),
)


def settings():
    return ModelSettings(api_key="fixture", model="demo")


def library(count=2):
    data = {}
    for n in range(1, count + 1):
        doc_id = f"doc{n}"
        text = f"An original document numbered {n} with literal source evidence."
        data[doc_id] = [
            EvidenceChunk(str(uuid4()), doc_id, uuid4(), 1, 0, f"{n}.txt", text, ((0, len(text)),))
        ]
    return data


def documents(scope=SCOPE):
    return LibrarySkill(scope, working_copy(uuid4(), library(), []), None, [1, 2])


async def mounted_documents(store):
    lib = documents()
    await store.set_library(SCOPE, [chunk for doc in lib.docs.values() for chunk in doc.chunks])
    return replace(lib, store=store)


async def test_l1_is_frozen_and_task_mounts_only_readers():
    call = FunctionCall(type="function_call", name="read", call_id="1", arguments="{}")
    result = ToolOutput(type="function_call_output", call_id="1", output="Read-only fixture")
    snapshot = TaskSnapshot.from_items(SCOPE, "task-A", 7, [call, result])
    result.output = "changed later"
    docs = documents()
    task = TaskSkill(snapshot)
    agent = DreamingAgent(Notebook(SCOPE), task=task, library=docs)
    assert not agent.allow_shell
    assert "inspect_state" not in agent.validators and "fast_search" not in agent.validators
    for tool in (
        "update_trace",
        "delete_source",
        "create_wiki",
        "update_wiki",
        "set_agenda",
        "create_index",
        "exec_command",
        "library_shell",
    ):
        assert tool not in agent.validators
        with pytest.raises(RuntimeError, match="Unknown"):
            await agent.call(tool, {})
    with pytest.raises(RuntimeError, match="disabled"):
        agent.enable_container("image")
    with pytest.raises(RuntimeError, match="disabled"):
        agent.observe_shell("x")
    with pytest.raises(FrozenInstanceError):
        snapshot.events[0].text = "changed"
    with pytest.raises(FrozenInstanceError):
        docs.docs[1].text = "changed"
    with pytest.raises(TypeError):
        docs.docs[1].offsets["other"] = 0
    with pytest.raises(TypeError):
        docs.docs[1] = None
    rows = (await agent.call("read_trace", {"query": "fixture"}))["results"]
    assert len(rows) == 1 and json.loads(rows[0]["text"])["output"] == "Read-only fixture"
    assert "error" in await agent.call("read_trace", {"project_id": "other"})
    with pytest.raises(ValueError, match="scope"):
        DreamingAgent(Notebook(SCOPE), task=TaskSkill(replace(snapshot, scope=Scope("p", "v"))))
    with pytest.raises(ValueError, match="scope"):
        DreamingAgent(Notebook(SCOPE), task=task, library=documents(Scope("p", "u", "other")))


def test_bridge_restricts_exposed_tools_and_does_not_inherit_other_conversations():
    agent = DreamingAgent(Notebook(SCOPE), task=TaskSkill(SNAPSHOT))
    cfg = settings()
    bridge = SeedBridge(cfg, agent, "task prefix", agent.instructions)
    payload = {
        "model": cfg.model,
        "tools": [
            {"type": "function", "name": "exec_command"},
            {"type": "function", "name": "unrelated_host_tool"},
        ],
        "input": [
            {"role": "user", "content": "out-of-scope history"},
            {"role": "user", "content": "task prefix"},
        ],
    }
    body = bridge.project(payload)
    assert body["messages"] == [
        {"role": "system", "content": agent.instructions},
        {"role": "user", "content": "task prefix"},
    ]
    assert {tool["function"]["name"] for tool in body["tools"]} == set(agent.validators)
    agent.advice_first = True
    assert [t["function"]["name"] for t in bridge.project(payload)["tools"]] == ["propose_context"]
    bridge.calls = agent.limit
    assert "tools" not in bridge.project(payload)
    for override in ({"model": "other"}, {"previous_response_id": "unseen"}):
        with pytest.raises(ValueError):
            bridge.project({**payload, **override})


async def test_mixed_evidence_and_freeform_note_lifecycle():
    notebook = Notebook(SCOPE)
    observe = AsyncMock(return_value=Observation(7, "Annex approved"))
    task = TaskSkill(SNAPSHOT, {"status": observe})
    docs = documents()
    agent = DreamingAgent(notebook, task=task, library=docs)
    assert "Decide for yourself" in agent.instructions
    args = {
        "text": "Annex provisions can change a review.",
        "evidence": ["event:1", "doc:2", "state:status"],
    }
    await agent.call("list_sources", {"contains": ""})
    await agent.call("read_trace", {"start": 1})
    assert "error" in await agent.call("save_note", args)
    assert "error" in await agent.call("inspect_state", {"name": "status", "command": "edit"})
    assert "error" in await agent.call("inspect_state", {"name": "other"})
    observe.assert_not_called()
    await agent.call("inspect_state", {"name": "status"})
    await agent.call("inspect_state", {"name": "status"})
    observe.assert_awaited_once_with()
    assert "error" in await agent.call("save_note", args)  # document metadata is insufficient
    await agent.call("read_sources", {"doc_ids": [2]})
    assert "error" in await agent.call("save_note", {**args, "user_id": "other"})
    saved = await agent.call("save_note", args)
    assert saved["version"] == 1 and not docs.vault.pages and task.suggestion is None
    note = notebook.current(saved["note_id"])
    assert {(r.kind, r.key, r.version) for r in note.sources} == {
        ("chunk", docs.docs[2].chunks[0].chunk_id, "1"),
        ("event", "task-A:1", "7"),
        ("observation", "task-A:status", "7"),
    }
    # Resume in a fresh Wiki context with the same L2 changes but no earlier read receipts.
    restored = Notebook(SCOPE)
    restored.restore(json.loads(json.dumps(notebook.snapshot())))
    reviewer = DreamingAgent(restored, library=docs)
    assert reviewer.allow_shell and "create_wiki" in reviewer.validators
    assert "error" in await reviewer.call(
        "create_wiki", {"title": "No receipt", "body": "Not read again", "sources": [2]}
    )
    version = {"note_id": note.note_id, "version": 1}
    assert "error" in await reviewer.call("forget_note", version)
    assert (await reviewer.call("search_notes", {"query": "provisions"}))["total"] == 1
    edit = {**version, "keep": [], "text": "Review signed annexes.", "evidence": ["doc:2"]}
    assert "error" in await reviewer.call("save_note", edit)
    await reviewer.call("read_sources", {"doc_ids": [2]})
    assert (await reviewer.call("save_note", edit))["version"] == 2
    assert "error" in await reviewer.call("save_note", edit)
    assert "error" in await reviewer.call("forget_note", version)
    assert (await reviewer.call("forget_note", {**version, "version": 2}))["retired"]
    assert (await reviewer.call("search_notes", {}))["total"] == 0 and not restored.changes


async def test_empty_stale_and_over_budget_reads_give_no_receipts():
    observe = AsyncMock(return_value=Observation(8, "Newer revision"))
    task = TaskSkill(SNAPSHOT, {"status": observe})
    notebook = Notebook(SCOPE)
    agent = DreamingAgent(notebook, task=task)
    assert "error" in await agent.call("inspect_state", {"name": "status"})
    await agent.call("read_trace", {"start": 1, "offset": 999})
    agent.left = 1
    assert (await agent.call("read_trace", {}))["truncated"]
    assert not agent.receipts
    for receipt in ("state:status", "event:0", "event:1"):
        args = {"text": "Unsupported", "evidence": [receipt]}
        assert "error" in await agent.call("save_note", args)
        assert "error" in await agent.call("propose_context", args)
    assert task.suggestion is None and not notebook.changes


@pytest.mark.parametrize("propose", [False, True])
async def test_zero_notes_is_success_and_context_is_scoped_to_next_decision(monkeypatch, propose):
    store = MemoryStore()

    async def scripted(cfg, agent, prompt, instructions):
        assert "writing nothing" in " ".join(instructions.split())
        await agent.call("read_trace", {})
        if propose:
            await agent.call("propose_context", {"text": "Check annex.", "evidence": ["event:1"]})

    monkeypatch.setattr(runtime, "research", scripted)
    suggestion = await reflect_task(settings(), store, SNAPSHOT)
    assert not (await Notebook.load(store, SCOPE)).base
    if not propose:
        assert suggestion is None
        return
    assert suggestion.for_next_step(SNAPSHOT) == "Check annex."
    for newer in (
        replace(SNAPSHOT, scope=Scope("p", "v")),
        replace(SNAPSHOT, task_id="other"),
        replace(SNAPSHOT, revision=8),
        replace(SNAPSHOT, events=SNAPSHOT.events + (TraceEvent("tool", "checked"),)),
    ):
        assert suggestion.for_next_step(newer) is None


async def test_failed_context_does_not_commit_notes_or_suggestions(monkeypatch):
    store = MemoryStore()

    async def abort(cfg, agent, prompt, instructions):
        await agent.call("read_trace", {})
        args = {"text": "Important", "evidence": ["event:1"]}
        assert (await agent.call("save_note", args))["version"] == 1
        assert (await agent.call("propose_context", args))["proposed"]
        raise RuntimeError("interrupted")

    monkeypatch.setattr(runtime, "research", abort)
    with pytest.raises(RuntimeError, match="interrupted"):
        await reflect_task(settings(), store, SNAPSHOT)
    assert not (await Notebook.load(store, SCOPE)).base


async def test_document_files_are_read_only_and_unsafe_sandbox_fails_closed(tmp_path, monkeypatch):
    doc = documents().docs[1]
    runtime._materialize(tmp_path / "library", [doc])
    staged = tmp_path / "library" / doc.path
    assert staged.read_text() == doc.text and staged.stat().st_mode & 0o222 == 0
    with pytest.raises(ValueError, match="path"):
        runtime._materialize(tmp_path / "bad", [replace(doc, path="public/../../escaped")])
    with pytest.raises(FileExistsError):
        runtime._materialize(tmp_path / "duplicate", [doc, doc])

    async def overwrite(args, cwd, **kwargs):
        (cwd / "sample.txt").write_text("changed")
        return 0, "READ_ONLY_OK"

    monkeypatch.setattr(shutil, "which", lambda x: x)
    monkeypatch.setattr(sandbox, "_run", overwrite)
    with pytest.raises(RuntimeError, match="write access"):
        await sandbox.check_sandbox()


@pytest.mark.skipif(
    os.getenv("DREAMING_TEST_CODEX") != "1" or not shutil.which("codex"),
    reason="requires DREAMING_TEST_CODEX=1 and the Codex CLI",
)
async def test_codex_app_server_can_reflect_in_flight_without_shell(monkeypatch):
    monkeypatch.setenv("DREAMING_CODEX_SHELL_IMAGE", "must-not-be-used")
    store = MemoryStore()

    async def generate(self, body):
        assert not list(self.session.workspace.iterdir())
        assert {t["function"]["name"] for t in body["tools"]} == {
            "read_trace",
            "read_evidence",
            "source_coverage",
            "propose_context",
            "search_notes",
            "save_note",
            "forget_note",
        }
        assert "The annex is binding" not in body["messages"][0]["content"]
        if self.calls == 0:
            name, args = "read_trace", {"start": 1}
        elif self.calls == 1:
            assert "The annex is binding" in body["messages"][-1]["content"]
            name, args = "propose_context", {"text": "Check annex.", "evidence": ["event:1"]}
        else:
            name = None
        message = {"content": "DONE"}
        if name:
            message = {
                "tool_calls": [
                    {
                        "id": f"call_{self.calls}",
                        "function": {"name": name, "arguments": json.dumps(args)},
                    }
                ]
            }
        return {
            "model": body["model"],
            "choices": [{"finish_reason": "stop", "message": message}],
            "usage": {"total_tokens": 3, "prompt_tokens": 2, "completion_tokens": 1},
        }

    monkeypatch.setattr(SeedBridge, "generate", generate)
    suggestion = await reflect_task(settings(), store, SNAPSHOT)
    assert suggestion.for_next_step(SNAPSHOT) == "Check annex."
    assert not (await Notebook.load(store, SCOPE)).base


async def test_note_scope_reuse_conflict_and_retirement(monkeypatch):
    store = MemoryStore()

    async def remember(cfg, agent, prompt, instructions):
        await agent.call("read_trace", {})
        saved = await agent.call("save_note", {"text": "复核附件", "evidence": ["event:1"]})
        assert saved["version"] == 1

    monkeypatch.setattr(runtime, "research", remember)
    assert await reflect_task(settings(), store, SNAPSHOT) is None
    for scope in (Scope("p", "v"), Scope("q", "u"), Scope("p", "u", "other")):
        assert not (await Notebook.load(store, scope)).base
    book = await Notebook.load(store, SCOPE)
    stale = await Notebook.load(store, SCOPE)
    (note,) = book.base.values()
    assert note.text == "复核附件" and note.sources == (SNAPSHOT.event_ref(1),)
    book.stage(replace(note, version=2, text="复核生效附件", parts=()))
    stale.stage(replace(note, version=2, text=None, sources=(), parts=()))
    async with store.transaction() as tx:
        await book.persist(tx)
        await book.persist(tx)
    with pytest.raises(StorageConflictError):
        async with store.transaction() as tx:
            await stale.persist(tx)
    current = await Notebook.load(store, SCOPE)
    assert current.current(note.note_id).text == "复核生效附件"
    current.stage(replace(note, version=3, text=None, sources=(), parts=()))
    async with store.transaction() as tx:
        await current.persist(tx)
    assert not (await Notebook.load(store, SCOPE)).base


async def test_foreground_never_waits_or_reuses_an_old_suggestion(monkeypatch):
    store = MemoryStore()
    release = asyncio.Event()
    done = asyncio.Event()

    async def reflect(cfg, agent, prompt, instructions):
        await release.wait()
        await agent.call("read_trace", {})
        await agent.call("propose_context", {"text": "Check annex.", "evidence": ["event:1"]})
        done.set()

    monkeypatch.setattr(runtime, "research", reflect)
    harness = TaskHarness(settings(), store)
    try:
        assert harness.start(SNAPSHOT)
        assert not harness.start(SNAPSHOT)
        assert harness.before_step(SNAPSHOT) is None
        release.set()
        await asyncio.wait_for(done.wait(), 2)
        assert harness.before_step(SNAPSHOT) == "Check annex."
        assert harness.before_step(SNAPSHOT) is None
        done.clear()
        assert harness.start(SNAPSHOT)
        await asyncio.wait_for(done.wait(), 2)
        assert harness.before_step(replace(SNAPSHOT, revision=8)) is None
        assert harness.before_step(SNAPSHOT) is None
        release.clear()
        assert harness.start(SNAPSHOT)
    finally:
        await harness.close()
    assert not (await Notebook.load(store, SCOPE)).base
