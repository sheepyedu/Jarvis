"""Offline Wiki tools, retrieval, revision checks and resumable large-library research."""

import json
from dataclasses import replace
from unittest.mock import AsyncMock
from uuid import uuid4

import pytest

from dreaming.agent import runtime
from dreaming.agent.notes import Notebook, Scope
from dreaming.agent.session import DreamingAgent
from dreaming.store import MemoryStore, StorageConflictError
from dreaming.wiki.explorer import LibrarySkill
from dreaming.wiki.fast import LibrarySearch
from dreaming.wiki.pipeline import research, working_copy
from tests.test_agent import SCOPE, SNAPSHOT, library, settings


def explorer(vault, fast, starting, *, store=None):
    return DreamingAgent(
        Notebook(SCOPE), library=LibrarySkill(SCOPE, vault, fast, starting, store=store)
    )


async def authorized_store(data, pages=()):
    store = MemoryStore()
    await store.set_library(SCOPE, [c for chunks in data.values() for c in chunks], pages)
    return store


async def test_read_receipts_and_budget():
    data = library()
    chunks = data["doc1"]
    chunks.append(
        replace(chunks[0], chunk_index=1, chunk_id=str(uuid4()), text="another part" * 20)
    )
    v = working_copy(uuid4(), data, [])
    fast = AsyncMock(return_value=[chunks[1]])
    agent = explorer(v, fast, [1])
    assert len(agent.specs) == 18
    assert all(".." not in doc.path for doc in v.docs.values())
    page = {"title": "test", "body": "a claim [1]", "sources": [1]}
    await agent.call("list_sources", {"contains": ""})
    await agent.call("read_sources", {"doc_ids": [1], "find": "not in text"})
    assert "error" in await agent.call("create_wiki", page)
    assert "error" in await agent.call("create_wiki", {**page, "sources": []})
    assert "error" in await agent.call("fast_search", {"query": "one", "project_id": "other"})
    assert not (await agent.call("fast_search", {"query": "one", "doc_ids": [999]}))["results"]
    fast.assert_not_awaited()
    hit = await agent.call("fast_search", {"query": "one", "doc_ids": [1], "k": 90})
    fast.assert_awaited_once_with("one", ["doc1"], 8)
    assert hit["results"][0]["start"] == len(chunks[0].text)
    assert (await agent.call("create_wiki", page))["saved"]
    assert v.pages[1].chunks == [chunks[1].chunk_id]
    agent.left = 700
    agent.observe_shell("x" * 2000)
    assert agent.left == 0
    assert "error" in await agent.call("read_sources", {"doc_ids": [2]})
    assert (await agent.call("update_wiki", {"page_id": 1, "version": 1, "title": "new"}))[
        "version"
    ] == 2
    agent.calls = 48
    with pytest.raises(RuntimeError, match="budget"):
        await agent.call("catalog", {})


def test_shell_requires_a_unique_excerpt_and_tracks_cross_chunk_reads():
    data = library()
    chunks = data["doc1"]
    chunks.append(replace(chunks[0], chunk_id=str(uuid4()), chunk_index=1, text="New clause"))
    v = working_copy(uuid4(), data, [])
    agent = explorer(v, None, [1, 2])
    agent.observe_shell(v.docs[1].path + "\nAn original document numbered")
    assert not agent.library.seen
    agent.observe_shell(chunks[0].text[-22:] + chunks[1].text)
    assert agent.library.seen == {c.chunk_id for c in chunks}


async def test_search_ranks_diverse_documents_and_rechecks_before_returning():
    data = library()
    a, b = data["doc1"][0], data["doc2"][0]
    sibling = replace(a, chunk_index=1, chunk_id=str(uuid4()), text="Another source")
    data["doc1"].append(sibling)
    store = await authorized_store(data)
    vault = working_copy(uuid4(), data)
    forged = replace(a, text="not in this snapshot")
    dense = AsyncMock(return_value=[forged, a, a, sibling, b])
    sparse = AsyncMock(return_value=["x", a.chunk_id, sibling.chunk_id, b.chunk_id])
    rerank = AsyncMock(return_value=[forged, b, b, "x"])
    fast = LibrarySearch(dense=dense, sparse=sparse, rerank=rerank)
    session = explorer(vault, fast, [1, 2], store=store)
    hit = await session.call("fast_search", {"query": "text"})
    assert [r["text"] for r in hit["results"]] == [b.text]
    assert rerank.await_args.args[1] == [a, b, sibling]
    assert session.library.seen == {b.chunk_id}
    assert not (await session.call("fast_search", {"query": "q", "doc_ids": [1]}))["results"]
    assert sparse.await_args.args[1] == ["doc1"]

    async def revoke(query, candidates, limit):
        await store.set_library(SCOPE, [])
        return candidates[:limit]

    session.library.fast = replace(fast, rerank=revoke)
    with pytest.raises(StorageConflictError):
        await session.call("fast_search", {"query": "q"})
    assert session.library.seen == {b.chunk_id}


