"""Synthetic providers and independent connections to a shared snapshot cache."""

import json
import sys
from concurrent.futures import ThreadPoolExecutor
from threading import Event
from unittest.mock import DEFAULT, Mock

import pytest

from jarvis_connectors.core import Item, Store, reason
from jarvis_connectors.notion import Notion

SOURCE = "notion:default"


def snapshot(*rows, account="user"):
    return Mock(identity=Mock(return_value=account), items=Mock(return_value=rows))


def history(store):
    with store.open() as db:
        return [
            (stamp, json.loads(payload)["body"])
            for stamp, payload in db.execute(
                "SELECT stamp,payload FROM notion_edits WHERE source=? ORDER BY stamp",
                (SOURCE,),
            )
        ]


def test_notion_completed_retry_survives_edit(tmp_path, monkeypatch):
    monkeypatch.setattr("jarvis_connectors.notion.time.sleep", lambda _: None)
    store = Store(tmp_path)
    provider = Notion("test")

    def sync(stamp, body, partial=False, full=False):
        page = {
            "id": "page",
            "last_edited_time": stamp,
            "created_time": "0",
            "url": "local",
            "parent": {},
            "properties": {},
        }
        provider.request = Mock(
            side_effect=[
                {"id": "user"},
                {"results": [page]},
                {"markdown": body, "truncated": partial},
            ]
        )
        return store.sync(SOURCE, provider, full=full)

    assert sync("1", "A", partial=True)["partial"] == 1
    assert sync("1", "A-complete")["partial"] == 0
    assert next(store.search(SOURCE))["body"] == "A-complete"
    sync("2", "B")
    assert history(store) == [("1", "A-complete")]
    # A later full refresh can see a truncated copy of a known revision.
    sync("1", "A", partial=True, full=True)
    assert next(store.search(SOURCE))["body"] == "A-complete"
    sync("3", "C")
    assert history(store) == [("1", "A-complete"), ("2", "B")]


@pytest.mark.parametrize("private", [True, False])
def test_notion_prunes_hidden_or_missing_page(tmp_path, private):
    store = Store(tmp_path)
    for stamp in ("1", "2"):
        store.sync(SOURCE, snapshot(Item("page", stamp, "", "text")))
    assert history(store) == [("1", "text")]
    hidden = Item("page", "3", "", "", meta={"private": True})
    store.sync(SOURCE, snapshot(hidden) if private else snapshot())
    assert not history(store)
    assert len(list(store.search(SOURCE))) == int(private)


@pytest.mark.parametrize("pause_at", ["identity", "items", "failure"])
def test_late_response_preserves_new_snapshot(tmp_path, monkeypatch, pause_at):
    # Neither wall time nor a provider's edit timestamp orders sync requests.
    monkeypatch.setattr("jarvis_connectors.core.utc", lambda: "same second")
    first, second = Store(tmp_path), Store(tmp_path)
    old = snapshot(Item("page", "2", "", "A"))
    ready, resume = Event(), Event()

    def pause(*args):
        ready.set()
        assert resume.wait(10)
        if pause_at == "failure":
            raise RuntimeError("http_503")
        return DEFAULT

    if pause_at == "identity":
        old.identity.side_effect = pause
    else:
        old.items.side_effect = pause
    with ThreadPoolExecutor(max_workers=1) as pool:
        pending = pool.submit(first.sync, SOURCE, old, options={"scope": "old"})
        try:
            assert ready.wait(10)
            new = snapshot(Item("page", "1", "", "B"))
            second.sync(SOURCE, new, limit=1, full=True, options={"scope": "new"})
            assert next(second.search(SOURCE))["body"] == "B"
        finally:
            resume.set()
        error = "http_503" if pause_at == "failure" else "sync_superseded"
        with pytest.raises(RuntimeError, match=error) as exc:
            pending.result(timeout=10)
        assert reason(exc.value) == error
    assert next(second.search(SOURCE))["body"] == "B"
    assert second.status()[0]["last_error"] is None
    assert second.status()[0]["window"] == 1
    assert second.options(SOURCE) == {"scope": "new"}
    assert not history(second)


def test_in_order_responses_keep_both_revisions(tmp_path):
    first, second = Store(tmp_path), Store(tmp_path)
    ready, resume = Event(), Event()
    old = snapshot(Item("page", "1", "", "A"))
    new = snapshot(Item("page", "2", "", "B"))

    def pause_first(limit, previous):
        ready.set()
        assert resume.wait(10)
        return DEFAULT

    def finish_first(limit, previous):
        resume.set()
        pending.result(timeout=10)
        return DEFAULT

    old.items.side_effect = pause_first
    new.items.side_effect = finish_first
    with ThreadPoolExecutor(max_workers=1) as pool:
        pending = pool.submit(first.sync, SOURCE, old)
        assert ready.wait(10)
        second.sync(SOURCE, new)
    assert history(second) == [("1", "A")]
    assert next(second.search(SOURCE))["body"] == "B"


def test_cli_reports_superseded_sync(tmp_path, monkeypatch, capsys):
    from jarvis_connectors import cli

    def fetch(limit, previous):
        Store(tmp_path).sync(SOURCE, snapshot(Item("page", "2", "", "B")))
        return [Item("page", "1", "", "A")]

    old = snapshot()
    old.items.side_effect = fetch
    monkeypatch.setattr(cli, "connect", lambda *args: old)
    monkeypatch.setattr(cli, "Store", lambda: Store(tmp_path))
    monkeypatch.setattr(sys, "argv", ["jarvis-connect", "sync", "notion"])
    assert cli.main() == 1
    assert json.loads(capsys.readouterr().err) == {"error": "sync_superseded"}
    store = Store(tmp_path)
    assert store.status()[0]["last_error"] is None
    assert next(store.search(SOURCE))["body"] == "B"


