"""Synthetic remote accounts only. No SSH connection, credential or real Codex home is used."""

import json
import shutil
import sqlite3
import subprocess
import sys

import pytest
from jarvis_connectors.codex_remote import RemoteCodexConnector, fetch, reader
from jarvis_connectors.codex_remote.__main__ import parser

UID = "01926262-5252-7200-aaaa-112233445566"


def event(role, text):
    return {
        "type": "response_item",
        "timestamp": "2026-12-26T01:02:03Z",
        "payload": {
            "type": "message",
            "role": role,
            "content": [
                {
                    "type": "input_text" if role == "user" else "output_text",
                    "text": text,
                },
                {"type": "input_image", "image_url": "data:secret"},
            ],
        },
    }


def write(path, *rows, append=False):
    with path.open("a" if append else "w") as stream:
        for row in rows:
            stream.write(json.dumps(row, ensure_ascii=False) + "\n")


@pytest.fixture
def sample(tmp_path):
    root = tmp_path / "中文 测试 $(false)"
    folder = root / "sessions/2026/12/26"
    folder.mkdir(parents=True)
    log = folder / ("rollout-2026-" + UID + ".jsonl")
    write(
        log,
        {
            "type": "session_meta",
            "payload": {"id": UID, "cwd": "/srv/projects/demo", "source": "cli"},
        },
        {"type": "event_msg", "payload": {"type": "user_message", "message": "mirror"}},
        event("developer", "internal"),
        event("user", "你好 password=secretValue"),
        {"type": "response_item", "payload": {"type": "reasoning", "text": "reason"}},
        {
            "type": "response_item",
            "payload": {"type": "function_call_output", "output": "tool"},
        },
        event("assistant", "答复 sk-1234567890abcdef"),
    )
    file = root / "attachments" / UID / "秘密 文件.pdf"
    file.parent.mkdir(parents=True)
    file.write_bytes(b"\x00private-binary\xff")
    store = RemoteCodexConnector(
        tmp_path / "cache", transport=lambda s, r: reader.run(r)
    )
    store.add("test", codex_dir=str(root))
    return store, root, log, file


def test_only_rollout_and_incremental(sample, monkeypatch):
    c, root, log, _file = sample
    monkeypatch.setenv("CODEX_HOME", str(root))
    assert reader.resolve_root("$CODEX_HOME") == root.resolve()
    assert c.probe("test") == {
        "resolved_dir": str(root.resolve()),
        "threads": 1,
        "files": 1,
    }
    assert c.sync("test")["received"] == 2
    assert [r["text"] for r in c.messages("test", UID)] == [
        "你好 [redacted]",
        "答复 [redacted]",
    ]
    assert c.sync("test")["received"] == 0
    write(log, event("user", "新问题"), append=True)
    assert c.sync("test")["received"] == 1
    log.write_text(log.read_text().replace("新问题", "新答案"))
    assert c.sync("test")["received"] == 1
    assert len(c.messages("test", UID)) == 3 and c.search("test", "新答案")
    assert c.dbpath.stat().st_mode & 0o777 == 0o600
    with c.open() as db:
        assert db.execute("PRAGMA secure_delete").fetchone()[0] == 1
    assert all(
        v not in c.dbpath.read_bytes()
        for v in [b"private-binary", b"secretValue", b"sk-1234567890abcdef"]
    )


def test_fetch_and_recheck(sample, tmp_path):
    c, _root, _log, file = sample
    c.sync("test")
    ref = c.files("test")[0]
    assert ref["uri"] == "jarvis-remote://test/" + ref["ref_id"]
    dest = tmp_path / "download"
    c.fetch_file("test", ref["ref_id"], dest)
    assert (
        dest.read_bytes() == file.read_bytes() and dest.stat().st_mode & 0o777 == 0o600
    )
    with pytest.raises(FileExistsError):
        c.fetch_file("test", ref["ref_id"], dest)
    file.write_bytes(b"changed")
    with pytest.raises(ValueError, match="file_changed"):
        c.fetch_file("test", ref["ref_id"], tmp_path / "changed")
    file.unlink()
    file.symlink_to(dest)
    with pytest.raises(ValueError, match="unsafe_reference"):
        c.fetch_file("test", ref["ref_id"], tmp_path / "escaped")
    assert not (tmp_path / "escaped").exists()


def test_symlink_and_path_boundaries(sample, tmp_path):
    c, root, _log, _file = sample
    outside = tmp_path / "outside"
    outside.mkdir()
    write(outside / "rollout-evil.jsonl", event("user", "escaped"))
    (root / "sessions" / "linked").symlink_to(outside)
    (root / "attachments" / "linked").symlink_to(outside)
    (root / "sessions" / "rollout-evil.jsonl").symlink_to(
        outside / "rollout-evil.jsonl"
    )
    (tmp_path / "profile").symlink_to(root)
    for path in (tmp_path / "profile", root / ".." / root.name):
        with pytest.raises(ValueError):
            reader.resolve_root(str(path))
    assert c.sync("test")["threads"] == 1
    assert len(c.files("test")) == 1 and not c.search("test", "escaped")
    assert not reader.run({"codex_dir": str(root), "action": "scan"})["messages"]


