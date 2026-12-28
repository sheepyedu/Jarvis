"""Offline fixtures, including native SQLite/EML/XLSX readers and fake provider transports."""

import base64
import json
import os
import sqlite3
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

folder = Path(__file__).resolve().parent
sys.path.insert(0, os.environ.get("JARVIS_SERVICE") or str(folder.parent / "service"))
import connector_oauth as oauth
import sources as s
from jarvis_connectors import wecom

when = "2026-10-31T17:00:00+00:00"
mail = b"From: Test <a@example.org>\r\nTo: b@example.org\r\nSubject: Fixture\r\nDate: Tue, 27 Oct 2026 18:00:00 +0200\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<b>Visible message</b><script>hidden()</script>"


class Readers(unittest.TestCase):
    def setUp(self):
        parent = os.environ.get("JARVIS_TEST_ROOT") or (
            str(folder) if os.name == "nt" else None
        )
        if parent:
            Path(parent).mkdir(parents=True, exist_ok=True)
        scratch = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.db = self.root / "sample.db"
        self.network = patch(
            "socket.socket.connect",
            side_effect=AssertionError("external network blocked in offline tests"),
        )
        self.network.start()
        self.addCleanup(self.network.stop)

    def write(self, name, data):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(data, bytes):
            file.write_bytes(data)
        elif isinstance(data, str):
            file.write_text(data, "utf-8")
        else:
            file.write_text(json.dumps(data, ensure_ascii=False), "utf-8")
        return file

    def database(self, sql, path=None):
        db = sqlite3.connect(path or self.db)
        try:
            db.executescript(sql)
            db.commit()
        finally:
            db.close()

    def collect(self, kind, path=None, secrets=None, **config):
        if path:
            config["path"] = str(path)
        out = []
        s.execute(
            {"source": kind, "config": config, "secrets": secrets or {}}, out.append
        )
        self.assertTrue(out[-1]["done"])
        rows = [x["record"] for x in out if "record" in x]
        self.assertEqual(out[-1]["count"], len(rows))
        return rows

    def test_missing(self):
        with self.assertRaisesRegex(s.ReaderError, "path"):
            self.collect("browser", self.root / "missing")

    def test_utc_unix_and_ms_agree(self):
        self.assertEqual(s.stamp(1700000000), s.stamp(1700000000000))
        self.assertEqual(s.stamp("2026-10-31T10:00:00-07:00"), s.stamp(when))
        with self.assertRaises(ValueError):
            s.stamp("no date")

    def test_no_token_leak(self):
        row = s.row(
            "id",
            when,
            "hello",
            "Bearer secret123 password=abcde API_KEY=sensitive-token",
        )
        self.assertNotIn("secret123", row["body"])
        self.assertNotIn("sensitive-token", row["body"])
        self.assertNotIn("abcde", row["body"])

    def test_edge(self):
        self.database("""CREATE TABLE visits(id,url,visit_time);
         CREATE TABLE urls(id,title,url);
         INSERT INTO visits VALUES(1,1,13344473600000000),(2,2,13344473600000000),(3,3,13344473600000000);
         INSERT INTO urls VALUES(1,'Read','https://example.org/read?key=4#anchor'),(2,'Private','https://a.bank.example/path'),(3,'External','file:///secret');""")
        rows = self.collect("browser", self.db, excluded="bank.example")
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["url"], "https://example.org/read")
        self.assertEqual(rows[0]["updated"], s.stamp(1700000000))

    def test_firefox(self):
        self.database("""CREATE TABLE moz_historyvisits(id,place_id,visit_date);
        CREATE TABLE moz_places(id,title,url);
        INSERT INTO moz_historyvisits VALUES(1,1,1700000000000000);
        INSERT INTO moz_places VALUES(1,'Firefox','https://example.org:443/path');""")
        self.assertEqual(
            self.collect("browser", self.db)[0]["updated"], s.stamp(1700000000)
        )

    def test_ro(self):
        self.database("CREATE TABLE test(id)")
        with s.ro(self.db) as db, self.assertRaises(sqlite3.OperationalError):
            db.execute("INSERT INTO test VALUES(1)")

    def test_codex_jsonl_mirror_filtering(self):
        events = [
            {"type": "session_meta", "payload": {"id": "a"}},
            {
                "type": "event_msg",
                "payload": {"type": "user_message", "message": "mirror"},
            },
            {
                "type": "response_item",
                "payload": {
                    "type": "message",
                    "role": "user",
                    "content": [{"type": "input_text", "text": "你好"}],
                },
            },
            {
                "type": "event_msg",
                "payload": {"type": "agent_message", "message": "answer 🙂"},
            },
            {
                "type": "response_item",
                "payload": {"type": "reasoning", "text": "private"},
            },
            {
                "type": "response_item",
                "payload": {"type": "function_call_output", "output": "code-output"},
            },
        ]
        self.write(
            "sessions/rollout-a.jsonl",
            "\n".join(json.dumps(dict(e, timestamp=when)) for e in events)
            + '\n{"trunc',
        )
        rows = self.collect("codex", self.root)
        self.assertEqual([r["body"] for r in rows], ["你好", "answer 🙂"])
        self.assertEqual([r["mine"] for r in rows], [True, False])

    def test_codex_sqlite(self):
        self.database(
            """CREATE TABLE thread_items(thread_id,rollout_ordinal,item_type,created_at_ms,item_json);
        INSERT INTO thread_items VALUES('a',1,'agentMessage',1700000000000,'{"text":"final"}');
        INSERT INTO thread_items VALUES('a',2,'userMessage',1700000001000,'{"content":[{"type":"text","text":"question"}]}');""",
            self.root / "thread_history_2.sqlite",
        )
        self.assertEqual(len(self.collect("codex", self.root)), 2)

    def test_codex_remote_text_only(self):
        data = {
            "binding": "remote-a",
            "files": [
                {
                    "ref_id": "id",
                    "mtime_ms": 1700000000000,
                    "remote_path": "/work/report.md",
                    "bytes": 42,
                }
            ],
            "messages": [
                {
                    "thread_id": "abc",
                    "ordinal": 2,
                    "at_ms": 1700000000000,
                    "text": "agent",
                    "role": "assistant",
                }
            ],
        }
        with (
            patch.object(s.shutil, "which", return_value="ssh"),
            patch.object(
                s.subprocess,
                "run",
                return_value=SimpleNamespace(
                    returncode=0, stdout=json.dumps(data).encode()
                ),
            ) as run,
        ):
            rows = self.collect(
                "codex-remote", host="host.example", user="reviewer", remote="~/.codex"
            )
            args = run.call_args.args[0]
            self.assertEqual(args[-1], "python3 -I -B -")
            self.assertIn("-oStrictHostKeyChecking=yes", args)
            self.assertEqual(rows[1]["body"], "")
            self.assertEqual(rows[1]["meta"]["remotePath"], "/work/report.md")

    def test_codex_invalid_host(self):
        with self.assertRaisesRegex(ValueError, "invalid_host"):
            self.collect("codex-remote", host="bad host")

    def test_claude(self):
        first = {
            "type": "user",
            "timestamp": when,
            "sessionId": "abc",
            "message": {"role": "user", "content": "hello"},
        }
        second = {
            "type": "assistant",
            "message": {
                "role": "assistant",
                "content": [
                    {"type": "thinking", "text": "private"},
                    {"type": "text", "text": "visible"},
                ],
            },
        }
        self.write(
            "project/abc.jsonl",
            "\n".join(map(json.dumps, [first, second, dict(first, isSidechain=True)])),
        )
        self.assertEqual(
            [x["body"] for x in self.collect("claude", self.root)], ["hello", "visible"]
        )

    def test_antigravity_utf8_offsets(self):
        self.database("""CREATE TABLE conversation_summaries(conversation_id,last_modified_time);
        CREATE TABLE conversations_fts(conversation_id,user_body,agent_body,user_step_byte_offsets,agent_step_byte_offsets,chunk_last_step,chunk_index);
        INSERT INTO conversation_summaries VALUES('c',1700000000000);
        INSERT INTO conversations_fts VALUES('c','甲乙','对话','[[1,0],[3,3]]','[[2,0]]',3,1);""")
        self.assertEqual(
            [x["body"] for x in self.collect("antigravity", self.db)],
            ["甲", "对话", "乙"],
        )

    def test_orca_hidden_records(self):
        self.database("""CREATE TABLE agent_session_records(session_id,adopted_native_id,record_json);
        CREATE TABLE journal_chat_state(session_id,epoch);
        CREATE TABLE journal_items(session_id,epoch,ordinal,message_role,payload_json,kind,hidden,root,subagent_row);
        INSERT INTO agent_session_records VALUES('a','abc','{"provider":"codex"}');
        INSERT INTO journal_chat_state VALUES('a',2);
        INSERT INTO journal_items VALUES('a',2,1,'user','{"body":{"role":"user","blocks":"visible"}}','message',0,1,0),
        ('a',2,2,'user','{"body":{"role":"user","blocks":"hidden"}}','message',1,1,0),
        ('a',1,3,'user','{"body":{"role":"user","blocks":"previous"}}','message',0,1,0);""")
        self.assertEqual(
            [x["body"] for x in self.collect("orca", self.db)], ["visible"]
        )

    def test_calendar_dst_tzid(self):
        data = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:1\nDTSTART;TZID=America/Los_Angeles:20261031T100000\nSUMMARY:Plan\nDESCRIPTION:One\n Two\nCLASS:PRIVATE\nEND:VEVENT\nEND:VCALENDAR"
        row = self.collect("calendar", self.write("test.ics", data))[0]
        self.assertEqual(row["updated"], s.stamp(when))
        self.assertEqual(row["body"], "OneTwo")
        self.assertTrue(row["isPrivate"])

    def test_reminders(self):
        data = "BEGIN:VCALENDAR\nBEGIN:VTODO\nUID:1\nDUE:20261031T170000Z\nSUMMARY:Task\nEND:VTODO\nBEGIN:VTODO\nDUE:20261031T170000Z\nSTATUS:CANCELLED\nEND:VTODO\nEND:VCALENDAR"
        rows = self.collect("apple-reminders", self.write("todos.ics", data))
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["title"], "Task")

    def test_notes(self):
        self.write("notes/测试.md", "# Windows")
        self.write("notes/more.html", "<div>Hello</div>")
        self.write("notes/skip.csv", "excluded")
        rows = self.collect("apple-notes", self.root / "notes")
        self.assertEqual(len(rows), 2)
        self.assertTrue(all(r["isPrivate"] for r in rows))

    def test_app_usage_csv(self):
        rows = self.collect(
            "usage", self.write("usage.csv", "app,timestamp\nEditor,1700000000000\n")
        )
        self.assertEqual(rows[0]["title"], "Editor")

    def test_messages_receive_send(self):
        data = [
            {
                "title": "client",
                "timestamp": when,
                "direction": "sent",
                "content": "你好",
            },
            {
                "title": "client",
                "timestamp": when,
                "direction": "received",
                "content": "hello",
            },
        ]
        self.assertEqual(
            [
                r["mine"]
                for r in self.collect("messages", self.write("messages.json", data))
            ],
            [True, False],
        )

    def test_local_calendar_scope_and_alarm_isolation(self):
        a = self.write(
            "scope.ics",
            """BEGIN:VCALENDAR
X-WR-CALNAME:Design
BEGIN:VEVENT
UID:test0001
DTSTART:20261011T100000Z
SUMMARY:Planning
DESCRIPTION:Body
BEGIN:VALARM
DESCRIPTION:Reminder
END:VALARM
END:VEVENT
END:VCALENDAR
BEGIN:VCALENDAR
X-WR-CALNAME:Home
BEGIN:VEVENT
UID:test0002
DTSTART:20261011T140000Z
SUMMARY:Family
END:VEVENT
END:VCALENDAR""",
        )
        out = []
        s.execute(
            {"source": "calendar", "config": {"path": str(a)}, "inventory": True},
            out.append,
        )
        self.assertEqual([r["record"]["title"] for r in out[:-1]], ["Design", "Home"])
        self.assertNotIn("Family", json.dumps(out))
        data = self.collect("calendar", a, scope=out[0]["record"]["id"])
        self.assertEqual([r["body"] for r in data], ["Body"])

    def test_local_scope_missing_never_widens_to_an_unselected_chat(self):
        path = self.write(
            "data.json", [{"timestamp": when, "chat": "Name", "text": "Message"}]
        )
        for kind in ["whatsapp", "messages", "wechat-export"]:
            with self.subTest(source=kind):
                with self.assertRaisesRegex(s.ReaderError, "missing_scope"):
                    self.collect(kind, path, scope="a" * 32)
                with self.assertRaisesRegex(s.ReaderError, "scope"):
                    self.collect(kind, path, scope="")
                rows = self.collect(kind, path, scope=s.fingerprint(kind, "Name")[:32])
                self.assertEqual([r["title"] for r in rows], ["Name"])

    def test_whatsapp_eu_date(self):
        file = self.write(
            "chat.txt",
            "31/10/26, 14:30 - Me: Hello\nmore text\n31/10/26, 14:32 - Somebody: Hi!",
        )
        rows = self.collect("whatsapp", file, user="Me")
        self.assertEqual(rows[0]["body"], "Hello\nmore text")
        self.assertEqual([r["mine"] for r in rows], [True, False])

    def test_whatsapp_us_date(self):
        rows = self.collect(
            "whatsapp",
            self.write("example.txt", "[10/31/26, 2:30:10 PM] A: Hi"),
            dateOrder="MDY",
        )
        self.assertEqual(len(rows), 1)
        self.assertIsNone(rows[0]["mine"])

    def test_chatlab(self):
        data = {
            "meta": {"name": "Fixture", "ownerId": "a"},
            "chatlab": {},
            "messages": [
                {"sender": "a", "timestamp": when, "content": "A"},
                {
                    "sender": "b",
                    "accountName": "B",
                    "timestamp": when,
                    "content": "B message",
                },
            ],
        }
        a, b = self.collect("wechat-export", self.write("chatlab.json", data))
        self.assertTrue(a["mine"])
        self.assertFalse(b["mine"])
        self.assertIn("[B]", b["body"])

    def test_x_zip_allowlist(self):
        archive = self.root / "tweets.zip"
        with zipfile.ZipFile(archive, "w") as z:
            z.writestr(
                "data/tweets.js",
                'window.YTD.tweets.part0 = [{"tweet":{"id_str":"123","created_at":"Sat Oct 31 17:00:00 +0000 2026","full_text":"Hello"}}];',
            )
            z.writestr(
                "data/like.js", '[{"like":{"tweetId":"123","fullText":"liked"}}]'
            )
            z.writestr("data/bookmark.js", '[{"bookmark":{"tweetId":"456"}}]')
            z.writestr(
                "data/direct-messages.js", '[{"directMessage":{"fullText":"excluded"}}]'
            )
        rows = self.collect("x", archive)
        self.assertEqual(
            sorted(r["meta"]["action"] for r in rows), ["bookmark", "like", "post"]
        )

        selected = self.collect("x", archive, scope="like")
        self.assertEqual([r["meta"]["action"] for r in selected], ["like"])
        with self.assertRaisesRegex(s.ReaderError, "scope"):
            self.collect("x", archive, scope="direct-messages")

    def test_eml_no_scripts(self):
        row = self.collect("eml", self.write("mail.eml", mail))[0]
        self.assertEqual(row["title"], "Fixture")
        self.assertEqual(row["body"], "Visible message")
        self.assertEqual(row["updated"], s.stamp("2026-10-27T16:00:00Z"))

    def test_transcript(self):
        row = self.collect(
            "just-press-record",
            self.write("record.vtt", "WEBVTT\n00:00 --> 00:01\n一句话"),
        )[0]
        self.assertTrue(row["isPrivate"])

    def test_recording_requires_consent(self):
        with (
            patch.dict(os.environ, {"JARVIS_FFMPEG": sys.executable}),
            self.assertRaisesRegex(RuntimeError, "audio_consent"),
        ):
            self.collect("just-press-record", self.write("audio.wav", b"invalid"))

    def test_zoom_metadata_only(self):
        rows = self.collect("zoom", self.write("call.mp4", b"not audio"))
        self.assertTrue(rows[0]["meta"]["recording"])
        self.assertFalse(rows[0]["body"])

    def test_zoom_cloud(self):
        client = Mock()
        client.request.side_effect = [
            {
                "meetings": [
                    {
                        "id": "id",
                        "topic": "Topic https://example.org",
                        "start_time": when,
                    }
                ]
            },
            {"meetings": []},
        ]
        rows = list(s.zoom_cloud(client, {"id": "me"}, False))
        self.assertNotIn("http", rows[0]["title"])
        self.assertFalse(rows[0]["meta"]["attendance_verified"])

    def test_tencent_report(self):
        import datetime

        import openpyxl

        book = openpyxl.Workbook()
        book.active.append(["会议主题", "测试"])
        book.active.append(["姓名", "入会时间", "离会时间"])
        book.active.append(
            [
                "A",
                datetime.datetime(2026, 12, 12, 9),
                datetime.datetime(2026, 12, 12, 10),
            ]
        )
        file = self.root / "report.xlsx"
        book.save(file)
        rows = self.collect("tencent-meeting", file, user="A")
        self.assertEqual(len(rows), 1)

    def test_tencent_from_json(self):
        rows = self.collect(
            "tencent-meeting",
            self.write("test.json", {"events": [{"title": "Topic", "time": when}]}),
        )
        self.assertEqual(rows[0]["title"], "Topic")

    def test_notion(self):
        page = {
            "id": "page",
            "url": "https://notion.example/test",
            "last_edited_time": when,
            "created_time": when,
            "parent": {},
            "properties": {
                "Title": {"type": "title", "title": [{"plain_text": "Page"}]}
            },
        }
        with (
            patch.object(
                s.notion.Notion,
                "request",
                side_effect=[
                    {"id": "me"},
                    {"results": [page]},
                    {
                        "markdown": "[File](https://example.org/book.pdf?X-Amz-Signature=redacted)"
                    },
                ],
            ),
            patch.object(s.notion.time, "sleep"),
        ):
            rows = self.collect("notion", secrets={"token": "test-data-only"})
            self.assertEqual(rows[0]["title"], "Page")
            self.assertNotIn("Signature", rows[0]["body"])

    def test_notion_incremental_reuses_only_current_approved_version(self):
        page = {"id": "abc", "last_edited_time": when}
        key = s.fingerprint("alice", "abc")
        replies = [{"id": "alice"}, {"results": [page]}]
        with patch.object(s.notion.Notion, "request", side_effect=replies) as mock:
            out = []
            s.execute(
                {
                    "source": "notion",
                    "config": {},
                    "secrets": {"token": "test-token"},
                    "versions": {key: when},
                },
                out.append,
            )
            self.assertEqual(mock.call_count, 2)
            self.assertEqual(out[0], {"reuse": key})

    def test_gmail_different_account_cannot_reuse_previous_body(self):
        known = s.Previous("alice", {s.fingerprint("bob", "msg1"): when})
        self.assertNotIn("msg1", known)
        self.assertIsNone(known.get("msg1"))

    def test_gmail_unchanged_uid_does_not_download_body(self):
        replies = [{"emailAddress": "a@example.org"}, {"messages": [{"id": "abc"}]}]
        key = s.fingerprint("a@example.org", "abc")
        with patch.object(s.gmail.Gmail, "request", side_effect=replies) as mock:
            out = []
            s.execute(
                {
                    "source": "gmail",
                    "config": {"auth": "oauth"},
                    "secrets": {"token": "test-token"},
                    "versions": {key: when},
                },
                out.append,
            )
            self.assertEqual(mock.call_count, 2)
            self.assertEqual(out[0], {"reuse": key})
            self.assertEqual(out[-1]["count"], 0)

    def test_gmail_received(self):
        response = {
            "internalDate": "1700000000000",
            "threadId": "thread",
            "labelIds": ["INBOX"],
            "raw": base64.urlsafe_b64encode(mail).decode(),
        }
        with patch.object(
            s.gmail.Gmail,
            "request",
            side_effect=[
                {"emailAddress": "b@example.org"},
                {"messages": [{"id": "abc"}]},
                response,
            ],
        ):
            rows = self.collect("gmail", auth="oauth", secrets={"token": "fixture"})
            self.assertFalse(rows[0]["mine"])
            self.assertEqual(rows[0]["body"], "Visible message")

    def test_imap_readonly(self):
        server = Mock()
        server.login.return_value = ("OK", [])
        server.select.return_value = ("OK", [])
        server.response.return_value = ("UIDVALIDITY", [b"1"])
        server.uid.side_effect = [("OK", [b"2"]), ("OK", [(b"2 (UID 2 BODY[]", mail)])]
        with patch.object(s.mail, "_VerifiedIMAP") as ctor:
            ctor.return_value.__enter__.return_value = server
            rows = self.collect(
                "imap",
                host="mail.example.org",
                user="a@example.org",
                secrets={"password": "test"},
            )
        self.assertTrue(server.select.call_args.kwargs["readonly"])
        self.assertEqual(server.uid.call_args.args[-1], "(UID BODY.PEEK[])")
        self.assertTrue(rows[0]["mine"])

    def test_feishu(self):
        transport = s.leaf("feishu", "transport").UserTokenHTTP
        msg = {
            "message_id": "msg1",
            "sender": {"id": "me"},
            "msg_type": "post",
            "body": {
                "content": json.dumps(
                    {
                        "title": "报告",
                        "content": [
                            [{"tag": "at", "user_name": "A"}, {"text": "计划"}]
                        ],
                    }
                )
            },
            "create_time": "1700000000000",
        }
        with (
            patch.object(transport, "identity", return_value=("app", "me", "User")),
            patch.object(
                transport, "get", return_value={"items": [msg, dict(msg, deleted=True)]}
            ),
        ):
            rows = self.collect(
                "feishu", appId="app", scope="oc_one", secrets={"token": "fixture"}
            )
            self.assertTrue(rows[0]["mine"])
            self.assertEqual(rows[0]["body"], "报告\n@A计划")
            self.assertEqual(len(rows), 1)

    def test_feishu_inventory_excludes_bots_and_message_bodies(self):
        transport = s.leaf("feishu", "transport").UserTokenHTTP
        pages = [
            {
                "items": [{"chat_id": "oc_bot", "chat_mode": "bot"}],
                "has_more": True,
                "page_token": "next",
            },
            {
                "items": [
                    {"chat_id": "oc_design", "name": "Design", "context": "hidden"},
                    {"chat_id": "oc_team"},
                ]
            },
        ]
        with (
            patch.object(transport, "identity", return_value=("app", "me", "User")),
            patch.object(transport, "get", side_effect=pages) as load,
        ):
            out = []
            s.execute(
                {
                    "source": "feishu",
                    "inventory": True,
                    "config": {"appId": "app"},
                    "secrets": {"token": "fixture"},
                },
                out.append,
            )
        self.assertEqual(out[-1]["count"], 2)
        self.assertEqual(out[0]["record"], {"id": "oc_design", "title": "Design"})
        self.assertEqual(out[1]["record"]["title"], "oc_team")
        self.assertTrue(all(call.args[0] == "chats" for call in load.call_args_list))

    def test_feishu_people_only_marks_named_active_direct_chats(self):
        transport = s.leaf("feishu", "transport").UserTokenHTTP
        rooms = [
            {"chat_id": "oc_direct", "chat_mode": "p2p", "name": "QA Contact"},
            {"chat_id": "oc_team", "chat_mode": "group", "name": "QA Contact"},
            {"chat_id": "oc_missing", "chat_mode": "p2p"},
            {
                "chat_id": "oc_old",
                "chat_mode": "p2p",
                "chat_status": "dissolved",
                "name": "Old",
            },
            {
                "chat_id": "oc_bot",
                "chat_mode": "p2p",
                "p2p_target_type": "bot",
                "name": "Bot",
            },
        ]

        def get(endpoint, **params):
            if endpoint == "chats":
                self.assertEqual(params["types"], "group,p2p")
                if params.get("page_token"):
                    return {"items": rooms[:1]}
                return {"items": rooms[1:], "has_more": True, "page_token": "page2"}
            self.assertEqual(endpoint, "messages")
            msg = {
                "message_id": "sample",
                "msg_type": "text",
                "body": {"content": '{"text":"fixture"}'},
                "create_time": "1700000000000",
            }
            return {
                "items": [msg, dict(msg, deleted=True), dict(msg, msg_type="system")]
            }

        for scope in ("*", "oc_direct,oc_team"):
            with (
                self.subTest(scope=scope),
                patch.object(transport, "identity", return_value=("app", "me", "QA")),
                patch.object(transport, "get", side_effect=get),
            ):
                rows = self.collect(
                    "feishu", appId="app", scope=scope, secrets={"token": "fixture"}
                )
                marked = [r for r in rows if "chat_key" in r["meta"]]
                self.assertEqual(len(marked), 1)
                self.assertEqual(marked[0]["title"], "QA Contact")
                self.assertEqual(marked[0]["meta"]["chat_mode"], "p2p")
                self.assertEqual(
                    marked[0]["meta"]["chat_key"], s.fingerprint("feishu", "oc_direct")
                )
                self.assertNotIn("oc_direct", json.dumps(marked))
                self.assertEqual(len(rows), 4 if scope == "*" else 2)

    def test_feishu_people_explicit_scope_keeps_sync_when_catalog_unavailable(self):
        module = s.leaf("feishu", "transport")
        message = {
            "message_id": "sample",
            "msg_type": "text",
            "body": {"content": '{"text":"fixture"}'},
            "create_time": "1700000000000",
        }
        with (
            patch.object(
                module.UserTokenHTTP, "identity", return_value=("app", "me", "QA")
            ),
            patch.object(
                module.UserTokenHTTP,
                "get",
                side_effect=[
                    module.Problem("permission"),
                    {"items": [message]},
                ],
            ),
        ):
            rows = self.collect(
                "feishu", appId="app", scope="oc_direct", secrets={"token": "fixture"}
            )
        self.assertEqual(rows[0]["title"], "oc_direct")
        self.assertEqual(rows[0]["body"], "fixture")
        self.assertNotIn("chat_key", rows[0]["meta"])

    def test_github_inventory_returns_names_only(self):
        api = s.leaf("github", "api").API
        actor = {"id": "alice", "login": "a"}
        repos = {
            "one": {
                "nameWithOwner": "team/private",
                "isPrivate": True,
                "body": "hidden",
            }
        }
        with (
            patch.object(api, "discover", return_value=(actor, repos)),
            patch.object(
                api, "nodes", side_effect=AssertionError("no activity requests")
            ),
        ):
            out = []
            s.execute(
                {
                    "source": "github",
                    "config": {},
                    "secrets": {"token": "fixture"},
                    "inventory": True,
                },
                out.append,
            )
        self.assertEqual(out[-1]["label"], "a")
        self.assertEqual(
            out[0]["record"],
            {"id": "team/private", "title": "team/private", "private": True},
        )

    def test_inventory_rejects_unrelated_source(self):
        with self.assertRaisesRegex(s.ReaderError, "source"):
            s.inventory("notion", {}, {}, None)

    def test_feishu_repeated_cursor(self):
        transport = Mock()
        transport.get.return_value = {
            "items": [],
            "has_more": True,
            "page_token": "same",
        }
        with self.assertRaisesRegex(s.ReaderError, "pagination"):
            list(s.pages(transport, "messages"))

    def test_github_nested_pr(self):
        module = s.leaf("github", "api")
        api = Mock()
        sub = {
            "id": "comment1",
            "createdAt": when,
            "author": {"id": "alice", "login": "a"},
            "bodyText": "review",
        }
        api.nodes.side_effect = lambda kind, key, first: first["nodes"]
        item = {
            "id": "pr",
            "number": 8,
            "title": "Feature",
            "createdAt": when,
            "mergedAt": when,
            "mergedBy": {"id": "bob", "login": "b"},
            "author": {"id": "alice", "login": "a"},
            "comments": {"nodes": [sub]},
            "reviews": {"nodes": []},
            "reviewThreads": {"nodes": []},
        }
        rows = list(
            s.github_entry(
                module,
                api,
                "alice",
                {"id": "repo", "isPrivate": True, "nameWithOwner": "team/repo"},
                "prs",
                item,
            )
        )
        self.assertEqual([r["mine"] for r in rows], [True, False, True])
        self.assertTrue(all(r["isPrivate"] for r in rows))

    def test_github_scope(self):
        api = s.leaf("github", "api").API
        with (
            patch.object(
                api, "discover", return_value=({"id": "alice", "login": "a"}, {})
            ),
            self.assertRaisesRegex(s.ReaderError, "scope"),
        ):
            self.collect("github", scope="not/authorized", secrets={"token": "fixture"})

    def test_wecom(self):
        cli = Mock()
        cli.call.side_effect = [
            "account",
            {"items": [{"todo_id": "todo1", "title": "project", "update_time": when}]},
            "account",
        ]
        rows, who = wecom.collect(cli, "todo")
        self.assertEqual(who, "account")
        self.assertEqual(len(rows), 1)
        self.assertIn("project", s.from_tuple(rows[0])["title"])

    def test_google_workspace(self):
        fetch = Mock(
            return_value={
                "files": [
                    {
                        "id": "1",
                        "name": "Report",
                        "mimeType": "text/plain",
                        "modifiedTime": when,
                    }
                ]
            }
        )
        rows, _ = s.extra.collect("google-workspace", "testtoken", "drive", fetch)
        self.assertEqual(rows[0][3], "Report")

    def test_teams(self):
        fetch = Mock(
            return_value={
                "value": [
                    {
                        "id": "1",
                        "createdDateTime": when,
                        "body": {"contentType": "html", "content": "<p>Text</p>"},
                    }
                ]
            }
        )
        rows, _ = s.extra.collect("ms-teams", "testtoken", "19:chat", fetch)
        self.assertEqual(rows[0][4], "Text")

    def test_linear(self):
        issue = {
            "id": "1",
            "identifier": "L-1",
            "title": "Test",
            "state": {"name": "Todo"},
            "updatedAt": when,
            "url": "https://example.org",
        }
        fetch = Mock(
            return_value={
                "data": {
                    "issues": {"nodes": [issue], "pageInfo": {"hasNextPage": False}}
                }
            }
        )
        rows, _ = s.extra.collect("linear", "testtoken", "", fetch)
        self.assertIn("L-1", rows[0][3])

    def test_slack(self):
        fetch = Mock(
            return_value={
                "ok": True,
                "messages": [{"ts": "1700000000", "user": "alice", "text": "Hello"}],
            }
        )
        rows, _ = s.extra.collect("slack", "testtoken", "C12345", fetch)
        self.assertEqual(rows[0][4], "Hello")

    def test_weather(self):
        fetch = Mock(
            side_effect=[
                {"results": [{"latitude": 20, "longitude": 10, "name": "Example"}]},
                {"current": {"temperature_2m": 18, "weather_code": 2}},
            ]
        )
        rows = s.extra.weather_city("Example", fetch)
        self.assertIn("18", rows[0][4])

    def test_oauth_rejects_replay(self):
        path = "/zoom/callback"
        self.assertEqual(
            oauth.callback(path + "?state=good&code=hello", path, "good"), "hello"
        )
        self.assertIsNone(
            oauth.callback(path + "?state=wrong&code=hello", path, "good")
        )
        self.assertIsNone(
            oauth.callback(path + "?state=good&state=wrong&code=hello", path, "good")
        )
        self.assertEqual(
            oauth.callback(path + "?state=good&error=denied", path, "good"), ""
        )

    def test_oauth_refresh_rotation(self):
        vault = {
            "token": json.dumps({"access": "old", "refresh": "refresh", "expires": 0}),
            "clientSecret": "fake",
        }
        response = Mock(status_code=200)
        response.json.return_value = {
            "data": {"access_token": "new", "refresh_token": "renewed"}
        }
        with patch.object(oauth.requests, "post", return_value=response) as post:
            self.assertEqual(
                oauth.access("feishu", {"auth": "oauth", "appId": "app"}, vault, None),
                "new",
            )
            self.assertFalse(post.call_args.kwargs["allow_redirects"])
        self.assertEqual(json.loads(vault["token"])["refresh"], "renewed")


if __name__ == "__main__":
    unittest.main()
