"""R3 public tests for priority, revocation and actual answer inputs."""

import asyncio
import hashlib
import json
import secrets
from contextlib import closing

import pytest
from adapter import BUDGET
from dreamlite import select
from dreamlite.ark import Ark
from dreamlite.catalog import sample_text
from dreamlite.engine import server
from dreamlite.store import pack
from gates import scan
from mcp.server.fastmcp.exceptions import ToolError


@pytest.mark.parametrize("first", [False, True])
def test_cross_slot(tmp_path, monkeypatch, first):
    async def replay(_, role, instructions, data, *args):
        return " ".join(m["text"] + "[[" + m["id"] + "]]" for m in data["items"])

    monkeypatch.setattr(Ark, "complete", replay)

    async def run():
        path = tmp_path / "authority"
        adapter = select("B+")
        with closing(adapter.connect(path, adapter.scope, True)) as db:
            tag = secrets.token_hex(20)
            x, y = db.add("a", tag), db.add("b", "second")
            db.view().working("keep", db.add("ok", "third"))
            if first:
                db.view().working("b", x)
            db.direct("a", x)
            h = db.context()["a"]["id"]
            db.direct("b", y)
            b = db.context()["b"]["id"]
            if not first:
                db.view().working("b", x)

            async def check(expected):
                mcp = server(db)
                packet = await mcp.call_tool("context", {})
                exported = adapter.published(path)
                items = list(json.loads(packet[0].text).values())
                assert items == list(db.context().values()) == exported
                assert {m["title"]: m["text"] for m in items} == expected
                assert all(
                    m["kind"] == "directive" for m in items if m["title"] != "keep"
                )
                for fn, source in [
                    (adapter.live_pure, path),
                    (adapter.pure, exported),
                    (adapter.hybrid, path),
                ]:
                    result = await fn(source, "all", BUDGET)
                    assert result["shown"] == items
                    assert all(t in result["answer"] for t in expected.values())
                with pytest.raises(PermissionError):
                    await adapter.pure(exported.copy(), "all", BUDGET)
                return mcp, exported

            mcp, snapshot = await check({"a": tag, "b": "second", "keep": "third"})
            assert db.expand(h) == tag
            db.direct("b", None)
            with pytest.raises(ToolError):
                await mcp.call_tool("context", {})
            with pytest.raises(PermissionError):
                await adapter.pure(snapshot, "all", BUDGET)
            with pytest.raises(PermissionError):
                db.expand(b)
            assert db.expand(h) == tag
            assert db.view().fetch(x)["text"] == tag
            mcp, snapshot = await check({"a": tag, "keep": "third"})
            db.revoke(x)
            with pytest.raises(ToolError):
                await mcp.call_tool("pull", {"ids": [h], "terms": []})
            with pytest.raises(PermissionError):
                db.expand(h)
            with pytest.raises(PermissionError):
                await adapter.pure(snapshot, "all", BUDGET)
            await check({"keep": "third"})
            assert not db.available([x, y])
        assert scan(path, tag)

    asyncio.run(run())


def test_clean_hashed_task(tmp_path):
    path = tmp_path / "guard"
    a = select("B+")
    with closing(a.connect(path, a.scope, True)) as db:
        secret = secrets.token_hex(10)
        x, y = db.add(secret, secret), db.add("neutral", "retained")
        v = db.view()
        v.working(v.fetch(x)["text"], y)
        slot = db.key(secret)
        db.revoke(x)
        assert db.view().fetch(y)["text"] == "retained"
    for term in (secret, hashlib.sha256(secret.encode()).hexdigest(), slot):
        assert scan(path, term)


def test_shared_directive_and_masked_task(tmp_path):
    a = select("B+")
    with closing(a.connect(tmp_path / "db", a.scope, True)) as db:
        x, y = db.add("one", "first"), db.add("two", "masked")
        db.view().working("b", y)
        for slot in ("a", "b"):
            db.direct(slot, x)
        assert not db.available([y])
        h = db.context()["a"]["id"]
        db.direct("b", None)
        assert db.expand(h) == "first" and not db.available([y])
        db.suspend(x, True)
        db.suspend(x, False)
        with pytest.raises(PermissionError):
            db.expand(h)
        assert "first" in pack(db.context()) and "masked" not in pack(db.context())


def test_short_multisheet():
    text = "[alpha] A1=Name\tB1=Unit\n[beta] A1=Stem\tB1=Count"
    assert "Name" in sample_text(text, 200) and "Stem" in sample_text(text, 200)
    assert "Name" in sample_text(text, 15)
