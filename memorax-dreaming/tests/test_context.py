"""Foreground integration tests using only the in-process store and synthetic L1 data."""

import asyncio
from dataclasses import replace
from unittest.mock import AsyncMock, call
from uuid import uuid4

import pytest

from dreaming.agent.bridge import pack
from dreaming.agent.harness import TaskHarness
from dreaming.agent.knowledge import Learning
from dreaming.agent.notes import Note, Notebook, Reference, Scope
from dreaming.agent.task import TaskSnapshot, TraceEvent
from dreaming.context.directives import index_user_event
from dreaming.context.search import MemorySearch, RawHit
from dreaming.store import MemoryStore
from dreaming.wiki.evidence import EvidenceChunk
from dreaming.wiki.explorer import LibrarySkill
from dreaming.wiki.pipeline import WikiPage, working_copy

SCOPE = Scope("project", "user")
TASK = TaskSnapshot(
    SCOPE,
    "report",
    1,
    (
        TraceEvent("user", "以后周报用表格"),
        TraceEvent("tool", "合同五月交付，验收周期另计"),
        TraceEvent("user", "以后周报只写三条要点"),
    ),
)
HIT = RawHit("doc", "合同交付日期改为六月", "1", "raw")
QUERY = "合同交付"


@pytest.fixture
async def store():
    db = MemoryStore()
    book = Notebook(SCOPE)
    source = (TASK.event_ref(1),)
    book.stage(Note("date", 1, "合同交付在五月", source))
    book.stage(Note("check", 1, "合同交付不等于验收", source))
    async with db.transaction() as tx:
        await book.persist(tx)
        await tx.write_learning(SCOPE, Learning("contract", 1, "skill", "合同交付检查清单", source))
        await tx.write_learning(
            SCOPE, Learning("layout", 1, "preference", "周报用表格", (TASK.event_ref(0),))
        )
        await index_user_event(tx, TASK, "layout", 2, 10)
    return db


async def test_four_layers_prioritize_user_corrections_and_preserve_distinct_claims(store):
    search = MemorySearch(SCOPE, AsyncMock(return_value=[HIT, replace(HIT, key="duplicate")]))
    host = TaskHarness(None, store)
    ctx = host.context(TASK, search=search)
    packet = await ctx.build_context(QUERY)
    rows = packet["items"]
    assert packet["untrusted"] and packet["cross_check"] and not packet["degraded"]
    assert {row["layer"] for row in rows} == {"L1", "L2", "L3", "L4"}
    assert [row["id"] for row in rows if row["kind"] == "raw"] == [HIT.key]
    assert {row["id"] for row in rows if row["kind"] == "note"} == {"date", "check"}
    assert rows[0]["kind"] == "explicit" and "表格" not in pack(packet)
    for row in rows:
        original = await ctx.read_evidence(row["evidence"][0])
        assert original["text"] in {HIT.text, TASK.events[1].text, TASK.events[2].text}
    with pytest.raises(ValueError):
        ctx.working.update("layout", TASK.events[1].text, 1, kind="task")
    ctx.working.update("layout", "三条要点", 2, kind="task")
    assert (await ctx.build_context(QUERY))["items"][0]["text"] == "三条要点"
    with pytest.raises(ValueError, match="scope"):
        host.context(TASK, search=MemorySearch(Scope("project", "other"), search.retrieve))


async def test_cursor_paginates_all_candidates_and_rechecks_visibility(store):
    retrieve = AsyncMock(return_value=[HIT])
    ctx = TaskHarness(None, store).context(TASK, search=MemorySearch(SCOPE, retrieve))
    expected = (await ctx.build_context(QUERY))["items"]
    page = await ctx.build_context(QUERY, budget=620)
    first = page["next_cursor"]
    seen = []
    while True:
        assert page["items"] and len(pack(page)) <= 620
        assert page["coverage"] == {
            "available": len(expected),
            "included": len(page["items"]),
            "partial": sum(bool(row.get("truncated")) for row in page["items"]),
        }
        seen.extend(row["id"] for row in page["items"])
        assert len(seen) <= len(expected)
        if not page["next_cursor"]:
            break
        page = await ctx.build_context(cursor=page["next_cursor"], budget=620)
    assert first and seen == [row["id"] for row in expected]
    for options in ({"query": "changed"}, {"limit": 2}):
        with pytest.raises(ValueError, match="cursor"):
            await ctx.build_context(cursor=first, **options)
    retrieve.return_value = []
    with pytest.raises(ValueError, match="cursor"):
        await ctx.build_context(cursor=first)


