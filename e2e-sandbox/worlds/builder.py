"""Build immutable synthetic templates and materialize independent Jarvis worlds."""

from __future__ import annotations

import argparse
import base64
import contextlib
import ctypes
import fcntl
import hashlib
import io
import itertools
import json
import os
import plistlib
import pwd
import re
import shutil
import socket
import sqlite3
import stat
import struct
import subprocess
import sys
import tempfile
import uuid
import wave
import zlib
from datetime import datetime, timedelta, timezone
from pathlib import Path

PRESETS = {
    "fresh": "First launch, no connected sources or first-pass authorization",
    "daily-rich": "Bilingual desktop, linked memories and ten synthetic source snapshots",
    "remote-cluster": "Three remote Codex profiles and a shared release board",
    "privacy-filter": "Six fail-closed sources and paired pending filter records",
    "edge-faults": "Quiet hours, Sunday month end, interrupted chat and quota recovery",
}
DEFAULT_PRESET = "daily-rich"
SUPPORT = Path("Library/Application Support/Jarvis")
PLIST = Path("Library/Preferences/local.jarvis.sandbox.plist")
NODES = {"gpu-1": "GPU Server", "dev-1": "Dev Server", "offline-1": "Offline Lab"}
FILTER_SOURCES = ["feishu", "wecom", "codex", "codex-remote", "gmail", "notion"]
TEMPLATE_HOME = Path("/__jarvis_synthetic_home__")
# A changed seed implementation invalidates cached templates, never existing worlds.
VERSION = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()[:16]
PERMISSIONS = frozenset(("notifications", "disk", "calendar", "accessibility", "microphone"))


def uid(label):
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "local.jarvis.sandbox/" + label)).upper()


def swift(at):
    """Foundation's default JSONEncoder uses 2001-01-01 00:00:00 UTC."""
    return at.timestamp() - 978307200


def iso(at):
    return at.astimezone(timezone.utc).isoformat(timespec="microseconds")  # noqa: UP017 - Python 3.9


def write(path, data):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if not isinstance(data, bytes):
        data = (json.dumps(data, ensure_ascii=False, sort_keys=True, indent=2) + "\n").encode()
    path.write_bytes(data)
    path.chmod(0o600)


@contextlib.contextmanager
def database(file, schema=""):
    file.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with contextlib.closing(sqlite3.connect(file)) as db, db:
        file.chmod(0o600)
        # Staged snapshots are disposable until published by rename.
        db.execute("PRAGMA journal_mode=MEMORY")
        db.execute("PRAGMA synchronous=OFF")
        db.execute("PRAGMA secure_delete=ON")  # Erase superseded absolute paths from free space.
        if schema:
            db.executescript(schema)
        yield db


def png():
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    pixels = b"".join(b"\0" + bytes((32, 80 + y * 2, 184)) * 64 for y in range(64))
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">2I5B", 64, 64, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(pixels))
        + chunk(b"IEND", b"")
    )


def wav():
    buf = io.BytesIO()
    with wave.open(buf, "wb") as audio:
        audio.setparams((1, 2, 16000, 0, "NONE", ""))
        audio.writeframes(bytes(32000))
    return buf.getvalue()


# A one-second blue 64x48 H.264 test card, no sound. No runtime encoder needed.
MP4 = base64.b64decode(
    "AAAAHGZ0eXBpc281AAACAGlzbzVpc282bXA0MQAAAsNtb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAAAAABAAAB"
    "AAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAACAAAB6nRyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQAAAAAA"
    "AAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAQAAAADAAAAAAAYZtZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAAEAA"
    "AAAAAFXEAAAAAAAtaGRscgAAAAAAAAAAdmlkZQAAAAAAAAAAAAAAAFZpZGVvSGFuZGxlcgAAAAExbWluZgAAABR2bWhk"
    "AAAAAQAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAAA8XN0YmwAAAClc3RzZAAAAAAA"
    "AAABAAAAlWF2YzEAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAQAAwAEgAAABIAAAAAAAAAAEMTGF2YyBsaWJ4MjY0AAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAY//8AAAAvYXZjQwFCwAr/4QAXZ0LACtkEewEQAAADABAAAAMAgPEiZIABAAVoy4PLIAAA"
    "ABBwYXNwAAAAAQAAAAEAAAAQc3R0cwAAAAAAAAAAAAAAEHN0c2MAAAAAAAAAAAAAABRzdHN6AAAAAAAAAAAAAAAAAAAA"
    "EHN0Y28AAAAAAAAAAAAAAChtdmV4AAAAIHRyZXgAAAAAAAAAAQAAAAEAAAAAAAAAAAAAAAAAAAA9dWR0YQAAADVtZXRh"
    "AAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAAAhpbHN0AAAAeG1vb2YAAAAQbWZoZAAAAAAAAAAB"
    "AAAAYHRyYWYAAAAcdGZoZAACADgAAAABAAAQAAAAACEBAQAAAAAAFHRmZHQBAAAAAAAAAAAAAAAAAAAodHJ1bgAAAgUA"
    "AAAEAAAAgAIAAAAAAAAhAAAACgAAAAoAAAAKAAAAR21kYXQAAAAdZYiEBLxGKAAJYccAASRI4AAj9ycnJ111111114AA"
    "AAAGQZo4CXjYAAAABkGaVAI+NgAAAAZBmmAQ8bAAAABDbWZyYQAAACt0ZnJhAQAAAAAAAAEAAAAAAAAAAQAAAAAAAAAA"
    "AAAAAAAAAt8BAQEAAAAQbWZybwAAAAAAAABD"
)


