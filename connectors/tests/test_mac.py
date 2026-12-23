import sqlite3
from datetime import datetime

import pytest

from jarvis_connectors.core import Store
from jarvis_connectors.mac import (
    EPOCH,
    CalendarSource,
    UsageSource,
    bounds,
    local,
    normalize,
    segments,
)
from jarvis_connectors.mac.commands import parser, run


def event(start, end):
    return {
        "start": start,
        "end": end,
        "instance": start,
        "modified": 1234,
        "calendar": "unit",
        "name": "Work",
        "id": "recurring",
        "location": "room",
        "title": "meeting",
        "all_day": False,
        "timezone": "Asia/Shanghai",
        "status": 1,
        "recurring": True,
    }


def sample(start, end, *events):
    return CalendarSource(
        start, end, fetch=lambda *_: {"authorization": "full", "events": events}
    )


def test_occurrence_boundary_dedup():
    rows = list(
        sample(
            20,
            100,
            event(5, 20),
            event(10, 30),
            event(10, 30),
            event(40, 60),
            event(100, 120),
            event(20, 20),
        ).items(10, {})
    )
    assert len(rows) == len({r.id for r in rows}) == 3
    assert all(r.meta["scheduled"] for r in rows)
    with pytest.raises(RuntimeError, match="narrow_window"):
        list(sample(20, 100, event(25, 35), event(50, 60)).items(1, {}))


def test_denied_does_not_drop_snapshot(tmp_path):
    store = Store(tmp_path)
    store.sync(
        "calendar:test", sample(0, 100, event(10, 20)), options={"include": ["a"]}
    )
    with pytest.raises(RuntimeError, match="calendar_denied"):
        store.sync(
            "calendar:test",
            CalendarSource(0, 100, fetch=lambda *_: {"authorization": "denied"}),
            options={"include": ["*"]},
        )
    assert store.options("calendar:test") == {"include": ["a"]}
    assert next(store.search())["title"] == "meeting"
    store.purge("calendar:test")
    assert not store.options("calendar:test")


def test_exclusion_split_overlap():
    rows = [("a", "A", 0, 25), ("b", "B", 20, 30), ("c", "C", 30, 65)]
    assert list(normalize(rows, [(10, 12), (11, 18), (33, 50)], 3, 60, {"B"})) == [
        ("a", "A", 3, 10),
        ("a", "A", 18, 25),
        ("c", "C", 30, 33),
        ("c", "C", 50, 60),
    ]
    assert not list(normalize(rows, [(0, 100)], 0, 70, set()))


def test_day_and_empty():
    start = datetime(2026, 12, 18, 23, 59).timestamp()
    assert [y - x for _, x, y in segments(start, start + 180)] == [60, 120]
    with pytest.raises(RuntimeError, match="invalid_range"):
        bounds("usage", "2026-12-20", "2026-12-21", start)


def test_usage_private_db(tmp_path):
    path = tmp_path / "test.db"
    db = sqlite3.connect(path)
    dt = datetime(2026, 12, 18, 10).timestamp()
    a = dt - EPOCH
    db.execute(
        "CREATE TABLE ZOBJECT(ZUUID,ZVALUESTRING,ZSTREAMNAME,ZSOURCE,ZSTARTDATE,ZENDDATE,ZVALUEINTEGER)"
    )
    db.executemany(
        "INSERT INTO ZOBJECT VALUES(?,?,?,?,?,?,?)",
        [
            ("a", "app.a", "/app/usage", None, a, a + 10, None),
            ("b", "app.b", "/app/usage", None, a + 10, a + 45, None),
            ("z", "app.z", "/app/usage", 1, a + 45, a + 90, None),
            ("x", "hidden", "/app/webUsage", None, a + 90, a + 120, None),
            ("d", None, "/display/isBacklit", None, a + 15, a + 20, 0),
        ],
    )
    db.commit()
    db.close()
    raw = path.read_bytes()
    src = UsageSource(dt, dt + 120, path=path)
    assert src.probe()["available"] == 2
    store = Store(tmp_path)
    for _ in range(2):
        assert store.sync("usage:default", src, 100)["records"] == 3
    summary = run(
        "usage",
        parser("usage").parse_args(
            ["summary", "--start", local(dt + 5), "--end", local(dt + 21)]
        ),
        store,
    )
    assert summary["apps"] == {"app.a": 5, "app.b": 6}
    assert summary["total_seconds"] == sum(summary["daily_seconds"].values()) == 11
    assert path.read_bytes() == raw
    assert (
        len(list(UsageSource(dt, dt + 120, exclude=["app.b"], path=path).items(10, {})))
        == 1
    )


def test_selection_and_now(monkeypatch, tmp_path):
    store = Store(tmp_path)
    store.sync("usage:default", sample(0, 100), options={"exclude": ["hidden"]})
    monkeypatch.setattr(
        "jarvis_connectors.mac.commands.foreground",
        lambda: {"bundle_id": "hidden", "sampled_at": "now"},
    )
    assert run("usage", parser("usage").parse_args(["now"]), store) == {
        "excluded": True,
        "sampled_at": "now",
    }
    with pytest.raises(RuntimeError, match="ambiguous_selection"):
        run(
            "calendar",
            parser("calendar").parse_args(
                ["sync", "--include", "*", "--include", "abc"]
            ),
            store,
        )
