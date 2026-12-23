import json
import sqlite3
from types import SimpleNamespace

import pytest

from jarvis_connectors import cli, codex
from jarvis_connectors.codex import reader, service
from jarvis_connectors.codex.__main__ import parser, run
from jarvis_connectors.codex_source import CodexSource

THREAD = "12345678-1234-1234-1234-123456789abc"
SID = "87654321-1234-1234-1234-123456789abc"
CANARY = "DO_NOT_STORE_1234"


@pytest.fixture
def source(tmp_path, monkeypatch):
    native, orca, journal = reader.sources(tmp_path)
    folder = native / "archived_sessions"
    folder.mkdir(parents=True)
    path = folder / f"rollout-test-{THREAD}.jsonl.zst"
    path.write_text(CANARY)
    files = native / "attachments" / THREAD
    files.mkdir(parents=True)
    (files / "sample.txt").write_text(CANARY)
    (files / "skip.txt").symlink_to(files / "sample.txt")
    with sqlite3.connect(native / "state_5.sqlite") as db:
        db.execute(
            "create table threads(id,cwd,created_at,updated_at,archived,source,rollout_path,title,first_user_message)"
        )
        db.execute(
            "insert into threads values (?,?,?,?,?,?,?,?,?)",
            (
                THREAD,
                "/work/sample",
                1,
                2,
                1,
                "cli",
                str(path.with_suffix("")),
                CANARY,
                CANARY,
            ),
        )
    with sqlite3.connect(native / "thread_history_1.sqlite") as db:
        db.executescript(
            "create table thread_history_projection_state(thread_id);create table thread_items(thread_id,rollout_ordinal,item_type,created_at_ms,item_json);"
        )
        db.execute("insert into thread_history_projection_state values (?)", (THREAD,))
        for i, (kind, data) in enumerate(
            [
                (
                    "userMessage",
                    {
                        "content": [
                            {"type": "text", "text": CANARY},
                            {"type": "image", "url": "PRIVATE_IMAGE"},
                        ]
                    },
                ),
                ("reasoning", {"text": "private"}),
                ("commandExecution", {"text": "command"}),
                ("agentMessage", {"text": "ok"}),
            ]
        ):
            db.execute(
                "insert into thread_items values (?,?,?,?,?)",
                (THREAD, i, kind, 1000, json.dumps(data)),
            )
    orca.mkdir(parents=True)
    with sqlite3.connect(journal) as db:
        db.executescript(
            "create table agent_session_records(session_id,adopted_native_id,record_json);create table journal_chat_state(session_id,epoch);create table journal_items(session_id,epoch,kind,message_role,ordinal,root,hidden,subagent_row,payload_json);"
        )
        db.execute(
            "insert into agent_session_records values (?,?,?)",
            (
                SID,
                THREAD,
                json.dumps(
                    {
                        "provider": "codex",
                        "createdAt": 1,
                        "updatedAt": 2,
                        "preview": CANARY,
                    }
                ),
            ),
        )
        db.execute("insert into journal_chat_state values (?,2)", (SID,))
        for i, (epoch, role, root, hidden) in enumerate(
            [
                (1, "user", 1, 0),
                (2, "system", 1, 0),
                (2, "user", 0, 0),
                (2, "reasoning", 1, 0),
                (2, "assistant", 1, 1),
                (2, "user", 1, 0),
            ]
        ):
            obj = {
                "observedAt": 101,
                "body": {
                    "role": role,
                    "blocks": [
                        {"type": "text", "text": "token=private" if i == 5 else "wrong"}
                    ],
                },
            }
            db.execute(
                "insert into journal_items values (?,?,?,?,?,?,?,0,?)",
                (SID, epoch, "message", role, i, root, hidden, json.dumps(obj)),
            )
    monkeypatch.setattr(
        codex,
        "fetch",
        lambda host, request=None: (
            reader.scan(tmp_path) if request is None else reader.page(tmp_path, request)
        ),
    )
    return codex.CodexConnector(tmp_path / "jarvis")


