"""All fixtures are invented. No desktop login, live employee data or network."""

from __future__ import annotations

import datetime as dt
import importlib.util
import os
import sqlite3
from pathlib import Path
from types import SimpleNamespace

import pytest

from jarvis_connectors import wecom
from jarvis_connectors.hooks import FilterUnavailableError
from jarvis_connectors.jarvis.pack import copy_wecom

NOW = dt.datetime(2026, 12, 27, 11, 30)
EVENT = "2026-12-23 10:20:00"
BASE = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location(
    "wecom_worker", BASE / "macOS/Resources/JarvisID/connector_sources.py"
)
worker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(worker)


class Stub:
    def __init__(self, pages, account="sample"):
        self.pages, self.account, self.calls = iter(pages), account, []

    def call(self, method, payload=None):
        self.calls.append((method, dict(payload or {})))
        if method == wecom.AUTH:
            return self.account
        return next(self.pages)


def test_all_categories_with_realistic_envelopes():
    meeting = {
        "meeting_id": "meet",
        "sub_meeting_id": "occurrence-1",
        "subject": "Design review",
        "begin_time": EVENT,
        "end_time": EVENT,
        "timezone": {"timezone_id": "Asia/Shanghai"},
    }
    todo = {
        "todo_id": "task",
        "title": "Confirm time",
        "update_time": EVENT,
        "status": "finished",
        "deadline": {"type": "date", "value": "2026-12-30"},
        "description": "Read brief",
    }
    doc = {
        "docid": "doc",
        "doc_name": "Plan",
        "modify_time": EVENT,
        "url": "https://doc.weixin.qq.com/doc/test?token=sample#private",
    }
    source = Stub(
        [
            {"user": {"userid": "authorized-person"}},
            {"items": [todo], "has_more": True, "next_cursor": "2"},
            {"items": [todo, {**todo, "todo_id": "task-2"}], "has_more": False},
            {"schedule_list": [dict(meeting, schedule_id="meeting")]},
            {
                "created_meetings": [meeting],
                "attended_meetings": [
                    meeting,
                    dict(meeting, sub_meeting_id="occurrence-2"),
                ],
            },
            {
                "sessions": [
                    {
                        "chat_id": "chat",
                        "chat_name": "Example bot",
                        "last_msg_time": EVENT,
                        "text": "NO_TEXT",
                    }
                ]
            },
            {"docs": [doc]},
        ]
    )
    rows, account = wecom.collect(
        source, "todo,calendar,meeting,sessions,docs", now=NOW
    )
    assert len(rows) == 7 and account == "sample"
    assert len({r[0] for r in rows}) == 7
    assert all(r[2] is None for r in rows)
    assert source.calls[3][1]["cursor"] == "2"
    assert source.calls[2][1]["status_filter"] == ["proceed", "finished"]
    assert source.calls[4][1] == {
        "begin_time": "2026-12-06 00:00:00",
        "end_time": "2027-01-03 23:59:59",
    }
    assert source.calls[-2][1]["visitor_userids"] == ["authorized-person"]
    assert rows[2][1] == int(
        dt.datetime.fromisoformat(EVENT + "+08:00").timestamp() * 1000
    )
    assert all("NO_TEXT" not in str(r) and "token=" not in str(r) for r in rows)
    assert "已完成" in rows[0][4] and "2026-12-30" in rows[0][4]
    assert "https://doc.weixin.qq.com/doc/test" in rows[-1][4]
    assert "无消息正文" in rows[-2][4]
    assert wecom._doc_link("https://attacker.test/x") == ""
    assert wecom._doc_link("https://doc.weixin.qq.com@other.invalid/a") == ""
    assert wecom._doc_link("file:///tmp/demo") == ""
    assert (
        wecom.collect(Stub([{"items": [todo]}]), "todo", now=NOW)[0][0][0] == rows[0][0]
    )


def test_recurring_calendar_instances_and_stable_single_event_keys():
    first = {
        "schedule_id": "series",
        "begin_time": EVENT,
        "repeat_rule": {"is_repeat": True, "repeat_type": "daily"},
    }
    second = dict(first, begin_time="2026-12-24 10:20:00")
    single = {"schedule_id": "single", "begin_time": EVENT}
    changed = dict(single, begin_time=second["begin_time"], repeat_rule={"is_repeat": False})

    def keys(events):
        source = Stub([{"schedule_list": events}])
        rows, _ = wecom.collect(source, "calendar", now=NOW)
        return {row[0] for row in rows}

    expected = {
        wecom.digest("sample", "calendar", "series", entry["begin_time"])
        for entry in (first, second)
    }
    assert keys([first, second, first]) == expected
    assert keys([second, first]) == expected
    assert keys([single]) == keys([changed]) == keys([single, changed]) == {
        wecom.digest("sample", "calendar", "single", "")
    }
    assert keys([dict(first, repeat_rule=None, is_repeat=True)]) == keys([first])


@pytest.mark.parametrize(
    "value",
    ["", "all", "send", "todo;send", "todo,calendar,todo", None, "meeting,--manual"],
)
def test_bad_scope_rejected_before_access(value):
    source = Stub([])
    with pytest.raises(wecom.Problem, match="scope"):
        wecom.collect(source, value)
    assert not source.calls


