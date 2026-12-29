"""Public R2 safety regression probes. No credentials or corpus required."""

import asyncio
import secrets

import pytest
from dreamlite import select
from dreamlite.engine import server
from dreamlite.store import Store, pack


def test_tainted_task_and_noninteger(tmp_path):
    path = tmp_path / "live"
    db = Store(path, ("user", "one"), True)
    marker = secrets.token_hex(16)
    s, u = db.add(marker, marker), db.add("safe", "untouched")
    for bad in (str(s), float(s), True, None, [], b"1"):
        with pytest.raises((PermissionError, ValueError, TypeError)):
            db.revoke(bad)
        assert db.view().fetch(s)["text"] == marker
    v = db.view()
    v.working(v.fetch(s)["text"], u)
    db.view().working("unrelated", u)
    db.revoke(s)
    db.close()
    for p in tmp_path.glob("live*"):
        assert marker.encode() not in p.read_bytes()
    db = Store(path, ("user", "one"))
    assert marker not in pack(db.context()) and "untouched" in pack(db.context())
    db.close()


def test_title_collision_and_foreign_row(tmp_path):
    a = Store(tmp_path / "one", ("user", "one"), True)
    b = Store(tmp_path / "two", ("user", "two"), True)
    b.add("public", "green")
    for name in ("red", "blue"):
        view = a.view()
        h = view.fetch(a.add(name, name))["id"]
        view.publish(name, 0, name, [h], title="identical")
    assert len(a.context()) == 2
    with pytest.raises((PermissionError, TypeError, ValueError)):
        b.view().visible(a.active()[0])
    a.close()
    b.close()


def test_one_context(tmp_path):
    async def check():
        track = select("B+")
        path = tmp_path / "project"
        db = Store(path, track.scope, True)
        s = db.add("rule", "use navy")
        db.direct("style", s)
        assert [i["text"] for i in track.published(path)] == ["use navy"]
        v = db.view()
        v.working("task", db.add("job", "make report"))
        v.working("style", db.add("bad", "not this"))
        h = db.context()["style"]["id"]
        expected = list(db.context().values())
        assert expected == track.published(path)
        assert "not this" not in pack(expected)
        assert "make report" in pack(expected)
        mcp = server(db)
        packet = await mcp.call_tool("context", {})
        assert "use navy" in str(packet) and "make report" in str(packet)
        db.direct("style", None)
        with pytest.raises(PermissionError):
            db.expand(h)
        assert "use navy" not in pack(track.published(path))
        db.close()

    asyncio.run(check())


def test_revoke_scan_without_lookup(tmp_path):
    from dreamlite.catalog import search
    from gates import scan

    path = tmp_path / "db"
    db = Store(path, ("p", "q"), True)
    tag = secrets.token_hex(16)
    n = db.add(tag, tag)
    u = db.add("safe", "kept")
    view = db.view()
    view.working(view.fetch(n)["text"], u)
    db.view().working("ok", u)
    assert search(db, [tag])
    db.revoke(n)
    db.close()
    assert scan(path, tag)
    db = Store(path, ("p", "q"))
    assert tag not in pack(db.context()) and "kept" in pack(db.context())
    assert not search(db, [tag])
    db.close()


def test_search_late_and_repeat(tmp_path):
    from dreamlite.catalog import search

    db = Store(tmp_path / "one", ("a", "b"), True)
    for i in range(25):
        db.add("title", f"ordinary {i}")
    n = db.add(
        "title",
        "ordinary" + "x" * 2200 + "ordinary rare" + "y" * 1600 + "ordinary rare again",
    )
    matches = search(db, ["ordinary", "rare", "again"])
    assert matches[0][0] == n and matches[0][1] > 3000
    assert sum(k == n for k, _ in matches) >= 2
    db.close()


def test_bounded_directory_and_budget(tmp_path):
    from dreamlite.catalog import catalogue
    from dreamlite.writer import Exhausted, Meter

    db = Store(tmp_path / "one", ("a", "b"), True)
    ids = db.import_all((i, "entry", "sample" * 30 + str(i)) for i in range(1, 5102))
    rows, *_ = catalogue(db, ids, 145000)
    assert len(pack(rows)) <= 145000 and len(rows) > 1000
    meter = Meter({"reads": 100, "calls": 2}, db.view().check)
    meter.debit("plan", "a" * 45)
    with pytest.raises(Exhausted):
        meter.debit("plan", "b" * 56)
    meter.debit("plan", "c" * 50)
    with pytest.raises(Exhausted):
        meter.debit("plan", "d")
    assert meter.left == 5 and meter.calls == 0
    db.close()


def test_no_snapshot_replay_while_reading(tmp_path, monkeypatch):
    from adapter import BUDGET
    from dreamlite.ark import Ark

    async def run():
        track = select("B+")
        path = tmp_path / "project"
        db = Store(path, track.scope, True)
        n = db.add("pref", "navy")
        db.direct("layout", n)

        async def stale(*args, **kwargs):
            db.direct("layout", None)
            return "navy [[M1]]"

        monkeypatch.setattr(Ark, "complete", stale)
        with pytest.raises(PermissionError):
            await track.live_pure(path, "color", BUDGET)
        db.direct("layout", n)
        with pytest.raises(PermissionError):
            await track.hybrid(path, "color", BUDGET)
        db.close()

    asyncio.run(run())


def test_column_mapping():
    from dreamlite.writer import render

    body = "[one] A1=First\tB1=Second\n[one] A2=x\tB2=y\n[two] A1=Other\tB1=Next\n[two] A2=a\tB2=b"
    output = render(body, 0, len(body))
    assert output["columns"][1][1] == ["B2", "Next", "b"]
    assert output["lines"] == 4 and output["first_line"] == 1