def test_reject_inconsistent_library_and_mixed_scope():
    data = library(1)
    a = data["doc1"][0]
    for other in [
        a,
        replace(a, revision=2, chunk_index=1, chunk_id="other"),
        replace(a, document_id="elsewhere", chunk_id="other", chunk_index=1),
    ]:
        with pytest.raises(ValueError):
            working_copy(uuid4(), {"doc1": [a, other]})
    vault = working_copy(uuid4(), data)
    explorer(vault, None, [1])
    with pytest.raises(ValueError, match="scope"):
        LibrarySkill(Scope("p", "other"), vault, None, [1])


async def test_review_outputs_only_final_changes_and_stable_identifiers(monkeypatch):
    data = library()
    store = await authorized_store(data)

    async def create(cfg, agent, prompt, instructions):
        await agent.call("scan_sources", {})
        for n in (1, 2):
            assert (
                await agent.call(
                    "create_wiki", {"title": str(n), "body": f"预约{n}", "sources": [n]}
                )
            )["saved"]
        nav = {"title": "Contents", "body": "W2", "links": [2]}
        assert "error" in await agent.call("create_index", nav)
        hit = await agent.call("search_wiki", {"query": "预约", "doc_ids": [2]})
        assert hit["results"][0]["page_id"] == 2
        assert (await agent.call("create_index", nav))["saved"]

    monkeypatch.setattr(runtime, "research", create)
    initial = await research(settings(), store, SCOPE, uuid4(), data)
    existing = [c.page for c in initial.pages]
    assert all(c.expected == 0 and c.page.version == 1 for c in initial.pages)
    data["aaa"] = [
        replace(data["doc1"][0], document_id="aaa", input_id=uuid4(), chunk_id=str(uuid4()))
    ]
    store = await authorized_store(data, existing)

    async def revise(cfg, agent, prompt, instructions):
        vault = agent.library.vault
        assert vault.docs[1].id == "doc1" and vault.docs[3].id == "aaa"
        assert agent.library.starting == [3]
        merge = {
            "page_id": 1,
            "version": 1,
            "other_id": 2,
            "other_version": 1,
            "title": "Joint",
            "body": "[1] [2]",
        }
        assert "error" in await agent.call("merge_wiki", {**merge, "other_version": 3})
        assert (await agent.call("merge_wiki", merge))["retired"] == 2
        assert vault.pages[3].links == [1]
        assert "error" in await agent.call(
            "delete_wiki", {"page_id": 1, "version": 2, "reason": "orphan"}
        )
        await agent.call("update_wiki", {"page_id": 1, "version": 2, "title": "Edited"})

    monkeypatch.setattr(runtime, "research", revise)
    changes = await research(
        settings(), store, SCOPE, uuid4(), data, existing=existing, focus={"aaa"}
    )
    merged, retired, navigation = changes.pages
    assert retired.withdrawn and retired.page.links == navigation.page.links == (
        merged.page.wiki_id,
    )
    assert merged.page.version == 2 and merged.expected == 1 and merged.page.title == "Edited"
    assert len(merged.page.citations) == 2
    del data["doc2"]
    stale = working_copy(uuid4(), data, [merged.page, navigation.page])
    assert stale.pages[1].body == "" and not stale.pages[1].chunks


