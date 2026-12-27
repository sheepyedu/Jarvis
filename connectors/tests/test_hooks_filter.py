"""Synthetic fixtures and a loopback gateway only. Never open a live Jarvis profile."""

import json
import sqlite3
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from uuid import uuid4

import pytest
from test_browser import CHROME
from test_browser import setup as browser_data  # noqa: F401
from test_codex import source as codex_data  # noqa: F401
from test_feishu import Fake
from test_github import Mock
from test_just_press_record import dirs as audio_data  # noqa: F401
from test_just_press_record import line, renderer
from test_local_agents import write_claude, write_orca
from test_messages import sample as messages_data  # noqa: F401
from test_whatsapp import client as whatsapp_data  # noqa: F401
from test_x import record

from jarvis_connectors import filter_gate as gate
from jarvis_connectors import hooks
from jarvis_connectors import just_press_record as audio
from jarvis_connectors.core import Item, Store, reason
from jarvis_connectors.feishu import FeishuConnector
from jarvis_connectors.github import GitHubConnector
from jarvis_connectors.local_agents import LocalAgents
from jarvis_connectors.x import XConnector

ROWS = [
    {"id": "a", "rev": 1, "body": "你好"},
    {"id": "b", "rev": 2, "body": "NEVER-PERSIST"},
]


def configure(root, **changes):
    folder = root / "filter"
    folder.mkdir(exist_ok=True, mode=0o700)
    settings = {
        "enabled": True,
        "host": "127.0.0.1",
        "port": 47890,
        "policy_version": "p1",
        "enabled_sources": ["gmail"],
        "timeout_seconds": 2,
        "fail_closed": True,
        "max_batch_records": 256,
        "max_batch_bytes": 1048576,
    }
    settings.update(changes)
    (folder / "config-v1.json").write_text(json.dumps(settings))
    token = folder / "internal.token"
    token.write_text("test-only\n")
    token.chmod(0o600)


def reply(headers, body, decide=lambda row: True):
    rows = [json.loads(raw) for raw in body.splitlines()]
    mask = "".join("1" if decide(r) else "0" for r in rows)
    return {
        "X-Policy": headers["X-Policy"],
        "X-Keep": mask,
        "X-Batch": uuid4().hex,
    }, gate.encode([row for row, bit in zip(rows, mask) if bit == "1"])


@pytest.fixture
def gateway(tmp_path):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"]))
            rows = [json.loads(raw) for raw in body.splitlines()]
            assert self.client_address[0] == "127.0.0.1"
            assert self.path == "/internal/filter/submit"
            assert self.headers["Authorization"] == "Bearer test-only"
            assert self.headers["Content-Type"] == "application/x-ndjson; charset=utf-8"
            assert self.headers["X-Scope"] and self.headers["X-Policy"]
            assert int(self.headers["X-Count"]) == len(rows)
            assert body == gate.encode(rows)
            assert all(
                set(row) == {"id", "rev", "payload", "source", "record_type"}
                and row["source"] == self.headers["X-Source"]
                for row in rows
            )
            server.calls.append(rows)
            headers, content = reply(self.headers, body, server.decide)
            if server.reject_type == rows[0]["record_type"]:
                content = b""
            if server.delay:
                time.sleep(server.delay)
            try:
                self.send_response(server.status)
                for k, v in headers.items():
                    self.send_header(k, v)
                self.send_header("Content-Length", str(len(content)))
                self.end_headers()
                self.wfile.write(content)
            except (BrokenPipeError, ConnectionResetError):
                pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.calls = []
        server.decide = lambda row: True
        server.reject_type = None
        server.status = 200
        server.delay = 0
        server.configure = lambda source, **opts: configure(
            tmp_path, enabled_sources=[source], port=server.server_port, **opts
        )
        thread = threading.Thread(
            target=server.serve_forever, args=(0.01,), daemon=True
        )
        thread.start()
        try:
            yield server
        finally:
            server.shutdown()
            thread.join()