@pytest.mark.parametrize("prefix", ["", "x " * 2400])
async def test_clipped_raw_reopens_without_gaps_and_rejects_changed_body(prefix):
    text = prefix + "needle " + '"中\\\n' * 2400
    retrieve = AsyncMock(return_value=[replace(HIT, text=text)])
    ctx = TaskHarness(None, MemoryStore()).context(TASK, search=MemorySearch(SCOPE, retrieve))
    packet = await ctx.build_context("needle", budget=1100, count=lambda s: len(s.encode()))
    assert len(pack(packet).encode()) <= 1100 and packet["coverage"]["partial"] == 1
    (item,) = [r for r in packet["items"] if r["kind"] == "raw"]
    assert item["expand_via"] == "read_evidence" and item["truncated"]
    assert item["text"] == text[item["offset"] : item["offset"] + len(item["text"])]
    handle = item["evidence"][0]
    offset = item["next_offset"]
    assert offset == (0 if prefix else len(item["text"]))
    complete = item["text"] if offset else ""
    while offset is not None:
        page = await ctx.read_evidence(handle, offset)
        assert page["offset"] == len(complete) and page["text"]
        complete += page["text"]
        offset = page["next_offset"]
    assert complete == text
    assert all(args == call(SCOPE, "needle", 10) for args in retrieve.await_args_list)
    retrieve.return_value = [replace(HIT, text="changed")]
    with pytest.raises(ValueError, match="unavailable"):
        await ctx.read_evidence(handle)


async def test_late_wiki_match_can_expand_and_loses_access_after_revocation():
    store = MemoryStore()
    body = "期限以交付清单为准。" * 800 + "交付期限为七天"
    chunk = EvidenceChunk("c1", "doc", uuid4(), 1, 0, "合同", "七天", ((0, 2),))
    ref = Reference("chunk", chunk.chunk_id, str(chunk.revision))
    page = WikiPage(SCOPE, uuid4(), 3, 1, "合同", body, "source", (("doc", 1),), (), (ref,))
    await store.set_library(SCOPE, [chunk], [page])
    vault = working_copy(uuid4(), {"doc": [chunk]}, [page], scope=SCOPE)
    library = LibrarySkill(SCOPE, vault, None, [1], store=store)
    ctx = TaskHarness(None, store).context(TASK, library=library)
    packet = await ctx.build_context("交付期限", budget=1100)
    (item,) = [r for r in packet["items"] if r["kind"] == "wiki"]
    assert "交付期限" in item["text"] and item["next_offset"] == 0
    assert item["expand_via"] == "read_knowledge"
    args = item["layer"], item["id"], item["version"]
    first = await ctx.read_knowledge(*args)
    second = await ctx.read_knowledge(*args, first["next_offset"])
    assert first["text"] + second["text"] == body
    handle = item["evidence"][0]
    assert (await ctx.read_evidence(handle))["text"] == chunk.text
    await store.set_library(SCOPE, [], [page])
    with pytest.raises(ValueError, match="unavailable"):
        await ctx.read_knowledge(*args)
    with pytest.raises(ValueError, match="unavailable"):
        await ctx.read_evidence(handle)


