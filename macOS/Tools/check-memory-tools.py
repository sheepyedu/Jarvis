#!/usr/bin/python3
"""Exercise the actual Swift stdio process with synthetic fixtures only."""

import base64
import hashlib
import json
import os
import sqlite3
import subprocess
import shutil
import tempfile
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
# 2026-12-19 12:00:00 +0800
SEC = 1797652800
DATE = SEC - 978307200
DAY = "2026-12-19"
MSEC = SEC * 1000
IDS = [str(uuid.uuid4()).upper() for _ in range(6)]
SOURCES = [
    "gmail",
    "imap",
    "eml",
    "notion",
    "calendar",
    "usage",
    "zoom",
    "tencent-meeting",
    "messages",
    "whatsapp",
    "browser",
    "github",
    "x",
    "feishu",
    "codex",
    "claude",
    "antigravity",
    "orca",
]


def encode(value):
    return json.dumps(value, ensure_ascii=False)


def build(directory):
    # /usr/bin/python3 may inherit the Command Line Tools SDK even when xcrun
    # selects the full Xcode compiler. SwiftUI macros need the matching SDK.
    env = os.environ.copy()
    env.pop("SDKROOT", None)
    main = directory / "Main.swift"
    main.write_text("@main enum Test { static func main() { MemoryTools.runIfRequested() } }\n")
    swift = directory / "Sources"
    shutil.copytree(ROOT / "Jarvis", swift)
    ui = (swift / "JarvisApp.swift").read_text()
    root = directory / "Root.swift"
    root.write_text(ui[:ui.index("@main struct JarvisDesktop")] + ui[ui.index("struct DeskWindowBounds"):])
    exe = directory / "server"
    subprocess.run(
        [
            "xcrun",
            "--sdk", "macosx", "swiftc",
            "-parse-as-library",
            "-swift-version",
            "5",
            "-D",
            "JARVIS_MEMORY_TEST",
            "-whole-module-optimization", "-Onone", "-target", os.uname().machine + "-apple-macos26.0",
            *sorted(p for p in swift.glob("*.swift") if p.name != "JarvisApp.swift"),
            root,
            main,
            "-o",
            exe,
        ],
        check=True, env=env,
    )
    return exe