def test_offline_retention_and_multiple_accounts(sample):
    c, root, _log, _file = sample
    c.add("second", codex_dir=str(root))
    assert len(c.sync_all()) == 2
    before = [f("test") for f in (c.files, c.threads)]
    c.transport = lambda s, r: (_ for _ in ()).throw(ConnectionError())
    with pytest.raises(RuntimeError, match="host_offline"):
        c.sync("test")
    assert c.status("test")["status"] == "host_offline"
    assert [f("test") for f in (c.files, c.threads)] == before
    assert len(c.search("test", "你好")) == 1
    c.forget("test")
    assert not c.files("test") and not c.threads("test") and not c.messages("test", UID)
    c.remove("test")
    assert len(c.list_servers()) == 1 and c.search("second", "你好")


def test_filter_withdrawal_and_atomicity(sample):
    c, _root, log, _file = sample
    c.sync("test")

    def fail(row):
        if row["kind"] == "file":
            raise RuntimeError("filter_pending")
        return False

    with pytest.raises(RuntimeError, match="filter_pending"):
        c.sync("test", filter_fn=fail)
    assert len(c.messages("test", UID)) == 2 and c.files("test")
    c.sync("test", filter_fn=lambda r: r.get("role") == "user")
    assert len(c.messages("test", UID)) == 1 and not c.files("test")
    assert (
        not c.search("test", "答复")
        and "秘密 文件".encode() not in c.dbpath.read_bytes()
    )
    write(log, event("assistant", "NEVER_PERSIST_THIS"), append=True)
    c.sync("test", filter_fn=lambda r: False)
    assert not c.messages("test", UID)
    assert b"NEVER_PERSIST_THIS" not in c.dbpath.read_bytes()


def test_registered_filter(sample):
    from jarvis_connectors.hooks import registry

    c, _root, _log, _file = sample
    c.sync("test")
    seen = []

    def hook(rows, source, scope, record_type):
        seen.append((source, record_type))
        return [] if record_type in ("message", "file") else rows

    unregister = registry.register("connector.before_store", hook)
    try:
        c.sync("test")
    finally:
        unregister()
    assert ("codex-remote", "file") in seen and ("codex-remote", "message") in seen
    assert not c.messages("test", UID) and not c.files("test")


def test_state_history_and_archive(sample):
    c, root, log, _file = sample
    archive = root / "archived_sessions"
    archive.mkdir()
    log.rename(archive / log.name)
    with sqlite3.connect(root / "state_5.sqlite") as db:
        db.execute("CREATE TABLE threads(id,cwd,created_at,updated_at,archived,source)")
        db.execute(
            "INSERT INTO threads VALUES(?,?,?,?,?,?)", (UID, "/srv", 1, 2, 1, "cli")
        )
    with sqlite3.connect(root / "thread_history_1.sqlite") as db:
        db.execute(
            "CREATE TABLE thread_items(thread_id,rollout_ordinal,item_type,created_at_ms,item_json)"
        )
        db.execute(
            "INSERT INTO thread_items VALUES(?,?,?,?,?)",
            (UID, 11, "agentMessage", 2000, '{"text":"history"}'),
        )
    assert c.sync("test")["messages"] == 1
    assert c.threads("test")[0]["archived"] == 1
    assert c.messages("test", UID)[0]["ordinal"] == 11
    assert c.search("test", "history")


def test_zstd(sample):
    c, _root, log, _file = sample
    if shutil.which("zstd"):
        compressed = subprocess.check_output(["zstd", "-qc", str(log)])
    else:
        # Zstandard frame with a single raw block, 4-byte frame content size.
        data = log.read_bytes()
        compressed = (
            b"\x28\xb5\x2f\xfd\xa0"
            + len(data).to_bytes(4, "little")
            + ((len(data) << 3) | 1).to_bytes(3, "little")
            + data
        )
    log.with_suffix(".jsonl.zst").write_bytes(compressed)
    log.unlink()
    if shutil.which("zstd") or sys.version_info >= (3, 14):
        assert c.sync("test")["messages"] == 2
    else:
        with pytest.raises(RuntimeError, match="zstd_unavailable"):
            c.sync("test")


def test_ssh_program_and_offline(sample, monkeypatch):
    c, root, _log, _file = sample
    server = c._server("test")
    server.update(
        ssh_port=2202, ssh_user="user", identity_file="/key one", proxy_jump="jump"
    )
    original = subprocess.run

    def fake(cmd, **kwargs):
        assert "StrictHostKeyChecking=yes" in " ".join(cmd) and "2202" in cmd
        assert str(root) not in " ".join(cmd)
        return original([sys.executable, "-I", "-B", "-"], **kwargs)

    monkeypatch.setattr(subprocess, "run", fake)
    assert fetch(server, {"codex_dir": str(root), "action": "sync"})["messages"]
    monkeypatch.setattr(
        subprocess, "run", lambda *a, **k: subprocess.CompletedProcess([], 255)
    )
    with pytest.raises(RuntimeError, match="host_offline"):
        fetch(server, {})
    with pytest.raises(ValueError):
        fetch(dict(server, ssh_host="-oProxyCommand=evil"), {})