def scalar(path, sql):
    with closing(sqlite3.connect(path)) as db:
        return db.execute(sql).fetchone()[0]


def test_disabled_identity_and_no_artifacts(tmp_path):
    assert gate.apply_filter(tmp_path, "gmail", ROWS)[0] is ROWS
    configure(tmp_path, enabled=False)
    assert gate.apply_filter(tmp_path, "gmail", ROWS)[0] is ROWS
    configure(tmp_path, enabled_sources=["x"])
    assert gate.apply_filter(tmp_path, "gmail", ROWS)[0] is ROWS
    assert not list(tmp_path.rglob("*.sqlite3"))


def test_registry_snapshots_and_lifecycle(tmp_path):
    local = hooks.HookRegistry()
    seen = []

    def add(i):
        def handler(**kwargs):
            seen.append(i)

        return local.register("dream.before_pass", handler)

    with ThreadPoolExecutor(8) as pool:
        remove = list(pool.map(add, range(100)))
        local.emit("dream.before_pass")
        list(pool.map(lambda unsubscribe: unsubscribe(), remove))
    assert sorted(seen) == list(range(100))
    assert not local.active("dream.before_pass")
    assert {
        "dream.after_commit",
        "work.before_dispatch",
        "work.after_result",
    } <= local.names
    unsubscribe = hooks.registry.register(
        "connector.before_store", lambda rows, **kw: [dict(rows[0], body="masked")]
    )
    try:
        kept, dropped = gate.apply_filter(tmp_path, "gmail", ROWS)
        assert kept == [dict(ROWS[0], body="masked")] and dropped == {"b"}
    finally:
        unsubscribe()


def test_pending_and_post_commit(tmp_path):
    store = Store(tmp_path / "connectors")
    seen = []

    def notify(**kwargs):
        seen.append((kwargs, len(list(store.search()))))

    def block(rows, **kwargs):
        raise hooks.FilterPendingError()

    remove = hooks.registry.register("connector.after_sync", notify)
    unblock = hooks.registry.register("connector.before_store", block)
    try:
        with pytest.raises(hooks.FilterPendingError):
            store.sync("gmail:test", Provider())
        assert not seen and not list(store.search())
        unblock()
        store.sync("gmail:test", Provider())
        assert seen == [({"source": "gmail", "records": 1}, 1)]
    finally:
        unblock()
        remove()


@pytest.mark.parametrize(
    "mask,body",
    [
        ("10", b""),
        ("10", gate.encode(ROWS[:1])[:-1]),
        ("11", gate.encode(ROWS[:1])),
        ("10", gate.encode(ROWS[1:])),
        ("11", gate.encode(ROWS[::-1])),
        ("11", gate.encode(ROWS[:1] * 2)),
        ("1", gate.encode(ROWS[:1])),
        ("12", gate.encode(ROWS[:1])),
        ("10", gate.encode([dict(ROWS[0], rev=True)])),
        ("10", b'{"id":"a","id":"a"}\n'),
        ("00", b"\n"),
        ("10", b"\xff\n"),
        ("10", gate.encode([dict(ROWS[0], body="changed")])),
    ],
)
def test_exact_subset(mask, body):
    headers = {"X-Policy": "p1", "X-Keep": mask, "X-Batch": "ticket"}
    with pytest.raises(ValueError):
        gate.FilterContractValidator.validate(ROWS, "p1", headers, body)


def test_explicit_drop_and_wrong_policy():
    headers = {"X-Policy": "p1", "X-Keep": "00", "X-Batch": "ticket"}
    assert gate.FilterContractValidator.validate(ROWS, "p1", headers, b"") == (
        "ticket",
        "00",
    )
    with pytest.raises(ValueError):
        gate.FilterContractValidator.validate(ROWS, "p2", headers, b"")