def fixtures(root):
    def save(path, value):
        output = root / path
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(encode(value))

    def db(path, schema):
        output = root / (path + ".sqlite3")
        output.parent.mkdir(parents=True, exist_ok=True)
        conn = sqlite3.connect(output)
        try:
            conn.executescript(schema)
            conn.commit()
        finally:
            conn.close()

    rows = [
        {
            "id": IDS[i],
            "title": "Title " + str(i),
            "category": cat,
            "body": "图书馆",
            "updated": DATE - i,
            "isPrivate": (i == 4),
            "links": [],
            "pinned": False,
            "source": "Sample",
            "fields": {},
            "state": 0,
        }
        for i, cat in enumerate(["people", "projects", "tasks", "knowledge", "life", "people"])
    ]
    rows[0].update(
        title="林一",
        fields={"1": "山水创意"},
        links=[IDS[1], IDS[4]],
        peopleGroup="family",
        photo=base64.b64encode(b"do not disclose").decode(),
        contactKey="FORBIDDEN",
    )
    rows[1].update(body="🪷 " * 4096 + "结尾")
    rows[2].update(links=[IDS[0]])
    # The retired category is a private on-disk fixture, never an allowed tool argument.
    rows[4].update(body="PRIVATE_TEST", state=3, fields={"0": "PRIVATE_TEST_FIELD"})
    save("memory/library-v1.json", rows)
    save(
        "desktop/desk-v1.json",
        {
            "notes": {str(SEC): "个人手记"},
            "chats": [{"text": "FORBIDDEN"}],
            "todos": [
                {
                    "id": IDS[5],
                    "text": "项目里程碑",
                    "priority": True,
                    "created": DATE - 86400,
                    "due": DATE,
                    "proofs": [{"excerpt": "FORBIDDEN"}],
                }
            ],
            "tracking": {"results": [{"date": DATE, "text": "完成归纳", "evidence": ["FORBIDDEN"]}]},
        },
    )
    for kind in ("guide", "review"):
        save(
            f"desktop/briefings-v1/{DAY}-{kind}.json",
            {"generated": DATE, "body": kind + " 复盘记录"},
        )
    sql = """
        CREATE TABLE state(source TEXT PRIMARY KEY,last_ok TEXT,last_error TEXT);
        CREATE TABLE records(source TEXT,id TEXT,stamp TEXT,payload TEXT,PRIMARY KEY(source,id));
    """
    for source in SOURCES[:8]:
        name = source + ":default"
        sql += f"INSERT INTO state VALUES('{name}','2026-12-19T04:00:00Z',NULL);"
        for i, body in enumerate(["A" * 800 + "月亮 100% 资料", "月亮 token=FORBIDDEN", "月亮 FORBIDDEN"]):
            payload = encode(
                {
                    "title": "Møon",
                    "body": body,
                    "meta": {"private": i == 2, "attachments": ["FORBIDDEN"], "sent": True},
                }
            )
            sql += f"INSERT INTO records VALUES('{name}','{i}','2026-12-19T04:00:00Z','{payload}');"
    db("connectors/records", sql)
    for source in ("messages", "whatsapp"):
        db(
            source + "/events",
            f"""
            CREATE TABLE events(chat_id,id,chat,ts,mine,body,attachment,kind);
            INSERT INTO events VALUES('a','x','测试',{MSEC},1,'月亮',0,'text'),('a','y','测试',{MSEC},1,'月亮 FORBIDDEN',1,'text');
        """,
        )
    db(
        "feishu/messages",
        f"""
        CREATE TABLE messages(id,ts,mine,chat,sender,kind,deleted,text);
        CREATE TABLE chats(id,name,active,error);
        CREATE TABLE account(uid);
        INSERT INTO account VALUES('me');
        INSERT INTO chats VALUES('a','测试',1,NULL),('b','测试',0,NULL);
        INSERT INTO messages VALUES
        ('x',{MSEC},1,'a','me','text',0,'月亮'),
        ('y',{MSEC},0,'a','me','text',0,'月亮 FORBIDDEN'),
        ('z',{MSEC},1,'a','me','text',1,'月亮 FORBIDDEN'),
        ('w',{MSEC},1,'b','me','post',0,'月亮 FORBIDDEN');
    """,
    )
    db(
        "browser/visits",
        f"""
        CREATE TABLE visits(profile,id,ts,host,title,remote,url);
        CREATE TABLE progress(profile,error);
        INSERT INTO visits VALUES('profile',1,{MSEC},'example.org','月亮',0,'FORBIDDEN');
        INSERT INTO progress VALUES('profile',NULL);
    """,
    )
    db(
        "github/events",
        f"""
        CREATE TABLE events(repo,id,ts,mine,title,body);
        CREATE TABLE repos(id,name,active,error);
        INSERT INTO repos VALUES('a','example',1,NULL),('b','example',0,NULL);
        INSERT INTO events VALUES('a','x',{MSEC},1,'Title','月亮'),('b','x',{MSEC},1,'Title','月亮 FORBIDDEN');
    """,
    )
    save("x/settings.json", {"account": "me", "kinds": ["post", "like"]})
    db(
        "x/events",
        f"""
        CREATE TABLE events(account,kind,id,published,first_seen,last_seen,author,body,source);
        INSERT INTO events VALUES
            ('me','post','x',{MSEC},{MSEC},{MSEC},'me','月亮','archive'),
            ('other','post','a',{MSEC},{MSEC},{MSEC},'other','月亮 FORBIDDEN','archive'),
            ('me','history','b',{MSEC},{MSEC},{MSEC},'other','月亮 FORBIDDEN','extension'),
            ('me','like','c',{MSEC},{MSEC},{MSEC},'other','收藏归档','archive'),
            ('me','like','d',{MSEC},{MSEC - 86400000},{MSEC},'other','收藏旧记录','extension'),
            ('me','like','e',{MSEC - 86400000},{MSEC},{MSEC},'other','收藏今日记录','extension');
    """,
    )
    db(
        "codex/refs",
        f"""
        CREATE TABLE threads(id,host,cwd,updated,subagent,history);
        INSERT INTO threads VALUES('x','local','/FORBIDDEN/月亮',{MSEC},0,'FORBIDDEN'),
            ('y','remote','/remote/月亮FORBIDDEN',{MSEC},0,'FORBIDDEN'),
            ('u','local','/absent/月亮FORBIDDEN',{MSEC},0,NULL),
            ('z','local','/sub/月亮FORBIDDEN',{MSEC},1,'FORBIDDEN');
    """,
    )
    db(
        "local_agents/refs",
        f"""
        CREATE TABLE refs(kind,id,project,updated,ready);
        INSERT INTO refs VALUES('orca','x','/FORBIDDEN/月亮',{MSEC},1),
            ('antigravity','y','/FORBIDDEN/月亮',{MSEC},1),('claude','z','/FORBIDDEN/月亮',{MSEC},1),
            ('claude','x','/private/月亮FORBIDDEN',{MSEC},0);
    """,
    )
    return rows


