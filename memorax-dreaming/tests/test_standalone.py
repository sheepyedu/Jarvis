"""Standalone model, evidence and host publication boundaries."""

import json
import os
import shutil
from dataclasses import replace
from uuid import uuid4

import pytest

from dreaming import ModelSettings, StorageConflictError
from dreaming.agent import runtime
from dreaming.agent.notes import Reference
from dreaming.wiki.pipeline import research, working_copy
from tests.test_agent import SCOPE, library, settings
from tests.test_wiki import authorized_store, explorer


def test_explicit_model_provider():
    for args in [
        {},
        {"api_key": ""},
        {"api_key": "fixture", "completion": print},
        {"api_key": "fixture", "base_url": "http://example.com/"},
    ]:
        with pytest.raises(ValueError):
            ModelSettings(model="demo", **args)
    assert "fixture" not in repr(settings())


async def test_original_source_spans_and_revocation():
    data = library(1)
    chunk = data["doc1"][0]
    chunk.verify_original(chunk.text)
    short = replace(chunk, text="甲乙", source_spans=((0, 1), (2, 3)))
    short.verify_original("甲 乙")
    for original in ("甲", "丙 乙"):
        with pytest.raises(ValueError):
            short.verify_original(original)
    store = await authorized_store(data)
    agent = explorer(working_copy(uuid4(), data), None, [1], store=store)
    ref = Reference("chunk", chunk.chunk_id, str(chunk.revision))
    assert await agent.read_original(ref) == chunk.text
    await store.set_library(SCOPE, [])
    assert await agent.read_original(ref) is None


async def test_late_wiki_conflict_rolls_back_whole_batch(monkeypatch):
    data = library(1)
    store = await authorized_store(data)

    async def edit(cfg, agent, prompt, instructions):
        assert agent.allow_shell and "native read-only Bash" in prompt
        await agent.call("read_sources", {"doc_ids": [1]})
        for name in ("A", "B"):
            await agent.call("create_wiki", {"title": name, "body": name, "sources": [1]})
        await agent.call("save_note", {"text": "draft", "evidence": ["doc:1"]})

    monkeypatch.setattr(runtime, "research", edit)
    delta = await research(settings(), store, SCOPE, uuid4(), data, shell=True)
    _, second = delta.pages
    await store.set_library(SCOPE, data["doc1"], [second.page])
    with pytest.raises(StorageConflictError):
        await store.commit_wiki(SCOPE, delta)
    assert store.wiki_pages(SCOPE) == (second.page,)
    assert not await store.load_notes(SCOPE)


@pytest.mark.skipif(
    os.getenv("DREAMING_TEST_CODEX") != "1" or not shutil.which("codex"),
    reason="Opt in to a local Codex app-server",
)
async def test_cli_wiki_no_shell(monkeypatch):
    monkeypatch.setenv("DREAMING_CODEX_SHELL_IMAGE", "must-not-be-used")
    data = library(1)
    store = await authorized_store(data)
    steps = [
        ("read_sources", {"doc_ids": [1]}),
        ("create_wiki", {"title": "Demo", "body": "Evidence [1]", "sources": [1]}),
    ]

    async def scripted(body):
        assert not {t["function"]["name"] for t in body["tools"]} & {
            "shell",
            "shell_command",
            "exec_command",
            "library_shell",
            "write_stdin",
        }
        if steps:
            name, args = steps.pop(0)
            call = {"id": f"call_{name}", "function": {"name": name, "arguments": json.dumps(args)}}
            message = {"tool_calls": [call]}
        else:
            message = {"content": "DONE"}
        return {
            "model": body["model"],
            "choices": [{"finish_reason": "stop", "message": message}],
            "usage": {"total_tokens": 3, "prompt_tokens": 2, "completion_tokens": 1},
        }

    cfg = ModelSettings(model="demo", completion=scripted)
    delta = await research(cfg, store, SCOPE, uuid4(), data)
    await store.commit_wiki(SCOPE, delta)
    assert store.wiki_pages(SCOPE)[0].citations[0].key == data["doc1"][0].chunk_id