def test_cache_scope_hash_policy_and_receipts(tmp_path, gateway):
    gateway.configure("gmail")
    gateway.decide = lambda r: r["id"] == "a"
    for _ in range(2):
        kept, dropped = gate.apply_filter(tmp_path, "gmail", ROWS)
        assert kept == ROWS[:1] and dropped == {"b"}
    assert len(gateway.calls) == 1
    edited = [dict(ROWS[0], body="edited"), ROWS[1]]
    gate.apply_filter(tmp_path, "gmail", edited)
    assert [r["id"] for r in gateway.calls[-1]] == ["a"]
    gate.apply_filter(tmp_path, "gmail", edited, scope="other")
    gateway.configure("gmail", policy_version="p2")
    gate.apply_filter(tmp_path, "gmail", edited)
    assert list(map(len, gateway.calls)) == [2, 1, 2, 2]
    path = tmp_path / "filter/decisions-v1.sqlite3"
    assert path.stat().st_mode & 0o777 == 0o600
    assert scalar(path, "SELECT count(*) FROM receipts") == 4
    assert scalar(path, "SELECT min(length(content_hash)) FROM decisions") == 64
    assert (
        b"NEVER-PERSIST" not in path.read_bytes() and b"edited" not in path.read_bytes()
    )


def test_batch_limits_and_inprocess_transport(tmp_path):
    configure(tmp_path, max_batch_records=1000, max_batch_bytes=3000000)
    (tmp_path / "filter/internal.token").unlink()
    sizes = []

    def transport(headers, body):
        sizes.append((int(headers["X-Count"]), len(body)))
        return reply(headers, body)

    rows = [{"id": str(i), "body": "hello"} for i in range(527)]
    assert gate.apply_filter(tmp_path, "gmail", rows, transport=transport)[0] == rows
    assert [count for count, size in sizes] == [256, 256, 15]
    configure(tmp_path, max_batch_bytes=250, policy_version="p2")
    sizes.clear()
    gate.apply_filter(tmp_path, "gmail", rows[:10], transport=transport)
    assert len(sizes) > 1 and all(size <= 250 for _, size in sizes)
    with pytest.raises(RuntimeError, match="filter_rejected"):
        gate.apply_filter(
            tmp_path, "gmail", [{"id": "huge", "body": "x" * 500}], transport=transport
        )


def test_replay_and_policy_fence(tmp_path):
    configure(tmp_path)

    def replay(headers, body):
        result, data = reply(headers, body)
        result["X-Batch"] = "fixed"
        return result, data

    gate.apply_filter(tmp_path, "gmail", ROWS[:1], transport=replay)
    with pytest.raises(RuntimeError, match="filter_rejected"):
        gate.apply_filter(tmp_path, "gmail", ROWS[1:], transport=replay)

    def change(headers, body):
        configure(tmp_path, policy_version="p2")
        return reply(headers, body)

    with pytest.raises(RuntimeError, match="filter_unavailable"):
        gate.apply_filter(tmp_path, "gmail", ROWS[1:], transport=change)


class Provider:
    rev = "1"
    text = "NEVER-PERSIST"
    partial = False

    def identity(self):
        return "user"

    def items(self, limit, previous):
        yield Item("item", self.rev, "title", self.text, meta={"partial": self.partial})


def test_notion_withdrawal(tmp_path, gateway):
    gateway.configure("notion")
    store = Store(tmp_path / "Accounts/account-notion-2/connectors")
    provider = Provider()
    store.sync("notion:default", provider)
    provider.rev = "2"
    store.sync("notion:default", provider)
    assert scalar(store.path, "SELECT count(*) FROM notion_edits") == 1
    provider.text = "withdraw"
    gateway.decide = lambda r: False
    assert store.sync("notion:default", provider)["records"] == 0
    assert not list(store.search())
    assert scalar(store.path, "SELECT count(*) FROM notion_edits") == 0