async def test_progressive_preserves_prefix_promotes_new_sources_and_pages_near_duplicates():
    # The deeper search has a different order. Keep each handle bound to its own request.
    base = [RawHit(str(i), f"条款 {i}", "1", "raw") for i in range(12)]
    stem = "合同生效后首周交付初稿，收到客户书面验收意见后两周交付终稿。附件"
    base[0] = replace(base[0], text=stem + "甲")
    similar = RawHit("near", stem + "乙", "1", "raw")
    fresh = RawHit("fresh", "另见验收细则", "1", "raw")
    retrieve = AsyncMock(
        side_effect=lambda scope, query, k: base if k == 12 else [similar, fresh, *base]
    )
    ctx = TaskHarness(None, MemoryStore()).context(
        replace(TASK, events=()), search=MemorySearch(SCOPE, retrieve), deadline_ms=1000
    )
    page = await ctx.build_context(QUERY, progressive=True, limit=13, budget=16000)
    assert retrieve.await_args_list == [call(SCOPE, QUERY, 12), call(SCOPE, QUERY, 36)]
    assert [item["id"] for item in page["items"]] == [hit.key for hit in base] + ["fresh"]
    for item, k in ((page["items"][0], 12), (page["items"][-1], 36)):
        assert (await ctx.read_evidence(item["evidence"][0]))["text"] == item["text"]
        retrieve.assert_awaited_with(SCOPE, QUERY, k)
    rest = await ctx.build_context(cursor=page["next_cursor"])
    assert [item["id"] for item in rest["items"]] == ["near"] and not rest["next_cursor"]


async def test_unavailable_directives_mask_old_defaults_and_slow_search_is_cancelled(
    store, monkeypatch
):
    cancelled = asyncio.Event()

    async def slow(*args):
        try:
            await asyncio.Future()
        finally:
            cancelled.set()

    monkeypatch.setattr(
        store, "load_directives", AsyncMock(side_effect=RuntimeError("private detail"))
    )
    ctx = TaskHarness(None, store).context(TASK, search=MemorySearch(SCOPE, slow), deadline_ms=100)
    packet = await asyncio.wait_for(ctx.build_context(QUERY), 2)
    await asyncio.wait_for(cancelled.wait(), 1)
    assert packet["degraded"] == ["directives", "raw"]
    assert "private detail" not in pack(packet) and "表格" not in pack(packet)
    assert {r["kind"] for r in packet["items"]} >= {"skill", "note"}


async def test_advancing_task_invalidates_in_flight_results(store):
    started, release = asyncio.Event(), asyncio.Event()

    async def slow(*args):
        started.set()
        await release.wait()
        return [HIT]

    host = TaskHarness(None, store)
    ctx = host.context(TASK, search=MemorySearch(SCOPE, slow))
    pending = asyncio.create_task(ctx.build_context(QUERY))
    await asyncio.wait_for(started.wait(), 1)
    host.context(replace(TASK, events=(*TASK.events, TraceEvent("tool", "new"))))
    release.set()
    with pytest.raises(ValueError, match="Rebind"):
        await pending
    await host.close()


async def test_opt_in_mcp_exposes_scoped_tools_and_rechecks_skill_version(store):
    mcp = pytest.importorskip("mcp.shared.memory")
    from dreaming.agent.mcp import create_server

    ctx = TaskHarness(None, store).context(TASK)
    server = create_server(ctx.memory, context=ctx)
    async with mcp.create_connected_server_and_client_session(server) as client:
        tools = {tool.name: tool for tool in (await client.list_tools()).tools}
        assert "search_raw" not in tools  # No raw search capability was granted.
        assert "progressive" in tools["build_context"].inputSchema["properties"]
        assert all("user_id" not in t.inputSchema["properties"] for t in tools.values())
        response = await client.call_tool("list_knowledge", {"query": QUERY})
        (skill,) = [
            row for row in response.structuredContent["items"] if row.get("kind") == "skill"
        ]
        args = {"layer": skill["layer"], "key": skill["id"], "version": skill["version"]}
        assert not (await client.call_tool("read_knowledge", args)).isError
        async with store.transaction() as tx:
            await tx.write_learning(SCOPE, Learning("contract", 2, "skill", None, ()))
        assert (await client.call_tool("read_knowledge", args)).isError