async def test_large_library_checkpoints_resume_without_reusing_receipts(monkeypatch):
    data = library(431)
    store = await authorized_store(data)
    task = uuid4()
    stages, covered, saved = [], [], []

    async def run(cfg, agent, prompt, instructions):
        assert "355000" in prompt and "48" in prompt and agent.calls == 0
        stages.append(agent.library.role)
        if "set_agenda" in agent.validators:
            await agent.call("read_sources", {"doc_ids": [431]})
            assert (
                await agent.call("save_note", {"text": "Extra detail", "evidence": ["doc:431"]})
            )["version"] == 1
            agenda = {
                "guidance": "Look for changes",
                "target_files": 231,
                "order": "size",
                "followups": ["inspect gaps"],
            }
            assert "error" in await agent.call("set_agenda", {**agenda, "followups": ["x"] * 7})
            assert (await agent.call("set_agenda", agenda))["contexts"] == 2
        elif agent.library.role == "coverage":
            assert (await agent.call("search_notes", {}))["total"] == 1
            assert "doc:431" not in agent.receipts
            covered.extend(agent.library.starting)
            i = agent.library.starting[0]
            await agent.call("read_sources", {"doc_ids": [i]})
            assert (
                await agent.call(
                    "create_wiki", {"title": str(i), "body": "Evidence", "sources": [i]}
                )
            )["saved"]
        else:
            assert len(agent.library.vault.pages) == 2

    async def save(state):
        saved.append(json.loads(json.dumps(state)))
        if len(saved) == 2:
            raise InterruptedError()

    monkeypatch.setattr(runtime, "research", run)
    with pytest.raises(InterruptedError):
        await research(settings(), store, SCOPE, task, data, save_checkpoint=save)
    assert not (await Notebook.load(store, SCOPE)).base
    with pytest.raises(StorageConflictError):
        await research(settings(), store, SCOPE, uuid4(), data, checkpoint=saved[-1])
    with pytest.raises(StorageConflictError):
        await research(settings(), store, SCOPE, task, data, focus=["doc1"], checkpoint=saved[-1])
    batch = await research(
        settings(), store, SCOPE, task, data, checkpoint=saved[-1], save_checkpoint=save
    )
    retry = await research(settings(), store, SCOPE, task, data, checkpoint=saved[-1])
    assert len(batch.pages) == 2 and len(batch.evidence) == 3
    assert retry.notebook.snapshot() == batch.notebook.snapshot()
    assert retry.pages == batch.pages and retry.coverage == batch.coverage
    assert stages == ["plan", "coverage", "coverage", "followup", "review"]
    assert sorted(covered) == list(range(1, 432))
    with pytest.raises(StorageConflictError):
        await research(
            settings(),
            store,
            SCOPE,
            task,
            data,
            existing=[batch.pages[0].page],
            checkpoint=saved[-1],
        )


async def test_mixed_research_stages_both_kinds_of_evidence(monkeypatch):
    data = library()
    store = await authorized_store(data)
    task = uuid4()
    states = []

    async def run(cfg, agent, prompt, instructions):
        assert not agent.allow_shell
        if agent.lead:
            await agent.call("read_trace", {})
            await agent.call("save_note", {"text": "Prior rule", "evidence": ["event:0"]})
            return
        assert "propose_context" not in agent.validators and "read_trace" in agent.validators
        (note,) = (await agent.call("search_notes", {}))["results"]
        await agent.call("read_sources", {"doc_ids": [1]})
        await agent.call(
            "save_note",
            {
                "note_id": note["note_id"],
                "version": 1,
                "keep": [0],
                "text": "Document detail",
                "evidence": ["doc:1"],
            },
        )
        await agent.call("create_wiki", {"title": "Page", "body": "Detail [1]", "sources": [1]})

    async def save(state):
        states.append(state)

    monkeypatch.setattr(runtime, "research", run)
    result = await research(
        settings(), store, SCOPE, task, data, snapshot=SNAPSHOT, save_checkpoint=save
    )
    (change,) = result.notebook.changes.values()
    assert {r.kind for r in change.note.sources} == {"chunk", "event"}
    assert len(change.earlier) == 1 and len(result.evidence) == 1
    assert not (await Notebook.load(store, SCOPE)).base
    with pytest.raises(StorageConflictError):
        await research(
            settings(),
            store,
            SCOPE,
            task,
            data,
            snapshot=replace(SNAPSHOT, revision=8),
            checkpoint=states[0],
        )

    await store.commit_wiki(SCOPE, result)
    assert store.wiki_pages(SCOPE) == (result.pages[0].page,)
    assert (await Notebook.load(store, SCOPE)).current(change.note.note_id) == change.note
    with pytest.raises(StorageConflictError):
        await store.commit_wiki(SCOPE, result)
    with pytest.raises(StorageConflictError):
        await research(
            settings(), store, SCOPE, task, data, snapshot=SNAPSHOT, checkpoint=states[0]
        )

    other = await authorized_store(data)
    await other.set_library(SCOPE, [])
    with pytest.raises(StorageConflictError):
        await other.commit_wiki(SCOPE, result)
    assert not other.wiki_pages(SCOPE) and not (await Notebook.load(other, SCOPE)).base
