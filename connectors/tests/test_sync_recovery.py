"""Crash inside a real snapshot replacement, without any live connector."""

import json
import multiprocessing
import os
from contextlib import contextmanager
from unittest.mock import Mock

import pytest
from jarvis_connectors.core import Item, Store

SOURCE = "notion:work"
OTHER = "notion:personal"
INTERRUPTED = 86


def snapshot(version):
    rows = [Item(key, version, key, version) for key in ("a", "b")]
    return Mock(identity=lambda: "user", items=lambda limit, previous: rows)


def interrupted_write(root, table):
    class InterruptedStore(Store):
        @contextmanager
        def open(self):
            with super().open() as db:
                # Force dirty pages out of the cache before the abrupt exit.
                db.execute("PRAGMA cache_size=1")
                db.create_function("interrupt_writer", 0, lambda: os._exit(INTERRUPTED))
                assert table in ("records", "state")
                db.execute(f"""
                    CREATE TEMP TRIGGER interrupt AFTER INSERT ON {table}
                    BEGIN SELECT interrupt_writer(); END
                """)
                yield db

    InterruptedStore(root).sync(
        SOURCE, snapshot("x" * 65536), limit=7, options={"scope": "interrupted"}
    )


def check_saved(root, version, history):
    store = Store(root)
    rows = sorted((row["id"], row["body"]) for row in store.search(SOURCE))
    assert rows == [("a", version), ("b", version)]
    assert store.options(SOURCE) == {"scope": version}
    assert [row["body"] for row in store.search(OTHER)] == ["neighbor", "neighbor"]
    status = {row["source"]: row for row in store.status()}
    assert status[SOURCE]["last_error"] is None
    assert status[SOURCE]["total"] == 2
    assert status[SOURCE]["window"] == 20
    with store.open() as db:
        assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
        edits = db.execute(
            "SELECT id,stamp,payload FROM notion_edits WHERE source=?", (SOURCE,)
        )
        assert sorted(
            (key, stamp, json.loads(payload)["body"]) for key, stamp, payload in edits
        ) == sorted((key, stamp, stamp) for key in ("a", "b") for stamp in history)


@pytest.mark.parametrize(
    "table,reopen", [("records", True), ("state", True), ("state", False)]
)
def test_later_writer_crashes_while_previous_request_is_fetching(
    tmp_path, table, reopen
):
    store = Store(tmp_path)
    store.sync(OTHER, snapshot("neighbor"))
    store.sync(SOURCE, snapshot("base"), options={"scope": "base"})

    def delayed_items(limit, previous):
        # The newer request starts and dies while the old connection is open.
        child = multiprocessing.get_context("spawn").Process(
            target=interrupted_write, args=(tmp_path, table)
        )
        child.start()
        try:
            child.join(20)
            assert child.exitcode == INTERRUPTED
        finally:
            if child.is_alive():
                child.kill()
                child.join()
            child.close()
        if reopen:
            check_saved(tmp_path, "base", [])
        # Otherwise the original writer must handle recovery on its own.
        return snapshot("older").items(limit, previous)

    slow = Mock(identity=lambda: "user", items=delayed_items)
    store.sync(SOURCE, slow, options={"scope": "older"})
    check_saved(tmp_path, "older", ["base"])
    for history in (["base", "older"], ["base", "older", "new"]):
        Store(tmp_path).sync(SOURCE, snapshot("new"), options={"scope": "new"})
        check_saved(tmp_path, "new", history)