def test_partial_notion_cannot_restore_unapproved_full_body(tmp_path, gateway):
    store = Store(tmp_path / "connectors")
    provider = Provider()
    store.sync("notion:a", provider)
    gateway.configure("notion")
    gateway.decide = lambda r: r["payload"]["body"] == "safe"
    provider.text, provider.partial = "safe", True
    assert store.sync("notion:a", provider)["records"] == 0
    assert scalar(store.path, "SELECT count(*) FROM notion_edits") == 0


@pytest.mark.parametrize(
    "failure", [409, 422, 503, 504, "timeout", "down", "host", "token"]
)
def test_store_fail_closed(tmp_path, gateway, failure):
    gateway.configure("gmail", timeout_seconds=0.1)
    if failure == "timeout":
        gateway.delay = 0.4
    elif failure == "down":
        gateway.shutdown()
        gateway.server_close()
    elif failure == "host":
        gateway.configure("gmail", host="192.0.2.1")
    elif failure == "token":
        (tmp_path / "filter/internal.token").unlink()
    else:
        gateway.status = failure
    store = Store(tmp_path / "connectors")
    with pytest.raises(RuntimeError, match="filter_(unavailable|rejected)") as exc:
        store.sync("gmail:default", Provider())
    assert reason(exc.value) in ("filter_rejected", "filter_unavailable")
    assert not list(store.search()) and store.status()[0]["last_ok"] is None
    assert b"NEVER-PERSIST" not in store.path.read_bytes()


@pytest.mark.parametrize(
    "source",
    [
        "messages",
        "whatsapp",
        "browser",
        "github",
        "feishu",
        "x",
        "codex",
        "local_agents",
        "just-press-record",
    ],
)
def test_sync_failure_retry_cache_and_withdrawal(source, tmp_path, gateway, request):
    gateway.configure(source)
    table, checkpoint = "events", None
    if source in ("messages", "whatsapp"):
        c = request.getfixturevalue(source + "_data")
        c.bind(all_chats=True)
        path, sync = c.db, c.sync
    elif source == "browser":
        c, _, _ = request.getfixturevalue("browser_data")
        c.bind([CHROME])
        path, table, sync = c.db, "visits", c.sync
        checkpoint = "SELECT count(last_ok) FROM progress"
    elif source == "github":
        c = GitHubConnector(tmp_path / source, Mock())
        c.bind(include=["owner/private"])
        path, sync = c.db, c.sync
        checkpoint = "SELECT count(last_ok) FROM repos"
    elif source == "feishu":
        c = FeishuConnector(tmp_path / source, Fake())
        c.bind(all_chats=True)
        path, table = c.db, "messages"

        def sync():
            return c.sync(full=True)

        checkpoint = "SELECT count(*) FROM audits"
    elif source == "x":
        c = XConnector(tmp_path / source)
        c.bind("alice", ["post"])
        path = c.db

        def sync():
            return c.accept("alice", "post", [record()])

        checkpoint = "SELECT count(*) FROM observations"
    elif source == "codex":
        c = request.getfixturevalue("codex_data")
        path, table, sync = c.dbpath, "threads", c.sync
        checkpoint = "SELECT count(*) FROM runs"
    elif source == "local_agents":
        write_claude(tmp_path)
        write_orca(tmp_path)
        c = LocalAgents(tmp_path / source, tmp_path)
        path, table, sync = c.path, "refs", c.sync
        checkpoint = "SELECT count(*) FROM checked"
    else:
        home, _ = request.getfixturevalue("audio_data")
        path, table = home / "events.sqlite3", "lines"

        def sync():
            return audio.sync(
                home,
                renderer([], 60),
                lambda *args: ("dialogue", [line(1, "private-line")]),
            )

        checkpoint = "SELECT count(*) FROM chunks"

    gateway.status = 503
    with pytest.raises(RuntimeError, match="filter_unavailable"):
        sync()
    assert scalar(path, f"SELECT count(*) FROM {table}") == 0
    if checkpoint:
        assert scalar(path, checkpoint) == 0
    if source in ("messages", "whatsapp"):
        assert not json.loads(c.state.read_text()).get("last_ok")
    gateway.status = 200
    sync()
    assert scalar(path, f"SELECT count(*) FROM {table}") > 0
    count = len(gateway.calls)
    sync()
    assert len(gateway.calls) == count
    if source == "feishu":
        assert scalar(path, "SELECT count(*) FROM quotes") == 1
        assert scalar(path, "SELECT count(*) FROM messages WHERE id='reply'") == 1
    if source == "just-press-record":
        report = next((home / "transcripts").glob("*.md"))
        assert "private-line" in report.read_text()
    gateway.configure(source, policy_version="p2")
    gateway.decide = lambda r: False
    sync()
    assert scalar(path, f"SELECT count(*) FROM {table}") == 0
    if source == "feishu":
        assert scalar(path, "SELECT count(*) FROM quotes") == 0
    if source in ("local_agents", "codex"):
        assert scalar(path, "SELECT count(*) FROM links") == 0
    if source == "codex":
        assert scalar(path, "SELECT count(*) FROM files") == 0
    if source == "just-press-record":
        assert "private-line" not in report.read_text()