def seed_memory(root, now):
    # (native category, native state index, title, evidence, first field, related rows)
    # Notes and preferences are knowledge states 0 and 3, not MemoryCategory cases.
    rows = [
        ("people", 2, "林晓 · Alice", "负责海图的交互设计，周二前确认移动版。", "Design lead", [3]),
        ("people", 4, "Noah Chen", "Reviews GPU runs and shares regression plots.", "ML collaborator", [4]),
        ("people", 2, "方宁", "组织每周产品评审，收集客户反馈。", "Product lead", [3, 5]),
        (
            "projects",
            1,
            "海图 Atlas",
            "完成离线数据导出。下一步是验证时区。",
            "CSV export with local times",
            [6, 9],
        ),
        ("projects", 2, "Lighthouse", "Waiting for a clean latency baseline.", "P95 < 120 ms", [7]),
        ("projects", 0, "访谈计划", "准备三位试用者的提问大纲。", "记录三种工作流", [8]),
        ("tasks", 1, "核对 Atlas 时区", "把本地时间和 UTC 样本发给 Alice。", "林晓", [0]),
        ("tasks", 2, "Review latency plot", "Compare the GPU and development hosts.", "Noah", [1]),
        ("tasks", 4, "完成访谈提纲", "已发给方宁，等待排期。", "方宁", [2]),
        ("knowledge", 0, "Time zone notes", "Store UTC. Format only at the UI boundary.", "Atlas export", []),
        ("knowledge", 3, "周报偏好", "先写结论，再列三条证据。", "Weekly reviews", []),
        ("knowledge", 3, "Meeting preference", "Leave ten minutes between meetings.", "Scheduling", []),
        ("life", 1, "周末骑行", "周日早晨沿江骑行。", "滨江路线", []),
        ("life", 0, "私人备忘", "私人测试标记 PINE-47，仅用于范围校验。", "个人日记", []),
        ("knowledge", 0, "Retired Atlas v1", "The old export format is archived.", "Legacy notes", []),
    ]
    records = []
    for i, (category, state, title, body, field, links) in enumerate(rows):
        updated = swift(now - timedelta(hours=i + 1))
        record = {
            "id": uid("memory/" + str(i)),
            "category": category,
            "state": state,
            "title": title,
            "body": body,
            "updated": updated,
            "source": "Jarvis",
            "isPrivate": i == 13,
            "fields": {"0": field},
            "links": [uid("memory/" + str(j)) for j in links],
            "pinned": i == 3,
            "dreamManaged": False,
        }
        if i == 14:
            record["frozenAt"] = updated
        records.append(record)
    write(root / "memory/library-v1.json", records)


