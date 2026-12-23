import hashlib
import json
import sqlite3

import pytest

from jarvis_connectors.local_agent_source import LocalAgentSource
from jarvis_connectors.local_agents import LocalAgents, service, sources
from jarvis_connectors.local_agents.__main__ import parser

ID = "11111111-1111-1111-1111-111111111111"
ORCA = "22222222-2222-2222-2222-222222222222"
CANARY = "PRIVATE_DIALOG_123456"


def write_claude(root):
    folder = root / ".claude/projects/-project"
    folder.mkdir(parents=True)
    f = folder / (ID + ".jsonl")

    def line(role, content, **opts):
        return json.dumps(
            {
                "sessionId": ID,
                "type": role,
                "message": {"role": role, "content": content},
                "timestamp": "2026-12-19T10:00:00Z",
                **opts,
            }
        )

    f.write_text(
        "\n".join(
            [
                line("user", CANARY),
                line("user", "meta", isMeta=True),
                line(
                    "assistant",
                    [
                        {"type": "thinking", "text": "secret"},
                        {"type": "tool_use", "text": "call"},
                    ],
                ),
                line("user", [{"type": "tool_result", "text": "result"}]),
                "{bad}",
                line("assistant", [{"type": "text", "text": "token=sample"}]),
                '{"partial"',
            ]
        )
    )
    return f


def write_orca(root, provider="claude"):
    f = root / "Library/Application Support/orca/agent-session-domain.db"
    f.parent.mkdir(parents=True)
    with sqlite3.connect(f) as db:
        db.executescript("""create table agent_session_records(session_id,adopted_native_id,record_json);
        create table journal_chat_state(session_id,epoch,last_activity_at);
        create table journal_items(session_id,epoch,ordinal,kind,message_role,root,hidden,subagent_row,payload_json);""")
        db.execute(
            "insert into agent_session_records values (?,?,?)",
            (ORCA, ID, json.dumps({"provider": provider, "title": CANARY})),
        )
        db.execute(
            "insert into journal_chat_state values (?,?,?)", (ORCA, 1, 1797695100000)
        )
        for pos, (epoch, role, hidden, child) in enumerate(
            [
                (0, "user", 0, 0),
                (1, "user", 1, 0),
                (1, "reasoning", 0, 0),
                (1, "assistant", 0, 1),
                (1, "assistant", 0, 0),
            ]
        ):
            db.execute(
                "insert into journal_items values (?,?,?,'message',?,1,?,?,?)",
                (
                    ORCA,
                    epoch,
                    pos,
                    role,
                    hidden,
                    child,
                    json.dumps(
                        {
                            "body": {
                                "role": role,
                                "blocks": [{"type": "text", "text": CANARY}],
                            }
                        }
                    ),
                ),
            )
    return f


def write_ag(root, name, available=True):
    d = root / ".gemini" / name
    d.mkdir(parents=True)
    with sqlite3.connect(d / "conversation_summaries.db") as db:
        db.executescript("""create table conversation_summaries(conversation_id,last_modified_time,workspace_uris,parent_conversation_id,title);
        create table conversations_fts(conversation_id,chunk_index,chunk_last_step,user_body,agent_body,user_step_byte_offsets,agent_step_byte_offsets);""")
        db.execute(
            "insert into conversation_summaries values(?,?,?,?,?)",
            (ID, "2026-12-19 10:00:00+00:00", '["file:///test%20folder"]', "", CANARY),
        )
        if available:
            db.execute(
                "insert into conversations_fts values(?,0,3,?,?,?,?)",
                (ID, "甲\n乙", CANARY, "[[0,0],[3,4]]", "[[1,0]]"),
            )
            db.execute(
                "insert into conversations_fts values(?,1,4,?,?,?,?)",
                (ID, "乙", "丙", "[[3,0]]", "[[4,0]]"),
            )


def test_claude_privacy_and_paging(tmp_path):
    write_claude(tmp_path)
    c = LocalAgents(tmp_path / "refs", tmp_path)
    c.sync()
    assert c.sync()["upserted"] == 0
    before = hashlib.sha256(c.path.read_bytes()).digest()
    first = c.read("claude", ID, limit=1, chars=3)
    assert first["messages"][0]["text"] == CANARY[:3]
    assert c.read("claude", ID, limit=1, skip=3)["messages"][0]["text"] == CANARY[3:]
    second = c.read("claude", ID, after=first["next"])
    assert [x["text"] for x in second["messages"]] == ["[redacted]"]
    assert second["skipped"]["malformed"] == 1
    assert before == hashlib.sha256(c.path.read_bytes()).digest()
    assert CANARY.encode() not in c.path.read_bytes()
    assert c.path.stat().st_mode & 0o077 == 0