def test_forward_rejection_rolls_back_threads_and_checkpoints(tmp_path, gateway):
    gateway.configure("feishu")
    gateway.reject_type = "quote"
    c = FeishuConnector(tmp_path / "feishu", Fake())
    c.bind(all_chats=True)
    with pytest.raises(RuntimeError, match="filter_rejected"):
        c.sync(full=True)
    for table in ("messages", "quotes", "checked", "audits"):
        assert scalar(c.db, f"SELECT count(*) FROM {table}") == 0
    assert scalar(c.db, "SELECT sum(synced) FROM chats") == 0


def test_individual_agent_scope_and_rejected_alias(tmp_path, gateway):
    write_claude(tmp_path)
    write_orca(tmp_path)
    c = LocalAgents(tmp_path / "local_agents", tmp_path)
    c.sync()
    gateway.configure("orca")
    gateway.decide = lambda r: False
    c.sync()
    assert {r["source"] for batch in gateway.calls for r in batch} == {"orca"}
    assert scalar(c.path, "SELECT count(*) FROM refs WHERE kind='claude'") == 1
    assert scalar(c.path, "SELECT count(*) FROM refs WHERE kind='orca'") == 0
    assert scalar(c.path, "SELECT count(*) FROM links WHERE label='orca'") == 0


def test_codex_rejected_thread_cannot_leave_file_links(request, gateway):
    connector = request.getfixturevalue("codex_data")
    connector.sync()
    gateway.configure("codex")
    gateway.decide = lambda r: r["record_type"] != "thread"
    connector.sync()
    for table in ("threads", "files", "links"):
        assert scalar(connector.dbpath, f"SELECT count(*) FROM {table}") == 0


def test_notion_history_before_enabling_and_changed_policy(tmp_path, gateway):
    store = Store(tmp_path / "connectors")
    provider = Provider()
    store.sync("notion:a", provider)
    provider.rev = "2"
    store.sync("notion:a", provider)
    provider.rev, provider.text = "3", "approved revision"
    gateway.configure("notion")
    gateway.decide = lambda row: row["payload"]["body"] == "approved revision"
    assert store.sync("notion:a", provider)["records"] == 1
    assert scalar(store.path, "SELECT count(*) FROM notion_edits") == 0
    assert b"NEVER-PERSIST" not in store.path.read_bytes()


def test_x_does_not_preserve_rejected_full_version(tmp_path, gateway):
    c = XConnector(tmp_path / "x")
    c.bind("alice", ["post"])
    c.accept("alice", "post", [dict(record(), text="old version", partial=False)])
    gateway.configure("x")
    gateway.decide = lambda row: row["payload"]["body"] == "brief"
    c.accept("alice", "post", [dict(record(), text="brief")])
    assert scalar(c.db, "SELECT body FROM events") == "brief"