def seed_desktop(home, now, preset):
    root = home / SUPPORT
    write(
        home / PLIST,
        plistlib.dumps(
            {
                "userName": "江岚 · Lan",
                "jarvis.home.access.v1": "full",
                "jarvis.voice.engine.v1": "codex",
                "jarvis.voice.codexModel.v1": "gpt-6.3-astra",
                "jarvis.voice.codexVoice.v1": "marin",
                "jarvis.dream.notifications.enabled.v1": True,
                **{
                    "jarvis.tour." + page + ".v1": "finished"
                    for page in ("jarvis", "memory", "connectors", "work")
                },
            }
        ),
    )
    write(root / "desktop/github-profile-v1.plist", plistlib.dumps({"login": "lan-sandbox", "png": png()}))
    # WorkAccount itself is transient and queried via the simulator's account/read RPC.
    write(
        home / ".codex/sandbox-account.json",
        {
            "signedIn": True,
            "type": "chatgpt",
            "email": "sandbox@example.invalid",
            "planType": "plus",
        },
    )
    conversations = [
        ("Atlas 导出验收", "帮我梳理今天的验收项。", "先核对 UTC 样本，再请 Alice 确认移动端表头。"),
        ("Latency baseline", "Which run should we keep?", "Keep run 42. Run 43 used a different batch size."),
        (
            "周报 · Weekly",
            "Summarize the interview plan in Chinese.",
            "提纲已发给方宁，下周确认三位试用者的时间。",
        ),
    ]
    if preset == "edge-faults":
        conversations.append(("后台任务 · Waiting", "继续汇总尚未完成的延迟测试。", None))
    chats = []
    for i, (title, prompt, answer) in enumerate(conversations):
        start = swift(now - timedelta(hours=4 - i))
        entries = [{"id": uid(title + "/q"), "user": True, "text": prompt, "time": start, "contextCount": 0}]
        if answer:
            entries.append(
                {
                    "id": uid(title + "/a"),
                    "user": False,
                    "text": answer,
                    "time": start + 10,
                    "contextCount": 2,
                    "provider": "codex",
                    "model": "gpt-6.3-astra",
                }
            )
        chats.append({"id": uid(title), "customTitle": title, "entries": entries})
    tomorrow = (now + timedelta(days=1)).replace(hour=9, minute=0)
    todos = [
        {"id": uid("timezone"), "text": "核对 Atlas 时区", "priority": True, "due": swift(tomorrow)},
        {"id": uid("plot"), "text": "Review latency plot", "priority": True, "due": swift(tomorrow) + 3600},
        {"id": uid("interview"), "text": "完成访谈提纲", "priority": False, "finished": swift(now) - 4800},
    ]
    midnight = now.replace(hour=0, minute=0, second=0, microsecond=0)
    desk = {
        "chats": chats,
        "todos": [dict(t, created=swift(now) - 86400) for t in todos],
        "notes": {str(int(midnight.timestamp())): "访谈提纲已完成。明天检查导出的时区。"},
    }
    if preset == "remote-cluster":
        seed_team(root, chats[0], now)
    write(root / "desktop/desk-v1.json", desk)
    for kind, day, body in [
        (
            "review",
            now,
            "今天完成访谈提纲。\n## Atlas\n移动版表头待确认。\n## Tomorrow\nCheck the UTC sample.",
        ),
        (
            "weekly",
            now - timedelta(days=now.weekday() + 1),
            "Atlas entered review.\n## Progress\nExport works offline.\n## 下周\n复测 Lighthouse 延迟。",
        ),
    ]:
        write(
            root / f"desktop/briefings-v1/{day.date()}-{kind}.json",
            {"id": uid(kind), "generated": swift(day), "body": body},
        )
    write(
        root / "dreaming/setup-v1.json",
        {
            "stage": "authorized",
            "days": 30,
            "chosenAt": swift(now) - 604800,
            "runID": uid("first-pass"),
            "completedNotice": True,
        },
    )
    first_end = swift(now) - 604800
    first_start = first_end - 30 * 86400
    write(
        root / "dreaming/initial-v1.json",
        {
            "start": first_start,
            "end": first_end,
            "status": "completed",
            "sources": ["feishu", "gmail"],
            "unavailable": [],
            "excluded": [],
            "undated": {},
            "counts": {"feishu": 2, "gmail": 1},
            "clipped": 0,
            "seen": [],
            "created": {},
            "todos": 0,
            "conflicts": 0,
            "pages": 1,
            "processed": 3,
        },
    )
    cutoff = swift(now.replace(hour=now.hour // 2 * 2, minute=0, second=0, microsecond=0))
    entry = {
        "id": uid("pass"),
        "stage": "increment",
        "start": cutoff - 7200,
        "end": cutoff,
        "saved": cutoff,
        "replay": False,
        "sources": {"feishu": 1, "gmail": 1},
        "unavailable": [],
        "clipped": 0,
        "moments": [],
        "summary": "Atlas is ready for review.",
        "inserted": [],
        "updated": [],
        "frozen": 0,
        "addedTodos": 0,
        "changedTodos": 0,
        "preserved": 0,
        "linked": 0,
        "checked": [],
        "trace": {"tools": [], "tokensIn": 320, "tokensOut": 66, "retries": 0},
    }
    history = {
        "entries": [entry],
        "messages": [],
        "seen": {},
        # DreamRuntime.advance rejects an existing cursor without the initial pass anchor.
        "initialStart": first_start,
        "nextDaily": swift(midnight),
        "cursor": cutoff,
        "scanCounts": entry["sources"],
        "scanMissing": [],
        "dailyRevisions": {},
        "feedback": {},
        "attentionCursor": entry["id"],
    }
    if preset == "edge-faults":
        # Future cards are ignored until their timestamp by pendingNighttimeAttention.
        history.update(
            lastError="quota_exhausted",
            pendingCount=2,
            retry={"code": "quota_exhausted", "count": 1, "next": swift(now) + 900},
            attention=[],
        )
        for i, at in enumerate([now.replace(hour=23, minute=30), tomorrow.replace(hour=1, minute=45)]):
            todo = todos[i]
            note = {
                "id": uid("note/" + str(i)),
                "at": swift(at),
                "kind": "suggestion",
                "title": todo["text"],
                "text": "请在晨会前确认。",
                "todo": todo["id"],
                "refs": [],
                "replay": False,
            }
            history["messages"].append(note)
            history["attention"].append(
                {
                    "id": "focus-" + uid(str(i)),
                    "at": swift(at),
                    "created": [todo["id"]],
                    "due": [todo["id"]],
                    "notes": [note["id"]],
                    "replay": False,
                }
            )
        # Pending is an in-memory UUID in JarvisStore, never a serialized desk field.
        write(
            root / "fixtures/background-chat.json",
            {
                "chatId": chats[-1]["id"],
                "send": {"text": conversations[-1][1], "newChat": True},
                "agents": {"mode": "sim", "fault": "slow"},
                "navigate": {"section": "memory"},
            },
        )
        write(root / "connectors/faults/truncated.json.part", b'{"source":"gmail","payload":')
        write(root / "connectors/faults/corrupt.sqlite3.part", b"SQLite format 3\x00broken")
    write(root / "dreaming/history-v1.json", history)


def seed_connectors(home, now):
    root = home / SUPPORT
    # Keep the local receipts readable without scheduling production readers on launch.
    sources = FILTER_SOURCES + ["github", "calendar", "just-press-record", "wechat"]
    write(root / "jarvis/timing-v1.json", {key: {"enabled": True, "minutes": 0} for key in sources})
    at = now - timedelta(minutes=18)
    stamp, ms = iso(at), int(at.timestamp() * 1000)
    status = {"ok": True, "last_ok": stamp, "time": stamp}
    with database(
        root / "connectors/records.sqlite3",
        """
        CREATE TABLE records(source TEXT,id TEXT,stamp TEXT,payload TEXT,PRIMARY KEY(source,id));
        CREATE TABLE notion_edits(source TEXT,id TEXT,stamp TEXT,payload TEXT,PRIMARY KEY(source,id,stamp));
        CREATE TABLE snapshot_options(source TEXT PRIMARY KEY,options TEXT);
        CREATE TABLE state(source TEXT PRIMARY KEY,account TEXT,last_ok TEXT,last_error TEXT,window INTEGER);
        CREATE TABLE snapshot_order(generation INTEGER PRIMARY KEY AUTOINCREMENT,source TEXT UNIQUE,
                                    started INTEGER NOT NULL,finished INTEGER NOT NULL DEFAULT 0);
    """,
    ) as db:
        for source, title, body, actor in [
            (
                "gmail",
                "Atlas release checklist",
                "Please send the time zone sample before stand-up.",
                "Alice",
            ),
            ("notion", "访谈提纲 v2", "先让受访者演示日常流程，再提问。", "方宁"),
            ("calendar", "Atlas stand-up", "10:00, Room 2 · export review", "Lan"),
        ]:
            key = source + ":default"
            item = {
                "id": uid(source),
                "title": title,
                "body": body,
                "actor": actor,
                "url": "",
                "updated": stamp,
                "meta": {"mine": source != "gmail"},
            }
            db.execute("INSERT INTO state VALUES(?,?,?,NULL,30)", (key, "lan@example.invalid", stamp))
            db.execute("INSERT INTO snapshot_options VALUES(?,?)", (key, "{}"))
            db.execute("INSERT INTO records VALUES(?,?,?,?)", (key, item["id"], stamp, json.dumps(item)))
            if source != "calendar":
                write(root / f"connectors/connections/{key}.ref", uuid.UUID(uid(key)).hex.encode())
    write(
        root / "feishu/settings.json",
        {"app": "sandbox", "user": "lan", "include": ["atlas"], "exclude": [], "scope": "selected"},
    )
    write(root / "feishu/status.json", status)
    with database(
        root / "feishu/messages.sqlite3",
        """
        CREATE TABLE account(uid TEXT PRIMARY KEY);
        CREATE TABLE chats(id TEXT PRIMARY KEY,name TEXT,mode TEXT,external INTEGER,active INTEGER,
                           synced INTEGER DEFAULT 0,members INTEGER DEFAULT 0,error TEXT);
        CREATE TABLE people(id TEXT PRIMARY KEY,name TEXT);
        CREATE TABLE messages(id TEXT PRIMARY KEY,chat TEXT,ts INTEGER,updated INTEGER,sender TEXT,mine INTEGER,
                              kind TEXT,text TEXT,deleted INTEGER,parent TEXT,thread TEXT);
        CREATE TABLE checked(id TEXT PRIMARY KEY,at INTEGER);
        CREATE TABLE quotes(wrapper TEXT,ref TEXT,ts INTEGER,sender TEXT,kind TEXT,text TEXT,PRIMARY KEY(wrapper,ref));
        INSERT INTO account VALUES('lan');
        INSERT INTO chats VALUES('atlas','Atlas 海图','group',0,1,1,2,NULL);
        INSERT INTO people VALUES('alice','林晓'),('lan','江岚');
    """,
    ) as db:
        db.execute("INSERT INTO checked VALUES('atlas',?)", (ms,))
        db.executemany(
            "INSERT INTO messages VALUES(?,'atlas',?,?,?,?,'text',?,0,NULL,NULL)",
            [
                ("atlas-1", ms - 60000, ms - 60000, "alice", 0, "导出时间显示的是 UTC 还是本地时间？"),
                ("atlas-2", ms, ms, "lan", 1, "本地时间，明天再核对一次。"),
            ],
        )
    write(root / "wecom/receipt.json", {"scope": "todo,sessions", "count": 1, "date": swift(at)})
    with database(
        root / "wecom/snapshot.sqlite3",
        """
        CREATE TABLE events(id TEXT PRIMARY KEY,ts INTEGER,mine INTEGER,title TEXT,body TEXT);
        CREATE TABLE binding(account TEXT);
        INSERT INTO binding VALUES('sandbox-wecom');
    """,
    ) as db:
        db.execute(
            "INSERT INTO events VALUES('interview',?,0,'方宁 · 试用访谈','收到提纲，下周约时间。')", (ms,)
        )
    write(root / "github/settings.json", {"uid": "42", "login": "lan-sandbox", "ids": ["71"]})
    write(root / "github/status.json", status)
    with database(
        root / "github/events.sqlite3",
        """
        CREATE TABLE account(uid TEXT PRIMARY KEY);
        CREATE TABLE repos(id TEXT PRIMARY KEY,name TEXT,private INTEGER,branch TEXT,tip TEXT,
                           active INTEGER,last_ok INTEGER,last_attempt INTEGER,error TEXT,commit_check INTEGER);
        CREATE TABLE events(repo TEXT,id TEXT,kind TEXT,ts INTEGER,updated INTEGER,actor TEXT,actor_id TEXT,
                            mine INTEGER,number INTEGER,parent TEXT,title TEXT,body TEXT,url TEXT,state TEXT,
                            partial INTEGER,PRIMARY KEY(repo,id));
        INSERT INTO account VALUES('42');
    """,
    ) as db:
        db.execute("INSERT INTO repos VALUES('71','demo/atlas',0,'main','abc1234',1,?,?,NULL,1)", (stamp, ms))
        db.execute(
            """INSERT INTO events VALUES('71','pr-17','pull_request',?,?,'noah','17',0,17,NULL,
                   'Add CSV export','Test UTC+8 and DST before merging.','https://example.invalid/pr/17','open',0)""",
            (ms, ms),
        )
    write(root / "just-press-record/status.json", dict(status, processed=1, errors=[]))
    folder = TEMPLATE_HOME / "Recordings"
    write(
        root / "just-press-record/settings.json",
        {
            "folder": str(folder),
            "notes": "Atlas",
            "memoryHints": False,
            "memoryAccess": "off",
            "memoryGrant": uid("recorder"),
        },
    )
    write(home / "Recordings/Atlas.wav", wav())
    with database(
        root / "just-press-record/events.sqlite3",
        """
        CREATE TABLE recordings(id TEXT PRIMARY KEY,source TEXT,archive TEXT,stamp INTEGER,basis TEXT,duration REAL,
                                progress REAL DEFAULT 0,scene TEXT DEFAULT 'unknown',done INTEGER DEFAULT 0);
        CREATE TABLE lines(id TEXT PRIMARY KEY,recording TEXT,ts INTEGER,end_ts INTEGER,start REAL,end REAL,
                           speaker TEXT,kind TEXT,body TEXT);
        CREATE TABLE chunks(recording TEXT,start REAL,end REAL,scene TEXT,rate REAL,model TEXT,PRIMARY KEY(recording,start));
        CREATE TABLE memory_queue(token TEXT PRIMARY KEY,line TEXT NOT NULL,change TEXT NOT NULL);
        CREATE TABLE origins(path TEXT PRIMARY KEY,size INTEGER,mtime INTEGER,sha TEXT);
    """,
    ) as db:
        db.execute(
            "INSERT INTO recordings VALUES('rec1',?,NULL,?,'filename',1,1,'meeting',1)",
            (str(folder / "Atlas.wav"), ms),
        )
        db.execute(
            "INSERT INTO lines VALUES('line1','rec1',?,?,0,1,'我','speech','明天展示 Atlas。')",
            (ms, ms + 1000),
        )
    # Plain export fixture only. Never install or implicitly authorize an external reader.
    write(root / "wechat/status.json", dict(status, sessions=1, messages=1))
    export = root / "wechat/snapshot"
    peer = "wxid_demo_alice"
    with database(
        export / "contact/contact.db",
        """
        CREATE TABLE contact(username TEXT,remark TEXT,nick_name TEXT,delete_flag INTEGER,verify_flag INTEGER);
    """,
    ) as db:
        db.execute("INSERT INTO contact VALUES(?,'林晓','Alice',0,0)", (peer,))
    table = "Msg_" + hashlib.md5(peer.encode(), usedforsecurity=False).hexdigest()
    with database(
        export / "message/message_0.db",
        f"""
        CREATE TABLE Name2Id(user_name TEXT,is_session INTEGER);
        CREATE TABLE {table}(local_id INTEGER,server_id INTEGER,create_time INTEGER,real_sender_id INTEGER,
                             local_type INTEGER,message_content TEXT);
    """,
    ) as db:
        db.execute("INSERT INTO Name2Id VALUES(?,1)", (peer,))
        db.execute(f"INSERT INTO {table} VALUES(1,701,?,1,1,'周日骑行还按原计划吗？')", (ms // 1000,))


def seed_team(root, chat, now):
    group = {
        "id": uid("team"),
        "name": "Atlas · Release",
        "owner": chat["id"],
        "runtimeID": "team-" + uid("board"),
    }
    chat["peerGroup"] = group
    folder = root / "desktop/work-history-v1"
    recent = []
    for node in ("gpu-1", "dev-1"):
        member = uid("member/" + node)
        label = NODES[node] + " · Atlas"
        line = {
            "mine": False,
            "sentAt": swift(now) - 600,
            "text": "Ready to compare run 42." if node == "gpu-1" else "导出测试已通过，等待基准线。",
        }
        current = {"address": member, "lines": [line], "context": [], "output": [], "peerGroup": group}
        recent.append(
            {
                "id": member,
                "title": label,
                "agent": "codex",
                "cli": False,
                "time": line["sentAt"],
                "groupIndexed": True,
                "peerGroup": group,
            }
        )
        write(
            folder / (member + ".json"),
            {
                "provider": "codex",
                "cli": False,
                "current": current,
                "others": {},
                "remoteServerID": uid(node),
                "remoteDirectory": str(node_dir(node)),
                "displayName": label,
            },
        )
    write(folder / "index.json", recent)


def node_dir(node):
    return TEMPLATE_HOME / "remote-nodes" / node / "codex-home"


def seed_codex(home, now, cluster):
    root = home / SUPPORT
    at = now - timedelta(minutes=22)
    stamp, ms = iso(at), int(at.timestamp() * 1000)
    text = "Check the Atlas export against our UTC sample."
    item = {"type": "userMessage", "content": [{"type": "text", "text": text}]}

    def profile(path, thread):
        with database(
            path / "thread_history_1.sqlite",
            """
            CREATE TABLE thread_items(thread_id TEXT,rollout_ordinal INTEGER,item_type TEXT,
                                      created_at_ms INTEGER,item_json TEXT,PRIMARY KEY(thread_id,rollout_ordinal));
        """,
        ) as db:
            db.execute(
                "INSERT INTO thread_items VALUES(?,0,'userMessage',?,?)", (thread, ms, json.dumps(item))
            )

    profile(home / ".codex", uid("local"))
    (home / "Projects/Atlas").mkdir(parents=True)
    with database(
        root / "codex/refs.sqlite3",
        """
        CREATE TABLE threads(host TEXT,id TEXT,cwd TEXT,created INTEGER,updated INTEGER,archived INTEGER,
            subagent INTEGER,rollout TEXT,bytes INTEGER,history TEXT,resolved INTEGER,PRIMARY KEY(host,id)) WITHOUT ROWID;
        CREATE TABLE runs(host TEXT PRIMARY KEY,at TEXT,empty_orca INTEGER,has_state INTEGER,
                          has_orca INTEGER,has_history INTEGER) WITHOUT ROWID;
        CREATE TABLE links(host TEXT,session TEXT,id TEXT,journal TEXT,PRIMARY KEY(host,session)) WITHOUT ROWID;
        CREATE TABLE files(host TEXT,path TEXT,provider TEXT,bytes INTEGER,PRIMARY KEY(host,path)) WITHOUT ROWID;
    """,
    ) as db:
        db.execute("INSERT INTO runs VALUES('local',?,1,0,0,1)", (stamp,))
        db.execute(
            "INSERT INTO threads VALUES('local',?,?,?,?,0,0,NULL,0,?,1)",
            (
                uid("local"),
                str(TEMPLATE_HOME / "Projects/Atlas"),
                ms,
                ms,
                str(TEMPLATE_HOME / ".codex/thread_history_1.sqlite"),
            ),
        )
    profiles = []
    with database(
        root / "codex-remote/store.sqlite3",
        """
        CREATE TABLE servers(server_id TEXT PRIMARY KEY,label TEXT,ssh_host TEXT,ssh_port INTEGER,ssh_user TEXT,
            identity_file TEXT,proxy_jump TEXT,codex_dir TEXT,resolved_dir TEXT,enabled INTEGER,last_ok TEXT,last_error TEXT);
        CREATE TABLE threads(server_id TEXT,id TEXT,cwd TEXT,created INTEGER,updated INTEGER,archived INTEGER,
            subagent INTEGER,rollout TEXT,bytes INTEGER,PRIMARY KEY(server_id,id));
        CREATE TABLE messages(server_id TEXT,thread_id TEXT,ordinal INTEGER,role TEXT,at_ms INTEGER,text TEXT,
            content_hash TEXT,PRIMARY KEY(server_id,thread_id,ordinal));
        CREATE TABLE files(server_id TEXT,ref_id TEXT,thread_id TEXT,remote_path TEXT,provider TEXT,bytes INTEGER,
            mtime_ms INTEGER,uri TEXT,PRIMARY KEY(server_id,ref_id));
        CREATE TABLE runs(server_id TEXT PRIMARY KEY,at TEXT,cursor_ms INTEGER,threads INTEGER,messages INTEGER,
            files INTEGER,status TEXT);
        CREATE TABLE bindings(server_id TEXT PRIMARY KEY,epoch TEXT,identity TEXT);
        CREATE TABLE cursors(server_id TEXT,thread_id TEXT,mtime_ns INTEGER,max_ordinal INTEGER,PRIMARY KEY(server_id,thread_id));
    """,
    ) as db:
        for index, node in enumerate(NODES if cluster else ["gpu-1"]):
            sid, thread = uid(node), uid("thread/" + node)
            path = str(node_dir(node))
            codex = home / node_dir(node).relative_to(TEMPLATE_HOME)
            profile(codex, thread)
            offline = node == "offline-1"
            port = 22001 + index
            # A non-string Swift dictionary key encodes as an alternating key/value array.
            profiles.append(
                {
                    "id": sid,
                    "label": NODES[node],
                    "sshAlias": "",
                    "hostname": "127.0.0.1",
                    "port": port,
                    "username": "sandbox",
                    "identityFile": "",
                    "proxyJump": "",
                    "defaultWorkDir": path,
                    "codexDataDir": path,
                    "resolvedCodexHome": path,
                    "sshEnabled": True,
                    "syncRemoteCodex": True,
                    "allowWorkChat": True,
                    "allowWorkTerminal": True,
                    "allowCollaboration": True,
                    "contact": "offline" if offline else "live",
                    "lastVerifiedAt": swift(at),
                    "serverInstanceID": uid("instance/" + node),
                    "runtimeHostID": node,
                    "detectedAgents": ["codex", {"installed": True, "login": "sandbox", "version": "1.0"}],
                }
            )
            db.execute(
                "INSERT INTO servers VALUES(?,?,'127.0.0.1',?,'sandbox','','',?,?,?,?,?)",
                (sid, NODES[node], port, path, path, int(not offline), stamp, None),
            )
            db.execute(
                "INSERT INTO bindings VALUES(?,?,?)", (sid, uid("epoch/" + node), uid("instance/" + node))
            )
            db.execute("INSERT INTO threads VALUES(?,?,?,?,?,0,0,NULL,0)", (sid, thread, path, ms, ms))
            digest = hashlib.sha256(json.dumps(["user", ms, text]).encode()).hexdigest()
            db.execute("INSERT INTO messages VALUES(?,?,0,'user',?,?,?)", (sid, thread, ms, text, digest))
            if cluster:
                for filename, data in [("sample.png", png()), ("sample.wav", wav()), ("sample.mp4", MP4)]:
                    relative = Path("attachments") / thread / "Atlas 验收 样本" / filename
                    write(codex / relative, data)
                    os.utime(codex / relative, (ms / 1000, ms / 1000))
                    ref = hashlib.sha256(str(relative).encode()).hexdigest()
                    db.execute(
                        "INSERT INTO files VALUES(?,?,?,?,'codex',?,?,?)",
                        (
                            sid,
                            ref,
                            thread,
                            str(node_dir(node) / relative),
                            len(data),
                            ms,
                            f"jarvis-remote://{sid}/{ref}",
                        ),
                    )
    if cluster:
        write(root / "remote/hosts-v1.json", profiles)
        write(root / "remote-hosts.json", profiles)


def seed_filter(root):
    cfg = {
        "enabled": True,
        "host": "127.0.0.1",
        "port": 47890,
        "policy_version": "p1",
        "enabled_sources": FILTER_SOURCES,
        "timeout_seconds": 3,
        "fail_closed": True,
        "max_batch_records": 256,
        "max_batch_bytes": 1048576,
    }
    write(root / "filter/config-v1.json", cfg)
    write(root / "filter-config.json", cfg)
    with database(
        root / "filter/decisions-v1.sqlite3",
        """
        CREATE TABLE decisions(scope TEXT,policy TEXT,record_id TEXT,content_hash TEXT,keep INTEGER,decided_at TEXT,
                               PRIMARY KEY(scope,policy,record_id));
        CREATE TABLE receipts(scope TEXT,policy TEXT,batch_id TEXT,signature TEXT,decided_at TEXT,
                              PRIMARY KEY(scope,policy,batch_id));
    """,
    ):
        pass
    # Keep unfiltered inputs out of the durable, searchable connector snapshots.
    for source in FILTER_SOURCES:
        batch = []
        for i, text in enumerate(["Atlas review starts at 10:00.", "绝密 PRIVATE_DEMO · 工资测试"]):
            batch.append(
                {
                    "id": uid(source + str(i)),
                    "source": source,
                    "rev": "1",
                    "record_type": "message",
                    "payload": {"sender": "Alice", "text": text, "sensitive": bool(i)},
                }
            )
        wire = "".join(
            json.dumps(row, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n" for row in batch
        )
        write(root / f"filter/pending/{source}.jsonl", wire.encode())


def worlds_root():
    default = Path.home() / "Library/Application Support/JarvisSandbox/worlds"
    raw = Path(os.environ.get("JARVIS_SANDBOX_ROOT") or default).expanduser()
    homes = {Path.home(), Path(pwd.getpwuid(os.getuid()).pw_dir)}

    def validate(candidate):
        if candidate in homes or candidate == Path("/"):
            raise ValueError("Use a dedicated worlds directory")
        if any(char in str(candidate) for char in (":", "\n", "\r")):
            raise ValueError("The sandbox path must be usable in PATH and command lines")
        # Guard case-insensitive APFS paths, including aliases into a production profile.
        for home in homes:
            for blocked in (home / SUPPORT, home / ".codex"):
                location = str(candidate).casefold() + "/"
                protected = str(blocked).casefold() + "/"
                if location.startswith(protected) or protected.startswith(location):
                    raise ValueError("Production profiles cannot be used as sandbox roots")

    validate(Path(os.path.abspath(raw)))
    root = raw.resolve()
    validate(root)
    return root


def templates_root():
    root = worlds_root()
    return root / ".templates" if os.getenv("JARVIS_SANDBOX_ROOT") else root.parent / "templates"


def world_path(name):
    if not re.fullmatch(r"[\w][\w.-]{0,95}", name):
        raise ValueError(
            "Use 1–96 letters, digits, underscores, dots or hyphens starting with a word character"
        )
    path = worlds_root() / name
    if path.is_symlink():
        raise ValueError(f"Refusing symlink for world {name}")
    return path


def _directory(path):
    if path.is_symlink():
        raise ValueError(f"Refusing symlink at {path}")
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    return path


@contextlib.contextmanager
def locked():
    """Serialize publication and lease acquisition, without a persistent lock file."""
    fd = os.open(_directory(worlds_root()), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def read_json(file, *, limit=1 << 20):
    """Read a small sandbox-owned manifest without following links or waiting on pipes."""
    try:
        with os.fdopen(os.open(file, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW), "rb") as src:
            props = os.fstat(src.fileno())
            if not stat.S_ISREG(props.st_mode) or props.st_nlink != 1 or props.st_uid != os.getuid():
                raise ValueError(f"Invalid manifest file: {file.name}")
            raw = src.read(limit + 1)
            if len(raw) > limit:
                raise ValueError(f"Manifest too large: {file.name}")
            return json.loads(raw)
    except RecursionError as exc:
        raise ValueError(f"Invalid manifest: {file.name}") from exc


def metadata(world, *, name=None):
    for path in (world, world / "world.json", world / "tmp", world / "home"):
        if path.is_symlink():
            raise ValueError(f"Refusing symlink at {path}")
    if not (world / "world.json").is_file():
        raise ValueError(f"No sandbox world named {world.name}")
    info = read_json(world / "world.json")
    if (
        not isinstance(info, dict)
        or info.get("name") != (name or world.name)
        or not isinstance(info.get("preset"), str)
        or info["preset"] not in PRESETS
        or not isinstance(info.get("default_permissions"), dict)
        or set(info["default_permissions"]) != PERMISSIONS
        or not all(type(value) is bool for value in info["default_permissions"].values())
        or not isinstance(info.get("created_at"), str)
        or not isinstance(info.get("description"), str)
        or (info.get("default_clock_iso") is not None and not isinstance(info["default_clock_iso"], str))
        or type(info.get("temporary", False)) is not bool
        or (
            "world_id" in info
            and (not isinstance(info["world_id"], str) or not re.fullmatch("[0-9a-f]{32}", info["world_id"]))
        )
        or ("world_id" not in info and info["description"] != PRESETS[info["preset"]])
        or (info.get("temporary") and not info.get("world_id"))
        or not (world / "home").is_dir()
        or not (world / "tmp").is_dir()
    ):
        raise ValueError(f"Invalid world {world.name}")
    return info


def running(world):
    """Protect CLI-owned runs and separately launched app/sandboxd processes."""
    fd = os.open(world / "tmp", os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    finally:
        os.close(fd)
    for filename in ("launcher.json", "app-control.json", "sandboxd.json"):
        path = world / "tmp" / filename
        if path.is_symlink():
            raise ValueError(f"Refusing symlink at {path}")
        if not path.exists():
            continue
        try:
            data = read_json(path)
            if not isinstance(data, dict) or type(data.get("pid")) is not int or data["pid"] <= 1:
                return True
            if filename != "launcher.json" and (
                type(data.get("port")) is not int or not 0 < data["port"] < 65536
            ):
                return True
            try:
                os.kill(data["pid"], 0)
                return True
            except ProcessLookupError:
                pass
            port = data.get("port")
            if isinstance(port, int) and 0 < port < 65536:
                with socket.socket() as probe:
                    probe.settimeout(0.2)
                    if probe.connect_ex(("127.0.0.1", port)) == 0:
                        return True
        except FileNotFoundError:
            continue  # The service removed its own manifest during shutdown.
        except (ValueError, OSError, OverflowError):
            return True  # Incomplete ownership information. Never guess when deleting.
    return False


def _stopped(world):
    meta = metadata(world)
    if running(world):
        raise ValueError(f"World {world.name} is running. Stop it first.")
    return meta


def _template(preset):
    if preset not in PRESETS:
        raise ValueError(f"Unknown preset {preset!r}")
    cache = _directory(templates_root())
    folder = cache / preset
    if folder.is_symlink():
        raise ValueError("Invalid template")
    if folder.exists():
        version = folder / ".version"
        if (
            version.is_symlink()
            or not version.is_file()
            or version.stat().st_size != 16
            or not re.fullmatch("[0-9a-f]{16}", version.read_text())
            or (folder / "home").is_symlink()
            or not (folder / "home").is_dir()
            or not (folder / "world.json").is_file()
        ):
            raise ValueError(f"Refusing to replace unmanaged template {folder}")
        info = read_json(folder / "world.json")
        if not isinstance(info, dict) or info.get("preset") != preset:
            raise ValueError(f"Unexpected template metadata {folder}")
        if version.read_text() == VERSION:
            return folder
    with tempfile.TemporaryDirectory(dir=cache) as staging:
        dest = Path(staging) / preset
        home = dest / "home"
        root = home / SUPPORT
        for path in [
            home / ".codex",
            home / "remote-nodes",
            home / PLIST.parent,
            *(
                root / item
                for item in ("desktop", "memory", "dreaming", "connectors", "filter", "remote", "voice")
            ),
        ]:
            _directory(path)
        clock = "2026-05-31T21:55:00+08:00" if preset == "edge-faults" else "2026-12-27T14:30:00+08:00"
        if preset == "fresh":
            write(home / PLIST, plistlib.dumps({}))
            write(root / "desktop/desk-v1.json", {"chats": [], "todos": [], "notes": {}})
            write(root / "memory/library-v1.json", [])
        else:
            now = datetime.fromisoformat(clock)
            seed_desktop(home, now, preset)
            seed_memory(root, now)
            seed_connectors(home, now)
            seed_codex(home, now, preset == "remote-cluster")
            if preset == "privacy-filter":
                seed_filter(root)
        perms = dict.fromkeys(sorted(PERMISSIONS), True)
        write(
            dest / "world.json",
            {
                "preset": preset,
                "description": PRESETS[preset],
                "default_clock_iso": None if preset == "fresh" else clock,
                "default_permissions": perms,
            },
        )
        write(dest / ".version", VERSION.encode())
        _replace(dest, folder)
    return folder


def _replace(staged, target):
    """Rollback publication if the final rename fails after moving the old tree."""
    # Keep the rollback copy outside TemporaryDirectory. A second I/O failure
    # while restoring it must not delete the only remaining copy on exit.
    backup = target.parent / (".rollback-" + uuid.uuid4().hex)
    if target.exists():
        target.rename(backup)
    try:
        staged.rename(target)
    except BaseException:
        if backup.exists():
            try:
                if target.exists() or target.is_symlink():
                    raise FileExistsError(target)
                backup.rename(target)
            except OSError as exc:
                raise OSError(f"Failed to restore {target}. Original preserved at {backup}") from exc
        raise
    if backup.exists():
        shutil.rmtree(backup)


def check_home(home, *, allow_sockets=False):
    """Never follow links in a modified profile when copying or binding paths."""
    if home.is_symlink() or not home.is_dir():
        raise ValueError("Invalid world home")
    queue = [home]
    while queue:
        with os.scandir(queue.pop()) as entries:
            for entry in entries:
                if entry.is_symlink():
                    raise ValueError(f"Symlink in sandbox profile: {entry.name}")
                if entry.is_dir(follow_symlinks=False):
                    queue.append(entry.path)
                elif entry.is_file(follow_symlinks=False):
                    if entry.stat(follow_symlinks=False).st_nlink != 1:
                        raise ValueError(f"Hard link in sandbox profile: {entry.name}")
                elif not (allow_sockets and stat.S_ISSOCK(entry.stat(follow_symlinks=False).st_mode)):
                    raise ValueError(f"Special file in sandbox profile: {entry.name}")


def _copy_home(source, target, *, template=False):
    check_home(source)
    if sys.platform == "darwin":
        # Only the bounded, immutable template tree uses a single APFS call.
        # Use cp's recursive traversal for arbitrary, potentially large live snapshots.
        if template:
            clone = getattr(ctypes.CDLL(None), "clonefile", None)
            if clone and clone(os.fsencode(source), os.fsencode(target), 0) == 0:
                return
        try:
            subprocess.run(
                ["/bin/cp", "-c", "-R", "-p", str(source), str(target)], check=True, stderr=subprocess.PIPE
            )
            return
        except (OSError, subprocess.CalledProcessError):
            if target.exists():
                shutil.rmtree(target)
    shutil.copytree(source, target, symlinks=True)


def _strip_local_access(home):
    """Do not give a fork the source world's login, runtime tokens or OS session caches.

    This only identifies known credential/config locations. A user's test documents and
    transcripts remain private data, not a sanitized export.
    """
    # The home is a verified, link-free, unpublished copy in a private staging directory.
    for path in (
        SUPPORT / "filter/internal.token",
        SUPPORT / "filter/client.token",
        SUPPORT / "wecom/authorization",
        ".ssh",
        ".netrc",
        ".git-credentials",
        ".npmrc",
        ".config/gh/hosts.yml",
        ".claude.json",
        ".claude/.credentials.json",
        ".claude/settings.json",
        ".claude/settings.local.json",
        ".gemini/oauth_creds.json",
        ".gemini/google_accounts.json",
        ".gemini/.env",
        ".dsh/config.yml",
        ".dsh/config.yaml",
        ".dsh/auth.json",
        "Library/Keychains",
        "Library/Cookies",
        "Library/HTTPStorages",
        "Library/WebKit",
    ):
        target = home / path
        if target.is_dir():
            shutil.rmtree(target)
        else:
            target.unlink(missing_ok=True)
    for directory in (home / ".codex", *home.glob("remote-nodes/*/codex-home")):
        # Codex configuration can carry literal provider credentials or MCP headers.
        for name in ("auth.json", "credentials.json", ".env", "config.toml"):
            (directory / name).unlink(missing_ok=True)


def _rebase(home, old_home, new_home):
    """Local snapshots contain absolute locators. No clone may read its parent."""
    root = home / SUPPORT
    old, new = str(old_home) + "/", str(new_home) + "/"
    old_url, new_url = old_home.as_uri() + "/", new_home.as_uri() + "/"

    def relocate(value):
        if isinstance(value, dict):
            return {key: relocate(v) for key, v in value.items()}
        if isinstance(value, list):
            return [relocate(v) for v in value]
        if isinstance(value, str):
            if value == str(old_home):
                return str(new_home)
            if value == old_home.as_uri():
                return new_home.as_uri()
            return value.replace(old, new).replace(old_url, new_url)
        return value

    if old_home != TEMPLATE_HOME and (home / PLIST).is_file():
        original = plistlib.loads((home / PLIST).read_bytes())
        if not isinstance(original, dict):
            raise ValueError("Invalid world preferences")
        # An assistant configuration may select a Keychain item by UUID or the old
        # implicit provider account. Never make that choice on behalf of a clone.
        changed = relocate(
            {
                key: val
                for key, val in original.items()
                if not key.startswith("jarvis.assistant.") and key != "jarvis.cli.codex.fallback"
            }
        )
        if changed != original:
            write(home / PLIST, plistlib.dumps(changed, fmt=plistlib.FMT_BINARY))
    for file in [
        root / "just-press-record/settings.json",
        root / "remote/hosts-v1.json",
        root / "remote-hosts.json",
        root / "desktop/desk-v1.json",
        *(root / "desktop/work-history-v1").glob("*.json"),
    ]:
        if file.exists():
            original = json.loads(file.read_bytes())
            changed = relocate(original)
            if changed != original:
                write(file, changed)
    # sandboxd puts the absolute workspace in a rollout's first session_meta line.
    # Keep the transcript itself and any intentionally broken trailing records byte-exact.
    if old_home != TEMPLATE_HOME:
        for file in itertools.chain.from_iterable(
            home.glob(f"{profile}/{folder}/**/rollout-*.jsonl")
            for profile in (".codex", "remote-nodes/*/codex-home")
            for folder in ("sessions", "archived_sessions")
        ):
            with file.open("rb") as stream:
                header = stream.readline(1048577)
                if len(header) > 1048576:
                    continue
                try:
                    row = json.loads(header)
                except ValueError:
                    continue
                if not isinstance(row, dict) or row.get("type") != "session_meta":
                    continue
                changed = relocate(row)
                if changed != row:
                    # Rollouts can be much larger than the in-memory template.
                    with tempfile.NamedTemporaryFile(dir=file.parent, delete=False) as out:
                        out.write(json.dumps(changed, ensure_ascii=False).encode())
                        if header.endswith(b"\n"):
                            out.write(b"\n")
                        shutil.copyfileobj(stream, out, length=1024 * 1024)
                    os.replace(out.name, file)
    columns = {
        "codex/refs.sqlite3": {
            "threads": ("cwd", "history", "rollout"),
            "links": ("journal",),
            "files": ("path",),
        },
        "just-press-record/events.sqlite3": {"recordings": ("source", "archive"), "origins": ("path",)},
        "codex-remote/store.sqlite3": {
            "servers": ("codex_dir", "resolved_dir", "identity_file"),
            "threads": ("cwd", "rollout"),
            "files": ("remote_path",),
        },
    }
    for name, tables in columns.items():
        if not (root / name).is_file():
            continue
        with database(root / name) as db:
            db.execute("PRAGMA trusted_schema=OFF")
            for table, fields in tables.items():
                for column in fields:
                    db.execute(
                        f"UPDATE {table} SET {column}=? || substr({column}, length(?) + 1) "
                        f"WHERE {column}=? OR instr({column},?)=1",
                        (str(new_home), str(old_home), str(old_home), old),
                    )


def _publish(world, preset, source=None, *, temporary=False):
    if source is not None:
        info = _stopped(source)
        old_home = source / "home"
    else:
        source = _template(preset)
        info = read_json(source / "world.json")
        old_home = TEMPLATE_HOME
    with tempfile.TemporaryDirectory(dir=world.parent) as staging:
        dest = Path(staging) / "new"
        dest.mkdir(mode=0o700)
        (dest / "tmp").mkdir(mode=0o700)
        _copy_home(source / "home", dest / "home", template=old_home == TEMPLATE_HOME)
        check_home(dest / "home")
        _strip_local_access(dest / "home")
        _rebase(dest / "home", old_home, world / "home")
        write(
            dest / "world.json",
            dict(
                info,
                name=world.name,
                created_at=iso(datetime.now(timezone.utc)),  # noqa: UP017 - Python 3.9
                temporary=temporary,
                world_id=uuid.uuid4().hex,
            ),
        )
        metadata(dest, name=world.name)
        _replace(dest, world)
    return world


def create_world(name, preset=DEFAULT_PRESET, *, temporary=False):
    with locked():
        world = world_path(name)
        if world.exists():
            raise ValueError(f"World {name} already exists")
        return _publish(world, preset, temporary=temporary)


def ensure_world(name, preset=None):
    with locked():
        world = world_path(name)
        if not world.exists():
            return _publish(world, preset or DEFAULT_PRESET)
        actual = metadata(world)["preset"]
        if preset and preset != actual:
            raise ValueError(f"Existing world {name} uses {actual}. Choose another name for {preset}.")
        return world


def reset_world(name, preset=None):
    with locked():
        world = world_path(name)
        current = _stopped(world)
        return _publish(world, preset or current["preset"], temporary=current.get("temporary", False))


def clone_world(src, dst):
    with locked():
        world = world_path(dst)
        if world.exists():
            raise ValueError(f"World {dst} already exists")
        return _publish(world, None, world_path(src))


def delete_world(name, *, expected_id=None):
    with locked():
        world = world_path(name)
        info = _stopped(world)
        if expected_id is not None and info.get("world_id") != expected_id:
            raise ValueError(f"World {name} was replaced before cleanup")
        shutil.rmtree(world)


def list_worlds():
    result = []
    with locked():
        for path in sorted(worlds_root().iterdir()):
            if path.name.startswith(".") or path.is_symlink() or not path.is_dir():
                continue
            try:
                info = metadata(world_path(path.name))
                result.append(dict(info, path=str(path), running=running(path)))
            except (ValueError, OSError):
                continue  # Never treat unrelated or broken directories as disposable worlds.
    return result


def add_commands(parser):
    actions = parser.add_subparsers(dest="operation", required=True)
    actions.add_parser("list", help="List managed worlds")
    for name, help_text in [
        ("create", "Create a new world from a preset"),
        ("reset", "Discard changes and restore the original preset"),
        ("delete", "Remove one stopped world"),
    ]:
        sub = actions.add_parser(name, help=help_text)
        sub.add_argument("name")
        if name == "create":
            sub.add_argument("--preset", choices=PRESETS, default=DEFAULT_PRESET)
    clone = actions.add_parser("clone", help="Snapshot a stopped world, excluding tmp")
    clone.add_argument("src")
    clone.add_argument("dst")


def command(args):
    if args.operation == "list":
        return list_worlds()
    if args.operation == "delete":
        delete_world(args.name)
        return {"deleted": args.name}
    if args.operation == "clone":
        path = clone_world(args.src, args.dst)
    elif args.operation == "reset":
        path = reset_world(args.name)
    else:
        path = create_world(args.name, args.preset)
    return dict(metadata(path), path=str(path))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    add_commands(parser)
    try:
        print(json.dumps(command(parser.parse_args()), ensure_ascii=False, indent=2))
    except (OSError, ValueError, sqlite3.Error, shutil.Error) as exc:
        parser.exit(1, f"worlds: {exc}\n")