def test_reference_only(source):
    source.sync()
    assert source.sync()["changes"]["threads"] == {"upserted": 0, "removed": 0}
    data = source.search(project="sample", orca=True)
    assert len(data) == 1 and data[0]["rollout"].endswith(".zst")
    assert data[0]["orca_sessions"] == [SID]
    assert len(source.files()) == 1
    item = next(iter(CodexSource(connector=source).items(10, {})))
    assert not item.body and item.meta["reference_only"]
    assert CANARY not in str(item)
    assert source.dbpath.stat().st_mode & 0o077 == 0
    before = source.dbpath.read_bytes()
    p = source.read(THREAD, via="codex", limit=1, chars=4)
    assert p["messages"][0]["text"] == CANARY[:4]
    assert (
        source.read(THREAD, via="codex", limit=1, skip=4)["messages"][0]["text"]
        == CANARY[4:]
    )
    assert (
        source.read(THREAD, via="codex", after=p["next"])["messages"][0]["text"] == "ok"
    )
    assert CANARY.encode() not in before and before == source.dbpath.read_bytes()


def test_orca_filter_and_remap(source, tmp_path):
    source.sync()
    result = source.read("orca_session_id:" + SID)
    assert result == source.read(THREAD)
    assert (
        len(result["messages"]) == 1 and result["messages"][0]["text"] == "[redacted]"
    )
    with sqlite3.connect(reader.sources(tmp_path)[2]) as db:
        db.execute("update agent_session_records set adopted_native_id=null")
    with pytest.raises(RuntimeError, match="stale_mapping"):
        source.read(THREAD)


def test_hosts_no_network_for_cached_reads(source, monkeypatch):
    for h in ("local", "cpu-dev"):
        source.sync(h)
    monkeypatch.setattr(
        codex, "fetch", lambda *a: (_ for _ in ()).throw(RuntimeError("offline"))
    )
    with pytest.raises(RuntimeError):
        source.sync("cpu-dev")
    assert (
        source.status("cpu-dev")["threads"] == 1 and len(source.search("cpu-dev")) == 1
    )
    source.forget("cpu-dev")
    assert not source.status("cpu-dev")["indexed"] and source.status()["indexed"]


def test_reject_empty_and_missing_source(source, tmp_path):
    source.sync()
    reader.sources(tmp_path)[2].unlink()
    with pytest.raises(RuntimeError, match="source_unavailable"):
        source.sync()
    assert source.status()["orca"] == 1


@pytest.mark.parametrize(
    "alias", ["-oProxyCommand=x", "abc;cmd", "foo bar", "x\n", "user@host"]
)
def test_ssh_rejected(alias):
    with pytest.raises(ValueError):
        codex.fetch(alias)


def test_local_only(monkeypatch, tmp_path):
    assert (
        cli.run(SimpleNamespace(op="describe"))["sources"]["codex"]["remote_schedule"]
        is False
    )
    with pytest.raises(SystemExit):
        parser().parse_args(["local-refresh", "--host", "cpu-dev"])
    assert service.config()["ProgramArguments"][-1] == "local-refresh"
    hosts = []

    def sync(self, host):
        hosts.append(host)
        return {"status": {"threads": 2, "at": "ok"}}

    monkeypatch.setattr(service, "SIGNAL", tmp_path / "bg")
    monkeypatch.setattr(service, "PAUSED", tmp_path / "paused")
    monkeypatch.setattr(codex.CodexConnector, "sync", sync)
    run("local-refresh")
    assert hosts == ["local"]


def test_ssh_transport(monkeypatch, tmp_path):
    monkeypatch.setattr(codex, "HOME", tmp_path / "codex")

    def fake(cmd, **kwargs):
        assert cmd[-2:] == ["cpu-dev", "python3 -I -B -"]
        assert "-oStrictHostKeyChecking=yes" in cmd and "-oForwardAgent=no" in cmd
        assert (
            b"run(None)" in kwargs["input"]
            and b"first_user_message" not in kwargs["input"]
        )
        return SimpleNamespace(stdout=b"{}", returncode=0)

    monkeypatch.setattr(codex.subprocess, "run", fake)
    assert codex.fetch("cpu-dev") == {}



def test_codex_offline_orca_boundary(source, tmp_path, monkeypatch):
    # Guard against accidental cross-provider stat/open calls, including attachments.
    _, orca, _ = reader.sources(tmp_path)
    original_stat = type(tmp_path).stat
    def guarded_stat(path, *args, **kwargs):
        assert path != orca and orca not in path.parents
        return original_stat(path, *args, **kwargs)
    monkeypatch.setattr(type(tmp_path), "stat", guarded_stat)
    snapshot = reader.scan(tmp_path, include_orca=False)
    assert not snapshot["has_orca"] and not snapshot["links"]
    assert snapshot["orca_skipped"] and snapshot["threads"]
