"""No installed reader, account, messages or network required."""

import fcntl
import io
import json
import stat
import subprocess
import sys
from pathlib import Path

import pytest

from oddot_connectors import wechat_local as wx
from oddot_connectors.wechat import main

SUMMARY = """2026-12-19T18:01:01Z ok (CLI exit 0)
  Total:      3
  Synced:     1
  Up-to-date: 2
  Skipped:    0
  Failed:     0
"""
HEALTH = {"send_scope": "disabled", "db_available": True, "status": "ok"}
MESSAGE = {
    "type": 1,
    "session": "wxid_private",
    "chat_name": "展览准备",
    "sender": "小叶",
    "sender_wxid": "wxid_hidden",
    "create_time": 1797700000,
    "content": "展览明天开展",
    "server_id": 123456,
}


@pytest.fixture
def reader(tmp_path, monkeypatch):
    state = tmp_path / "wechat"
    path = tmp_path / "reader"
    path.touch(mode=0o700)
    monkeypatch.setattr(wx, "READER", path)
    monkeypatch.setattr(wx, "STATE", state)
    monkeypatch.setenv("WX_CORE_BIN", "never inherit")
    monkeypatch.setenv("ODDOT_FAKE_SECRET", "never inherit")
    calls = []
    replies = {
        "health": HEALTH.copy(),
        "stats": {"chats": 3, "messages": 11, "contacts": 5, "private": "hidden"},
        "sync": SUMMARY,
        "search_all": {"results": [MESSAGE.copy()]},
        "resolve_session": {
            "found": True,
            "ambiguous": False,
            "session": "wxid_private",
            "candidates": [
                {
                    "username": "wxid_private",
                    "display_name": "研究室",
                    "summary": "hidden",
                }
            ],
        },
        "messages": {"session": "wxid_private", "messages": [MESSAGE.copy()]},
    }

    def fake(argv, **opts):
        assert argv[0] == str(path)
        assert (
            "WX_CORE_BIN" not in opts["env"] and "ODDOT_FAKE_SECRET" not in opts["env"]
        )
        assert 0 < opts["timeout"] <= 60 and not opts.get("shell")
        if argv[1] == "sync":
            assert argv[1:-1] == ["sync", "--core-only", "--status-file"]
            calls.append(("sync", {}))
            Path(argv[-1]).write_text(replies["sync"])
            return subprocess.CompletedProcess(argv, 0, b"wxid_hidden", b"")
        assert argv[1:] == ["mcp", "--transport", "stdio", "--core-only"]
        frames = [json.loads(line) for line in opts["input"].splitlines()]
        assert [x["method"] for x in frames] == [
            "initialize",
            "notifications/initialized",
            "tools/call",
        ]
        name = frames[2]["params"]["name"].removeprefix("wechat_core_")
        calls.append((name, frames[2]["params"]["arguments"]))
        payload = {"schema": "wechat.core.v1", **replies[name]}
        result = {"content": [{"text": json.dumps(payload)}], "isError": False}
        if name == "stats":
            result = {"structuredContent": payload}
        return subprocess.CompletedProcess(
            argv, 0, json.dumps({"id": 2, "result": result}).encode(), b"private"
        )

    monkeypatch.setattr(subprocess, "run", fake)
    return calls, replies


def invoke(capsys, *args, expected=0):
    assert main(list(args)) == expected
    streams = capsys.readouterr()
    assert (
        not streams.err and "hidden" not in streams.out and "wxid_" not in streams.out
    )
    return json.loads(streams.out)


def test_status_sync(reader, capsys):
    calls, _ = reader
    assert invoke(capsys, "status") == {"ok": True, "send_scope": "disabled"}
    assert not wx.STATE.exists()
    state = invoke(capsys, "sync")
    assert [k for k, _ in calls] == ["health", "health", "sync", "stats"]
    assert set(state) == {"ok", "last_ok", "messages", "sessions"}
    assert state["messages"] == 11 and state["sessions"] == 3
    path = wx.STATE / "status.json"
    assert json.loads(path.read_text()) == state
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert stat.S_IMODE(wx.STATE.stat().st_mode) == 0o700
    assert invoke(capsys, "status")["last_ok"] == state["last_ok"]


def test_keyword_stdio(reader, capsys, monkeypatch):
    calls, replies = reader
    replies["search_all"]["results"] += [
        {**MESSAGE, "type": 3},
        {**MESSAGE, "recalled": True},
        {
            **MESSAGE,
            "mine": True,
            "sender": "wxid_hidden",
            "content": "展览 " + "a" * 70 + "展" * 300,
        },
    ]
    monkeypatch.setattr(sys, "stdin", io.StringIO(" 展览\n"))
    response = invoke(capsys, "search", "--stdin", "--limit", "4")
    assert calls[-1] == (
        "search_all",
        {
            "query": "展览",
            "refresh": False,
            "type_": 1,
            "limit": 4,
            "compact": True,
            "include_index": False,
            "semantic": False,
        },
    )
    first, second = response["rows"]
    assert first == {
        "time": 1797700000,
        "chat": "展览准备",
        "sender": "小叶",
        "mine": None,
        "body": "展览明天开展",
    }
    assert second["mine"] and second["sender"] == "" and len(second["body"]) == 240
    assert "a" * 64 not in second["body"]
    assert "展览" not in (wx.STATE / "status.json").read_text()
    assert sorted(p.name for p in wx.STATE.iterdir()) == [".sync.lock", "status.json"]