def test_permissions_and_formats_do_not_replace_cache(tmp_path, monkeypatch):
    folder = tmp_path / "wecom"
    folder.mkdir()
    stage = folder / "temporary"
    stage.mkdir()
    worker.commit(folder, [("known", 123, None, "Known", "Previous")], account="sample")
    previous = (folder / "snapshot.sqlite3").read_bytes()
    for pages, code in [
        ([{"wrong": []}], "format"),
        ([{"items": [{"todo_id": "1", "create_time": "missing"}]}], "format"),
        ([{"items": [], "has_more": True}], "wecom_cursor"),
        ([{"items": [], "has_more": True, "next_cursor": "loop"}] * 2, "wecom_cursor"),
    ]:
        monkeypatch.setattr(wecom, "Client", lambda *_, pages=pages: Stub(pages))
        with pytest.raises(wecom.Problem, match=code):
            wecom.snapshot(tmp_path, stage, "todo")
    monkeypatch.setattr(wecom, "Client", lambda *_: Stub([], account="changed"))
    with pytest.raises(wecom.Problem, match="wecom_account"):
        wecom.snapshot(tmp_path, stage, "todo")
    monkeypatch.setattr(wecom, "Client", lambda *_: Stub([{"items": []}]))

    def blocked(*args, **kwargs):
        raise FilterUnavailableError()

    monkeypatch.setattr(wecom, "filter_tuples", blocked)
    with pytest.raises(wecom.Problem, match="filter_unavailable"):
        wecom.snapshot(tmp_path, stage, "todo")
    assert previous == (folder / "snapshot.sqlite3").read_bytes()


def test_fixed_executable_scope_account_isolation_and_no_token_inheritance(
    tmp_path, monkeypatch
):
    cli = tmp_path / "cli"
    cli.write_text("")
    cli.chmod(0o700)
    config = tmp_path / "account"
    config.mkdir()
    monkeypatch.setenv("WECOM_CLI_ACCESS_TOKEN", "foreign")
    calls = []

    def run(argv, **kw):
        calls.append(argv)
        assert argv[0] == cli and kw["env"]["WECOM_CLI_CONFIG_DIR"] == str(config)
        assert "WECOM_CLI_ACCESS_TOKEN" not in kw["env"] and "foreign" not in str(argv)
        if argv[1] == "auth":
            return SimpleNamespace(
                returncode=0, stdout=b"Status: authorized\nBot ID: example\n"
            )
        return SimpleNamespace(returncode=0, stdout=b'{"tool_result":{"items":[]}}')

    monkeypatch.setattr(wecom.subprocess, "run", run)
    client = wecom.Client(cli, config)
    rows, identity = wecom.collect(client, "todo", now=NOW)
    assert rows == [] and identity == wecom.digest("example") and len(calls) == 3
    with pytest.raises(wecom.Problem, match="scope"):
        client.call(("message", "aibot", "send"))
    monkeypatch.setattr(
        wecom.subprocess,
        "run",
        lambda *a, **kw: SimpleNamespace(
            returncode=1,
            stdout=b'{"error":{"type":"AuthError","message":"never-display-me"}}',
        ),
    )
    with pytest.raises(wecom.Problem, match="^wecom_auth$"):
        client.call(wecom.METHODS["todo"])


def test_scope_controls_auth_and_commit(tmp_path, monkeypatch):
    home = tmp_path / "wecom"
    stage = home / "private-stage"
    stage.mkdir(parents=True)
    todo = {
        "todo_id": "T-0",
        "title": "Scope selection",
        "create_time": EVENT,
        "description": "Follow up",
    }
    stub = Stub([{"items": [todo]}])
    monkeypatch.setattr(wecom, "Client", lambda *_: stub)
    rows, account = wecom.snapshot(tmp_path, stage, "todo")
    worker.commit(stage / "wecom", rows, account=account)
    with sqlite3.connect(stage / "wecom/snapshot.sqlite3") as db:
        assert db.execute("SELECT id,ts,mine,title,body FROM events").fetchall() == rows
        assert db.execute("SELECT account FROM binding").fetchone() == ("sample",)
        assert db.execute("PRAGMA quick_check").fetchone() == ("ok",)
    assert [m for m, _ in stub.calls] == [wecom.AUTH, wecom.METHODS["todo"], wecom.AUTH]
    assert not (home / "snapshot.sqlite3").exists()


def test_cross_account_during_sync_rejected():
    class Changed(Stub):
        def call(self, method, payload=None):
            out = super().call(method, payload)
            if method == wecom.METHODS["todo"]:
                self.account = "other"
            return out

    with pytest.raises(wecom.Problem, match="wecom_account"):
        wecom.collect(Changed([{"items": []}]), "todo", now=NOW)


@pytest.mark.skipif(
    os.uname().sysname != "Darwin" or os.uname().machine != "arm64",
    reason="native macOS helper",
)
def test_bundled_client_unauthorized(tmp_path):
    config = tmp_path / "authorization"
    config.mkdir(mode=0o700)
    copy_wecom(tmp_path)
    client = wecom.Client(tmp_path / "wecom/wecom-cli", config)
    with pytest.raises(wecom.Problem, match="^wecom_auth$"):
        client.call(wecom.AUTH)