def test_batch_failure_preserves_old_state(tmp_path, gateway):
    store = Store(tmp_path / "connectors")
    store.sync("gmail:default", Provider(), options={"initial": True})
    previous = store.status()[0]["last_ok"]
    gateway.configure("gmail", max_batch_records=1)

    class Batch(Provider):
        def items(self, limit, previous):
            yield Item("next", "1", "safe", "first")
            yield Item("more", "2", "safe", "second")

    def fail_later(row):
        if row["id"] == "more":
            gateway.status = 504
        return True

    gateway.decide = fail_later
    with pytest.raises(RuntimeError, match="filter_unavailable"):
        store.sync("gmail:default", Batch(), options={"later": True})
    assert [r["id"] for r in store.search()] == ["item"]
    assert store.status()[0]["last_ok"] == previous
    assert store.options("gmail:default") == {"initial": True}


def test_hook_can_transform_memory_stage(request):
    c = request.getfixturevalue("messages_data")
    c.bind(all_chats=True)

    def redact(rows, **kwargs):
        return [(*r[:10], "masked", *r[11:]) for r in rows]

    remove = hooks.registry.register("connector.before_store", redact)
    try:
        c.sync()
    finally:
        remove()
    assert scalar(c.db, "SELECT count(*) FROM events WHERE body!='masked'") == 0
    assert scalar(c.db, "SELECT count(*) FROM events WHERE body='masked'") > 0


def test_rejected_line_never_reaches_markdown_or_queue(request, gateway):
    home, _ = request.getfixturevalue("audio_data")
    gateway.configure("just-press-record")
    gateway.decide = lambda row: row["payload"]["body"] == "allowed"
    audio.sync(
        home,
        renderer([], 60),
        lambda *args: ("dialogue", [line(1, "blocked"), line(5, "allowed")]),
    )
    report = next((home / "transcripts").glob("*.md"))
    assert "blocked" not in report.read_text() and "allowed" in report.read_text()
    path = home / "events.sqlite3"
    assert b"blocked" not in path.read_bytes()
    assert scalar(path, "SELECT count(*) FROM memory_queue") == 0


def test_fail_open_outage_cannot_reverse_explicit_denial(tmp_path):
    configure(tmp_path, fail_closed=False, max_batch_records=1)

    def transport(headers, body):
        if json.loads(body)["id"] == "a":
            return reply(headers, body, lambda row: False)
        raise TimeoutError

    assert gate.apply_filter(tmp_path, "gmail", ROWS, transport=transport) == (
        ROWS[1:],
        {"a"},
    )


def test_stale_response_does_not_leave_a_receipt(tmp_path):
    configure(tmp_path)

    def transport(headers, body):
        configure(tmp_path, policy_version="p2")
        return reply(headers, body)

    with pytest.raises(RuntimeError, match="filter_unavailable"):
        gate.apply_filter(tmp_path, "gmail", ROWS, transport=transport)
    path = tmp_path / "filter/decisions-v1.sqlite3"
    assert scalar(path, "SELECT count(*) FROM receipts") == 0
    assert scalar(path, "SELECT count(*) FROM decisions") == 0


def test_nested_duplicate_key_rejected_before_caching(tmp_path):
    configure(tmp_path)

    def transport(headers, body):
        result, data = reply(headers, body)
        return result, data.replace(b'"payload":{', b'"payload":{"id":"a",')

    with pytest.raises(RuntimeError, match="filter_rejected"):
        gate.apply_filter(tmp_path, "gmail", ROWS[:1], transport=transport)
    assert (
        scalar(
            tmp_path / "filter/decisions-v1.sqlite3", "SELECT count(*) FROM receipts"
        )
        == 0
    )