def test_newer_write_failure_rolls_back_and_keeps_its_error(tmp_path):
    store = Store(tmp_path)
    store.sync(SOURCE, snapshot(Item("page", "1", "", "A")), options={"scope": "a"})

    def fetch(limit, previous):
        with pytest.raises(TypeError):
            Store(tmp_path).sync(SOURCE, snapshot(), options={"invalid": object()})
        return []

    old = snapshot()
    old.items.side_effect = fetch
    with pytest.raises(RuntimeError, match="sync_superseded"):
        store.sync(SOURCE, old)
    assert store.status()[0]["last_error"] == "TypeError"
    assert next(store.search(SOURCE))["body"] == "A"
    assert store.options(SOURCE) == {"scope": "a"}
    assert not history(store)
    store.sync(SOURCE, snapshot(Item("page", "2", "", "B")))
    assert store.status()[0]["last_error"] is None
    assert history(store) == [("1", "A")]


def test_purge_invalidates_inflight_sync(tmp_path):
    store = Store(tmp_path)
    old = snapshot()

    def fetch(limit, previous):
        Store(tmp_path).purge(SOURCE)
        return [Item("page", "1", "", "old")]

    old.items.side_effect = fetch
    with pytest.raises(RuntimeError, match="sync_superseded"):
        store.sync(SOURCE, old)
    assert not store.status() and not list(store.search(SOURCE))
    store.sync(SOURCE, snapshot(account="other"))


def test_rebind_does_not_reuse_another_accounts_cache(tmp_path, monkeypatch):
    first, second = Store(tmp_path), Store(tmp_path)
    first.sync(SOURCE, snapshot(Item("page", "1", "", "old")))
    check_account = first.check_account

    def rebind(name, identity):
        account = check_account(name, identity)
        second.purge(name)
        second.sync(name, snapshot(Item("page", "1", "", "new"), account="other"))
        return account

    monkeypatch.setattr(first, "check_account", rebind)
    old = snapshot()
    with pytest.raises(RuntimeError, match="sync_superseded"):
        first.sync(SOURCE, old)
    old.items.assert_called_once_with(20, {})
    assert next(second.search(SOURCE))["body"] == "new"
    assert second.status()[0]["last_error"] is None


def test_other_profile_does_not_invalidate_sync(tmp_path):
    store = Store(tmp_path)
    old = snapshot()

    def fetch(limit, previous):
        other = snapshot(Item("page", "1", "", "other"), account="other")
        Store(tmp_path).sync("notion:other", other)
        return [Item("page", "1", "", "default")]

    old.items.side_effect = fetch
    store.sync(SOURCE, old)
    assert next(store.search(SOURCE))["body"] == "default"
    assert next(store.search("notion:other"))["body"] == "other"


def test_same_stamp_full_and_overlapping_truncation(tmp_path):
    first, second = Store(tmp_path), Store(tmp_path)
    short = Item("p", "1", "", "cut", meta={"partial": True})
    complete = Item("p", "1", "", "complete")
    first.sync(SOURCE, snapshot(short))
    ready, release = Event(), Event()

    def paused(limit, previous):
        ready.set()
        assert release.wait(10)
        return [complete]

    def finish_second(limit, previous):
        assert previous["p"].meta["partial"]
        release.set()
        pending.result(timeout=10)
        return [short]

    a, b = snapshot(), snapshot()
    a.items.side_effect = paused
    b.items.side_effect = finish_second
    with ThreadPoolExecutor(max_workers=1) as pool:
        pending = pool.submit(first.sync, SOURCE, a)
        assert ready.wait(10)
        assert second.sync(SOURCE, b)["partial"] == 0
    assert next(first.search(SOURCE))["body"] == "complete"
    assert first.sync(SOURCE, snapshot(short), full=True)["partial"] == 0
    assert next(first.search(SOURCE))["body"] == "complete"
    first.sync(SOURCE, snapshot(Item("p", "2", "", "later", meta={"partial": True})))
    assert next(first.search(SOURCE))["body"] == "later"
    assert history(first) == [("1", "complete")]


@pytest.mark.parametrize("flag", ["private", "unknown_blocks"])
def test_not_recovering_hidden_content_from_same_stamp(tmp_path, flag):
    store = Store(tmp_path)
    store.sync(SOURCE, snapshot(Item("p", "1", "", "secret")))
    redacted = Item("p", "1", "", "", meta={"partial": True, flag: True})
    store.sync(SOURCE, snapshot(redacted), full=True)
    assert not history(store)
    assert not list(store.search(SOURCE, keyword="secret"))
    store.sync(SOURCE, snapshot(Item("p", "1", "", "cut", meta={"partial": True})))
    assert not list(store.search(SOURCE, keyword="secret"))
    assert not history(store)

def test_notion_scope_change_does_not_revive_full_text(tmp_path):
    store = Store(tmp_path)
    store.sync(SOURCE, snapshot(Item("p", "1", "", "old")), options={"scope": "before"})
    limited = snapshot(Item("p", "1", "", "cut", meta={"partial": True}))
    store.sync(SOURCE, limited, options={"scope": "after"})
    limited.items.assert_called_once_with(20, {})
    store.sync(SOURCE, limited)
    assert next(store.search(SOURCE))["body"] == "cut"
    assert history(store) == [("1", "cut")]