def test_app_server_pages(sample, monkeypatch, tmp_path):
    c, _root, _log, _file = sample
    binary = tmp_path / "codex"
    binary.write_text(
        "#!"
        + sys.executable
        + "\n"
        + """
import json,sys,os
assert os.getcwd()==os.environ['CODEX_HOME']
for line in sys.stdin:
    p=json.loads(line)
    method=p['method']
    if method=='initialized':continue
    args=p['params']
    assert method in ['initialize','thread/list','thread/turns/list','thread/items/list']
    page=bool(args.get('cursor'))
    if method=='initialize':result={}
    elif method=='thread/list':
        result={'data':[] if args['archived'] or page else [{'id':'example'}],'nextCursor':None if page else 'page2'}
    elif method=='thread/turns/list':
        result={'data':[{'id':str(page),'startedAt':123}],'nextCursor':None if page else 'page2'}
    else:
        result={'data':[{'turnId':str(page),'item':{'type':'agentMessage','text':'reply'+str(page)}}],'nextCursor':None if page else 'page2'}
    print(json.dumps({'id':p['id'],'result':result}),flush=True)
"""
    )
    binary.chmod(0o700)
    monkeypatch.setenv("PATH", str(tmp_path))
    assert c.sync("test", app_server=True)["received"] == 2
    assert [m["text"] for m in c.messages("test", "example")] == [
        "replyFalse",
        "replyTrue",
    ]
    assert c.sync("test", app_server=True)["received"] == 0


def test_superseded(sample):
    c, root, _log, _file = sample

    def late(server, req):
        result = reader.run(req)
        c.remove("test")
        c.add("test", codex_dir=str(root))
        return result

    c.transport = late
    with pytest.raises(RuntimeError, match="sync_superseded"):
        c.sync("test")
    assert not c.threads("test")


def test_rebound_host_cannot_fetch_or_replace_cache(sample, tmp_path):
    c, root, _log, _file = sample
    c.sync("test")
    ref = c.files("test")[0]
    root.rename(tmp_path / "original")
    root.mkdir()
    with pytest.raises(ValueError, match="host_changed"):
        c.fetch_file("test", ref["ref_id"], tmp_path / "wrong")
    with pytest.raises(ValueError, match="host_changed"):
        c.sync("test")
    assert c.messages("test", UID) and not (tmp_path / "wrong").exists()


def test_filter_protocol_policy_and_previous_decisions(sample, tmp_path, monkeypatch):
    from jarvis_connectors import filter_gate

    c, _root, _log, _file = sample
    c.sync("test")
    config = tmp_path / "filter/config-v1.json"
    config.parent.mkdir()

    def set_policy(value):
        config.write_text(
            json.dumps(
                {
                    "enabled": True,
                    "enabled_sources": ["codex-remote"],
                    "policy_version": value,
                }
            )
        )

    set_policy("first")
    assert not c.search("test", "你好") and not c.files("test")

    def decide(folder, cfg, headers, body):
        rows = [json.loads(line) for line in body.splitlines()]
        assert headers["X-Source"] == "codex-remote"
        bits = "".join(
            "1"
            if cfg["policy_version"] == "first" or r["record_type"] == "thread"
            else "0"
            for r in rows
        )
        kept = [row for row, bit in zip(rows, bits) if bit == "1"]
        return {
            "X-Keep": bits,
            "X-Policy": cfg["policy_version"],
            "X-Batch": rows[0]["record_type"],
        }, filter_gate.encode(kept)

    monkeypatch.setattr(filter_gate, "_submit", decide)
    c.sync("test")
    assert c.files("test") and len(c.messages("test", UID)) == 2 and c.threads("test")
    set_policy("second")
    assert not c.files("test") and not c.messages("test", UID)
    c.sync("test")
    assert c.status("test")["messages"] == 0 and c.status("test")["files"] == 0


def test_partial_registry_retains_cache(sample):
    c, root, log, _file = sample
    c.sync("test")
    c.add("test", codex_dir=str(root), label="renamed")
    with pytest.raises(ValueError, match="server_binding_conflict"):
        c.add("test", ssh_host="another", codex_dir=str(root))
    with sqlite3.connect(root / "state_5.sqlite") as db:
        db.execute("CREATE TABLE threads(id,cwd,created_at,updated_at,archived,source)")
        db.execute(
            "INSERT INTO threads VALUES(?,?,?,?,?,?)", (UID, "/srv", 1, 2, 0, "cli")
        )
    log.unlink()
    write(root / "sessions" / "rollout-other.jsonl", event("assistant", "readable"))
    result = c.sync("test")
    assert result["status"] == "partial" and result["unavailable"] == 1
    assert c.status("test")["status"] == "partial"
    assert c.search("test", "readable") and len(c.messages("test", UID)) == 2


def test_cli():
    parsed = parser().parse_args(
        ["add", "--server-id", "lab", "--codex-dir", "/中文 profile"]
    )
    assert parsed.codex_dir == "/中文 profile"
    assert parser().parse_args(["sync-all"]).op == "sync-all"