@pytest.mark.parametrize(
    ("term", "n"),
    [("", 1), (" \n ", 10), ("x" * 121, 1), ("a\nb", 2), ("x", 0), ("x", 21)],
)
def test_invalid_query_no_reader(reader, capsys, term, n):
    calls, _ = reader
    assert invoke(
        capsys, "search", "--keyword", term, "--limit", str(n), expected=1
    ) == {"ok": False, "error": "invalid_query"}
    assert calls == [] and not wx.STATE.exists()


def test_multiple_candidates_always_require_choice(reader, capsys):
    calls, replies = reader
    replies["resolve_session"]["candidates"].append(
        {"username": "wxid_hidden", "display_name": "同名"}
    )
    result = invoke(capsys, "recent", "--peer", "室")
    assert result["ambiguous"] and "rows" not in result
    assert calls[-1][0] == "resolve_session"
    token = result["candidates"][0]["choice"]
    replies["resolve_session"]["candidates"].reverse()
    chosen = invoke(capsys, "recent", "--peer", "室", "--choice", token)
    assert chosen["rows"][0]["chat"] == "研究室"
    assert calls[-1][0] == "messages"
    assert calls[-1][1]["session"] == "wxid_private"
    assert not calls[-1][1]["include_recalls"]
    assert calls[-1][1]["latest"] and calls[-1][1]["type_"] == 1
    result = invoke(capsys, "recent", "--peer", "不同查询", "--choice", token)
    assert "rows" not in result and calls[-1][0] == "resolve_session"


def test_single_candidate_or_ambiguous_flag(reader, capsys):
    calls, replies = reader
    assert invoke(capsys, "resolve", "--peer", "室")["found"]
    assert calls[-1][0] == "resolve_session"
    assert "rows" not in invoke(capsys, "recent", "--peer", "室", "--choice", "")
    assert invoke(capsys, "recent", "--peer", "室")["rows"]
    replies["resolve_session"]["ambiguous"] = True
    assert "rows" not in invoke(capsys, "recent", "--peer", "室")
    assert calls[-1][0] == "resolve_session"


@pytest.mark.parametrize("field", ["Failed", "Skipped"])
def test_failed_sync_preserves_time_even_with_zero_exit(reader, capsys, field):
    calls, replies = reader
    previous = invoke(capsys, "sync")
    replies["sync"] = SUMMARY.replace(f"{field}:    ", f"{field}:  1 ")
    result = invoke(capsys, "search", "--keyword", "展览", expected=1)
    assert result["error"] == "sync_failed"
    assert calls[-1][0] == "sync"
    assert json.loads((wx.STATE / "status.json").read_text()) == {**previous, **result}


def test_send_enabled_and_tools_denied(reader, capsys):
    calls, replies = reader
    replies["health"]["send_scope"] = "enabled"
    assert invoke(capsys, "sync", expected=1)["error"] == "unsafe_reader"
    with pytest.raises(wx.ReaderError, match="unsafe_reader"):
        wx._rpc("unapproved", 0)
    assert calls == [("health", {})]


def test_missing_permissions_and_timeout(reader, capsys, monkeypatch):
    calls, _ = reader
    wx.READER.chmod(0o722)
    assert invoke(capsys, "sync", expected=1)["error"] == "unsafe_reader"
    wx.READER.chmod(0o700)

    def expired(*args, **kwargs):
        raise subprocess.TimeoutExpired("wxid_hidden", 1)

    monkeypatch.setattr(subprocess, "run", expired)
    assert invoke(capsys, "sync", expected=1)["error"] == "timeout"
    wx.READER.unlink()
    assert invoke(capsys, "status", expected=1)["error"] == "not_installed"
    assert not calls


def test_no_parallel_sync(reader, capsys):
    calls, _ = reader
    wx.STATE.mkdir()
    with (wx.STATE / ".sync.lock").open("wb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        assert invoke(capsys, "sync", expected=1)["error"] == "busy"
    assert calls == []


def test_cached_search_needs_previous_success_and_health(reader, capsys):
    calls, replies = reader
    args = ("search", "--keyword", "展览", "--cached")
    assert invoke(capsys, *args, expected=1)["error"] == "unavailable"
    invoke(capsys, "sync")
    file = wx.STATE / "status.json"
    old = file.read_bytes()
    calls.clear()
    result = invoke(capsys, *args)
    assert result["rows"][0]["body"] == "展览明天开展"
    assert [name for name, _ in calls] == ["health", "search_all"]
    assert file.read_bytes() == old
    replies["health"]["send_scope"] = "enabled"
    assert invoke(capsys, *args, expected=1)["error"] == "unsafe_reader"


def test_desktop_scope_limits_lookup_and_cached_results(reader, capsys):
    calls, replies = reader
    invoke(capsys, "sync")
    path = wx.STATE / "import-scope.json"
    replies["search_all"]["results"] += [
        {**MESSAGE, "session": "room@chatroom", "content": "room"},
        {**MESSAGE, "session": None, "content": "unknown"},
    ]
    policy = {
        "group": True,
        "direct": True,
        "mode": "allow",
        "peers": ["room@chatroom"],
    }
    path.write_text(json.dumps(policy))
    results = invoke(capsys, "search", "--keyword", "room", "--cached")
    assert [row["body"] for row in results["rows"]] == ["room"]
    assert invoke(capsys, "recent", "--peer", "研究室")["candidates"] == []
    assert calls[-1][0] == "resolve_session"
    path.write_text(json.dumps({**policy, "mode": "deny"}))
    assert (
        invoke(capsys, "search", "--keyword", "展览")["rows"][0]["body"]
        == MESSAGE["content"]
    )
    path.write_text(json.dumps({**policy, "group": False}))
    assert not invoke(capsys, "search", "--keyword", "room")["rows"]
    path.write_text("{}")
    assert (
        invoke(capsys, "search", "--keyword", "room", "--cached", expected=1)["error"]
        == "storage_error"
    )
