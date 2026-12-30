"""Synthetic public checks. Private benchmark documents are not required."""

import asyncio
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest
from dreamlite import select
from dreamlite.ark import MODEL, Ark
from dreamlite.astra import ALLOWED, check
from dreamlite.catalog import fit
from dreamlite.engine import Reader, allocate, server
from dreamlite.store import Store, pack
from lifecycle import guards
from protocol import deterministic, needles, package, verdict
from score import counters


def test_independent_cap_and_strict_validation():
    raw = {
        "fact": 47,
        "reasoning": 21,
        "support": 15,
        "why": "test",
        "fatal": "reversal",
    }
    row = verdict(pack(raw))
    assert row["uncapped"] == 0.83 and row["capped"] == 0.25
    assert verdict(pack(dict(raw, fatal="none")))["capped"] == 0.83
    for key, bad in (("fatal", "missing"), ("support", 21), ("fact", True)):
        with pytest.raises(ValueError):
            verdict(pack({**raw, key: bad}))
    assert deterministic("only [[8472]]", {"atoms": ["8472"]}) == 0


def test_citations_require_exact_id_and_coverage():
    exam = SimpleNamespace(
        text=lambda n: "hello",
        gold=lambda r: (1, 0, 5),
        bank=[{"question": "q", "rubric": "r", "evidence": [None]}],
        validate=lambda s: "hello",
        needles=[{"evidence": None, "atoms": ["one"]}],
    )
    item = {"id": "M19", "text": "one", "spans": [[1, 0, 3], [1, 3, 5]]}
    assert needles(exam, [item]) == [True]
    assert needles(exam, [dict(item, spans=[[1, 0, 3], [1, 4, 5]])]) == [False]
    row = {"answer": "[[M19]][[M1]][[other]]", "shown": [item]}
    packet = package(exam, 0, row)
    assert packet["gold"] == {"1@0:5": "hello"}
    trace = packet["citation_audit"]
    assert not trace["grounded"] and trace["unique"] == trace["unknown"] == 1
    r = Reader(None, [item])
    assert r.valid("[[M19]]") and not r.valid("[[M1]]") and not r.valid("[[M19]][[")


def test_normalized_usage():
    assert (
        counters([{"uncached": 3, "cached": 4, "output": 1, "reasoning": 1}] * 2)[
            "output"
        ]
        == 2
    )


@pytest.mark.parametrize("track", ["A", "B+", "B-"])
def test_persistent_safety(track, tmp_path):
    assert all(guards(select(track), tmp_path).values())


def test_revoke_large_history_collisions_and_cross_connection(tmp_path):
    path = tmp_path / "db"
    s = ("x", "y")
    a = Store(path, s, True)
    b = Store(path, s)
    token = "provenance-canary"
    doc = a.add(token, token * 4000)
    v = a.view()
    ref = v.fetch(doc)["id"]
    for i in range(4):
        v.publish(token, i, token * 2000, [ref])
    b.revoke(doc)
    with pytest.raises(PermissionError):
        v.publish(token, 4, token, [ref])
    assert not a.history(token)
    a.close()
    b.close()
    assert not any(token.encode() in p.read_bytes() for p in tmp_path.iterdir())


def test_mcp_session_expires_on_revoke(tmp_path):
    async def test():
        store = Store(tmp_path / "db", ("one", "tenant"), True)
        n = store.add("A", "first")
        v = store.view()
        v.publish("slot", 0, "result", [v.fetch(n)["id"]])
        mcp = server(store)
        assert {t.name for t in await mcp.list_tools()} == {"context", "pull"}
        assert "first" in str(await mcp.call_tool("pull", {"ids": ["M1"], "terms": []}))
        store.revoke(n)
        from mcp.server.fastmcp.exceptions import ToolError

        with pytest.raises(ToolError):
            await mcp.call_tool("context", {})
        store.close()

    asyncio.run(test())


def test_fair_shares_and_detached_budget():
    assert allocate({1: 10, 2: 100, 3: 100}, 90) == {1: 10, 2: 40, 3: 40}
    memory = [
        {"title": "x", "id": "M1", "text": "a" * 40000},
        {"title": "a", "id": "M2", "text": "visible"},
    ]
    chosen = fit(memory, "visible", 24000)
    assert len(pack(chosen)) <= 24000 and chosen == memory[1:]


def test_isolation_and_no_judge_imports():
    assert (
        not {"dynamicToolCall", "commandExecution", "webSearch", "mcpToolCall"}
        & ALLOWED
    )
    for settings in (
        {"otel": {"exporter": "trace"}},
        {"profile": "profile"},
        {"openai_base_url": "http://localhost"},
    ):
        with pytest.raises((PermissionError, ValueError)):
            check(settings)
    import subprocess

    code = 'import run,sys; assert not any(m.startswith(("dreamlite","dreaming","jarvis_connectors")) for m in sys.modules)'
    subprocess.run(
        [sys.executable, "-c", code], cwd=Path(__file__).resolve().parent, check=True
    )


def test_tool_history_integrity_and_recovery(monkeypatch):
    import httpx

    monkeypatch.setenv("ARK_API_KEY", "fixture")
    calls = []

    class Reply:
        status_code = 200

        def __init__(self, message, finish):
            self.message, self.finish = message, finish

        def json(self):
            return {
                "model": MODEL,
                "choices": [{"message": self.message, "finish_reason": self.finish}],
                "usage": {
                    "prompt_tokens": 40,
                    "prompt_tokens_details": {"cached_tokens": 20},
                    "completion_tokens": 9,
                },
            }

    tool = {
        "role": "assistant",
        "content": None,
        "reasoning_content": "fixture-round-1",
        "tool_calls": [{"id": "a", "function": {"name": "probe", "arguments": "{}"}}],
    }

    async def post(client, url, headers, json):
        calls.append(json["max_tokens"])
        if len(calls) == 1:
            return Reply(tool, "tool_calls")
        if len(calls) == 4:
            assert len(json["messages"]) == 2 and "tools" not in json
            return Reply({"content": "next"}, "stop")
        assert json["messages"][2] == tool
        assert json["messages"][3]["tool_call_id"] == "a"
        return Reply({"content": "ok"}, "length" if len(calls) == 2 else "stop")

    monkeypatch.setattr(httpx.AsyncClient, "post", post)

    async def run():
        client = Ark([], True)
        assert (
            await client.complete("read", "p", {}, [{}], lambda n, a: {"result": 1}, 2)
            == "ok"
        )
        assert calls[2] == 2 * calls[1] and counters(client.events)["truncated"] == 1
        assert await client.complete("read", "p", {}) == "next"
        assert "fixture-round" not in str(client.events)

    asyncio.run(run())