def snapshot(root):
    return {f: hashlib.sha256(f.read_bytes()).digest() for f in root.rglob("*") if f.is_file()}


def exercise(exe, root):
    def command(*flags):
        return [exe, "--memory-mcp", "--memory-root=" + str(root), *flags]

    def batch(requests, *flags):
        envelopes = [
            {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
            {"method": "notifications/initialized"},
            {"id": 2, "method": "tools/list"},
        ]
        for n, (tool, args) in enumerate(requests, 3):
            envelopes.append({"id": n, "method": "tools/call", "params": {"name": tool, "arguments": args}})
        body = "".join(encode(dict(jsonrpc="2.0", **e)) + "\n" for e in envelopes)
        output = subprocess.run(
            command(*flags),
            input=body,
            text=True,
            capture_output=True,
            timeout=20,
            check=True,
        )
        assert not output.stderr and "FORBIDDEN" not in output.stdout
        if "--include-private" not in flags:
            assert "PRIVATE_TEST" not in output.stdout and IDS[4] not in output.stdout
        replies = list(map(json.loads, output.stdout.splitlines()))
        assert [e["id"] for e in replies] == list(range(1, len(envelopes)))
        assert replies[0]["result"]["protocolVersion"] == "2025-06-18"
        tools = replies[1]["result"]["tools"]
        assert len(tools) == 6 and all(t["annotations"]["readOnlyHint"] for t in tools)
        return [json.loads(e["result"]["content"][0]["text"]) for e in replies[2:]]

    rows = fixtures(root)
    before = snapshot(root)
    scope = "--sources=" + ",".join(SOURCES)
    restricted = batch(
        [
            ("memory_catalog", {}),
            ("memory_search", {"limit": 2}),
            ("memory_search", {"limit": 2, "offset": 2}),
            ("memory_get", {"id": IDS[4]}),
            ("memory_related", {"id": IDS[0]}),
            ("desktop_search", {"kind": "notes"}),
            ("database_search", {"source": "gmail", "query": "月亮"}),
            ("memory_search", {"query": "山水", "category": "people", "field": "fields"}),
            ("memory_search", {"query": "家人", "field": "group"}),
            ("memory_get", {"id": IDS[0]}),
            ("memory_search", {"query": "结尾", "field": "body"}),
            ("memory_get", {"id": IDS[1]}),
            ("memory_get", {"id": IDS[1], "offset": 4000}),
            ("memory_get", {"id": IDS[1], "offset": 8000}),
        ]
    )
    assert restricted[0]["count"] == 5 and not restricted[0]["database_sources"]
    visible = {"people": 2, "projects": 1, "tasks": 1, "knowledge": 1}
    assert {c["category"]: c["count"] for c in restricted[0]["categories"]} == visible
    assert restricted[1]["next_offset"] == 2 and restricted[2]["items"][0]["id"] == IDS[2]
    assert restricted[3]["error"] == "not_found"
    assert [r["id"] for r in restricted[4]["items"]] == [IDS[1], IDS[2]]
    assert restricted[5]["error"] and restricted[6]["error"]
    assert all(r["items"][0]["id"] == IDS[0] for r in restricted[7:9])
    assert batch([("memory_search", {"query": "亲人", "field": "group"})])[0]["items"][0]["id"] == IDS[0]
    assert "山水创意" in restricted[9]["text"] and "photo" not in restricted[9]
    assert "结尾" in restricted[10]["items"][0]["excerpt"]
    assert "".join(part["text"] for part in restricted[11:]).endswith(rows[1]["body"])
    assert [part.get("next_offset") for part in restricted[11:]] == [4000, 8000, None]

    full = batch(
        [
            ("memory_catalog", {}),
            ("memory_get", {"id": IDS[4]}),
            ("memory_related", {"id": IDS[0]}),
            *(
                ("desktop_search", {"kind": k, "day": DAY})
                for k in ("todos", "results", "notes", "review", "guide")
            ),
            *(("database_search", {"source": s, "query": "月亮", "day": DAY}) for s in SOURCES),
        ],
        "--include-private",
        scope,
    )
    assert full[0]["count"] == 6 and set(full[0]["database_sources"]) == set(SOURCES)
    assert {c["category"]: c["count"] for c in full[0]["categories"]} == dict(visible, knowledge=2)
    assert full[1]["category"] == "knowledge" and full[1]["private"] is True
    assert full[1]["stateIndex"] == 0 and "原状态：观测" in full[1]["text"]
    assert "活动与场景：PRIVATE_TEST_FIELD" in full[1]["text"]
    assert "PRIVATE_TEST" in full[1]["text"].splitlines() and len(full[2]["items"]) == 3
    assert all(len(result["items"]) == 1 for result in full[3:8])
    for source, result in zip(SOURCES, full[8:]):
        assert result.get("source") == source, (source, result)
        if source in SOURCES[-4:]:
            assert result["reference_only"] and len(result["items"]) == 1
            assert result["items"][0]["title"] == "月亮"
            continue
        assert "月亮" in result["items"][0]["excerpt"], source
        if source in SOURCES[:8]:
            assert result["items"][1]["excerpt"] == "[redacted]"
        elif source != "browser":
            assert result["items"][0]["mine"] is True

    assert not batch([("memory_search", {"limit": 50000})], scope)[0].get("error")
    invalid = batch(
        [("memory_search", {"limit": n}) for n in [0, -1, 1.5, True, "1"]]
        + [
            ("memory_get", {"id": "../"}),
            ("memory_search", {"query": "x" * 201}),
            ("database_search", {"source": "gmail", "sql": "DELETE FROM records"}),
            ("database_search", {"source": "../x", "query": "月亮"}),
            ("database_search", {"source": "gmail", "day": "2026-02-31"}),
            ("database_search", {"source": "gmail"}),
            ("memory_search", {"include_private": True}),
            ("memory_search", {"category": "life"}),
        ],
        scope,
    )
    assert all(row.get("error") for row in invalid)
    literal = batch(
        [
            ("database_search", {"source": "gmail", "query": "%"}),
            (
                "database_search",
                {"source": "gmail", "query": "' OR 1=1; DROP TABLE state; --"},
            ),
            ("database_search", {"source": "gmail", "query": "月亮", "day": "2026-12-20"}),
            ("database_search", {"source": "gmail", "query": "月亮", "limit": 1}),
            ("database_search", {"source": "gmail", "query": "月亮", "offset": 1}),
        ],
        scope,
    )
    assert [len(r["items"]) for r in literal] == [1, 0, 0, 1, 1] and literal[3]["next_offset"] == 1
    social = batch(
        [
            ("database_search", {"source": "x", "query": "月亮"}),
            ("database_search", {"source": "x", "query": "收藏", "day": DAY}),
            ("database_search", {"source": "x", "query": "收藏归档"}),
        ],
        scope,
    )
    assert len(social[0]["items"]) == 1 and social[0]["items"][0]["mine"]
    assert [r["excerpt"] for r in social[1]["items"]] == ["收藏今日记录"]
    assert "首次观察" in social[1]["items"][0]["title"]
    assert "date" not in social[2]["items"][0] and "未标时" in social[2]["items"][0]["title"]
    assert snapshot(root) == before
    (root / "feishu/paused").touch()
    (root / "browser/visits.sqlite3").unlink()
    (root / "browser/visits.sqlite3").symlink_to(root / "github/events.sqlite3")
    (root / "x/settings.json").unlink()
    (root / "memory/library-v1.json").write_text("[")
    denied = batch(
        [
            ("database_search", {"source": "browser", "query": "月亮"}),
            ("database_search", {"source": "feishu", "query": "月亮"}),
            ("database_search", {"source": "x", "query": "月亮"}),
            ("memory_catalog", {}),
        ],
        scope,
    )
    assert all(row["error"] == "source_unavailable" for row in denied)
    print(
        f"PASS: 6 MCP tools, {len(SOURCES)} SQLite sources, {sum(map(len, [restricted, full, invalid, literal, social, denied]))} calls, scope and read-only checks."
    )


if __name__ == "__main__":
    os.environ["TZ"] = "Asia/Shanghai"
    with tempfile.TemporaryDirectory(prefix="Jarvis-Memory-") as tmp:
        directory = Path(tmp)
        exercise(build(directory), directory / "test data")
