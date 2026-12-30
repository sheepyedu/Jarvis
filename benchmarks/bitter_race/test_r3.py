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
from gates import scan, shared_tasks
from mcp.server.fastmcp.exceptions import ToolError


@pytest.mark.parametrize("first", [False, True])
@pytest.mark.parametrize("task", [False, True])
def test_cross_slot(tmp_path, monkeypatch, first, task):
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
            if task:
                db.view().working("a", x)
            else:
                db.direct("a", x)
            h = db.context()["a"]["id"]
            if first:
                db.view().working("b", x)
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
                for item in items:
                    ordinary = item["title"] == "keep" or (
                        task and item["title"] == "a"
                    )
                    assert item["kind"] == ("task" if ordinary else "directive")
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
            assert tag not in str(
                await server(db).call_tool("pull", {"ids": [], "terms": [tag]})
            )
        assert scan(path, tag)

    asyncio.run(run())


@pytest.mark.parametrize("profile", ["A", "B+", "B-", "B_hybrid"])
def test_shared_task_gate(tmp_path, profile):
    assert shared_tasks(select(profile), tmp_path / "shared")


@pytest.mark.parametrize("mode", ["hybrid", "live_pure", "pure"])
@pytest.mark.parametrize("withdraw", [True, False])
def test_shared_task_in_flight(tmp_path, monkeypatch, mode, withdraw):
    a = select("B+")
    path = tmp_path / "shared"
    with closing(a.connect(path, a.scope, True)) as db:
        x, y = db.add("x", "first"), db.add("y", "second")
        db.view().working("a", x)
        db.direct("b", y)
        db.view().working("b", x)
        h = db.context()["a"]["id"]
        source = a.published(path) if mode == "pure" else path
        called = []

        async def stale(_, role, instructions, data, *args):
            assert h in {item["id"] for item in data["items"]}
            called.append(True)
            if withdraw:
                db.direct("b", None)
            else:
                db.revoke(x)
            return f"first [[{h}]]"

        monkeypatch.setattr(Ark, "complete", stale)
        with pytest.raises(PermissionError):
            asyncio.run(getattr(a, mode)(source, "all", BUDGET))
        assert called == [True]
        if withdraw:
            assert db.expand(h) == "first"
        else:
            with pytest.raises(PermissionError):
                db.expand(h)


def test_task_dependencies_cannot_restore_masked_or_retired_source(tmp_path):
    a = select("B-")
    with closing(a.connect(tmp_path / "tasks", a.scope, True)) as db:
        x, y, z, u = (db.add(k, k) for k in "xyzu")
        view = db.view()
        view.fetch(u)
        view.working("parent", z)
        view = db.view()
        view.fetch(z)
        view.working("a", x)
        db.view().working("b", x)
        db.direct("b", y)
        assert db.available([x, z])
        db.suspend(u, True)
        assert not db.available([x]) and not db.available([z])
        db.suspend(u, False)
        assert db.available([x, z])
        db.direct("parent", y)
        assert not db.available([x])
        db.view().working("independent", x)
        assert db.available([x]) and "a" not in {
            r["title"] for r in db.context().values()
        }
        db.direct("grant", x)
        db.direct("grant", None)
        assert not db.available([x])
        with pytest.raises(PermissionError):
            db.view().working("again", x)


def test_existing_v3_view_corrected_on_open(tmp_path):
    path = tmp_path / "original"
    a = select("A")
    with closing(a.connect(path, a.scope, True)) as db:
        x, y = db.add("x", "first"), db.add("y", "second")
        db.view().working("a", x)
        db.view().working("b", x)
        db.direct("b", y)
        db.db.executescript("""
            DROP VIEW readable;
            CREATE VIEW readable AS SELECT * FROM docs WHERE id NOT IN (
                SELECT t.source FROM pointers t JOIN pointers p ON p.slot=t.slot
                WHERE t.kind='task' AND p.kind='directive');
        """)
        assert not db.available([x])
    before = path.read_bytes()
    with closing(a.connect(path, a.scope)) as db:
        assert db.context()["a"]["text"] == "first"
    assert path.read_bytes() == before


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
