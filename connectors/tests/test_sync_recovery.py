"""Crash inside a real snapshot replacement, without any live connector."""

import multiprocessing
import os
from contextlib import contextmanager
from unittest.mock import Mock

from jarvis_connectors.core import Item, Store

SOURCE = "notion:work"
OTHER = "notion:personal"
INTERRUPTED = 86


def snapshot(version):
    rows = [Item(key, version, key, version) for key in ("a", "b")]
    return Mock(identity=lambda: "user", items=lambda limit, previous: rows)


def interrupted_write(root):
    class InterruptedStore(Store):
        @contextmanager
        def open(self):
            with super().open() as db:
                # Exit between inserts, bypassing Python exception handlers,
                # context managers and SQLite's normal connection close.
                db.create_function("interrupt_writer", 0, lambda: os._exit(INTERRUPTED))
                db.execute("""
                    CREATE TEMP TRIGGER interrupt AFTER INSERT ON records
                    BEGIN SELECT interrupt_writer(); END
                """)
                yield db

    InterruptedStore(root).sync(SOURCE, snapshot("new"), options={"scope": "new"})


def check_saved(root, version):
    store = Store(root)
    rows = sorted((row["id"], row["body"]) for row in store.search(SOURCE))
    assert rows == [("a", version), ("b", version)]
    assert store.options(SOURCE) == {"scope": version}
    assert [row["body"] for row in store.search(OTHER)] == ["neighbor", "neighbor"]
    status = {row["source"]: row for row in store.status()}
    assert status[SOURCE]["last_error"] is None
    assert status[SOURCE]["total"] == 2
    with store.open() as db:
        assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)


def test_later_writer_crashes_while_previous_request_is_fetching(tmp_path):
    store = Store(tmp_path)
    store.sync(OTHER, snapshot("neighbor"))
    store.sync(SOURCE, snapshot("base"), options={"scope": "base"})

    def delayed_items(limit, previous):
        # Force this order without timing assumptions. The newer request starts
        # and dies before the older fetch can return to its caller.
        child = multiprocessing.get_context("spawn").Process(
            target=interrupted_write, args=(tmp_path,)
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
        check_saved(tmp_path, "base")
        return snapshot("older").items(limit, previous)

    slow = Mock(identity=lambda: "user", items=delayed_items)
    store.sync(SOURCE, slow, options={"scope": "older"})
    check_saved(tmp_path, "older")
    for _ in range(2):
        Store(tmp_path).sync(SOURCE, snapshot("new"), options={"scope": "new"})
        check_saved(tmp_path, "new")