def test_claude_desktop_alias_and_symlink(tmp_path):
    f = write_claude(tmp_path)
    (f.parent / (ORCA + ".jsonl")).symlink_to(f)
    d = tmp_path / "Library/Application Support/Claude-3p/claude-code-sessions/a/b"
    d.mkdir(parents=True)
    (d / ("local_" + ORCA + ".json")).write_text(
        json.dumps(
            {
                "sessionId": "local_" + ORCA,
                "cliSessionId": ID,
                "title": CANARY,
                "cwd": "/workspace",
            }
        )
    )
    c = LocalAgents(tmp_path / "refs", tmp_path)
    c.sync()
    assert len(c.search("claude", project="work")) == 1
    assert c.read("claude", "local_" + ORCA) == c.read("claude", ID)
    assert CANARY.encode() not in c.path.read_bytes()


def test_orca_alias_and_epoch(tmp_path):
    f = write_orca(tmp_path)
    write_claude(tmp_path)
    c = LocalAgents(tmp_path / "refs", tmp_path)
    c.sync()
    assert len(c.read("orca", ORCA)["messages"]) == 1
    assert c.read("claude", ID, via="orca") == c.read("orca", ORCA)
    a, b = [
        next(LocalAgentSource(kind, c).items(20, {})) for kind in ("claude", "orca")
    ]
    assert (
        a.meta["canonical_ref"] == b.meta["canonical_ref"] and not a.body and not b.body
    )
    assert CANARY.encode() not in c.path.read_bytes()
    with sqlite3.connect(f) as db:
        db.execute("update agent_session_records set adopted_native_id=null")
    with pytest.raises(ValueError, match="stale"):
        c.read("orca", ORCA)


def test_antigravity_offset_merge(tmp_path):
    write_ag(tmp_path, "antigravity")
    write_ag(tmp_path, "antigravity-cli", False)
    c = LocalAgents(tmp_path / "refs", tmp_path)
    c.sync()
    assert c.status("antigravity")["registered"] == 1
    assert c.search("antigravity")[0]["project"] == "/test folder"
    p = c.read("antigravity", ID, limit=2)
    r = c.read("antigravity", ID, after=p["next"])
    assert [x["text"] for x in p["messages"] + r["messages"]] == [
        "甲",
        CANARY,
        "乙",
        "丙",
    ]
    assert CANARY.encode() not in c.path.read_bytes()


def test_orca_fallback(tmp_path):
    write_orca(tmp_path, "antigravity")
    c = LocalAgents(tmp_path / "refs", tmp_path)
    c.sync()
    assert c.status("antigravity")["orca_only"] == 1
    assert c.read("antigravity", ID)["via"] == "orca"
    with pytest.raises(ValueError, match="native_unavailable"):
        c.read("antigravity", ID, via="native")


def test_no_body_no_claim(tmp_path):
    write_ag(tmp_path, "antigravity", False)
    c = LocalAgents(tmp_path / "refs", tmp_path)
    c.sync()
    assert not c.search("antigravity")
    assert len(c.search("antigravity", all_records=True)) == 1
    with pytest.raises(ValueError):
        c.read("antigravity", ID)


def test_missing_source_retains_snapshot(tmp_path):
    f = write_claude(tmp_path)
    write_orca(tmp_path, "codex")
    c = LocalAgents(tmp_path / "refs", tmp_path)
    c.sync()
    f.unlink()
    with pytest.raises(ValueError):
        c.sync()
    assert c.status("claude")["registered"] == 1
    with pytest.raises(ValueError):
        c.read("claude", ID)


def test_no_remote_target():
    assert service.config()["ProgramArguments"][-2:] == [
        "local_agents",
        "local-refresh",
    ]
    assert service.config()["StartInterval"] == 1200
    for kind in sources.PROVIDERS:
        with pytest.raises(SystemExit):
            parser(kind).parse_args(["sync", "--host", "remote"])


def test_independent_sync(tmp_path, monkeypatch):
    write_claude(tmp_path)
    write_orca(tmp_path)
    write_ag(tmp_path, "antigravity")
    c = LocalAgents(tmp_path / "refs", tmp_path)

    def block(_):
        pytest.fail("unexpected sibling scan")

    def timestamps():
        with c.open() as db:
            return dict(db.execute("select kind, at from checked"))

    for k in sources.PROVIDERS:
        others = set(sources.PROVIDERS) - {k}
        before = timestamps() if c.path.exists() else {}
        with monkeypatch.context() as m:
            for other in others:
                m.setattr(sources, other, block)
            c.sync(k)
            assert c.sync(k)["upserted"] == 0
        assert {a: b for a, b in timestamps().items() if a != k} == before
        for provider in timestamps():
            assert c.status(provider)["registered"] >= 1
    assert set(timestamps()) == set(sources.PROVIDERS)
    with pytest.raises(ValueError, match="invalid_source"):
        c.sync("unknown")
