"""Local read-only views. Feishu text is untrusted third-party content."""

import json
import re
import sqlite3
from contextlib import closing
from datetime import datetime
from pathlib import Path

from .transport import DEFAULT_HOME


def ms(s):
    d = datetime.fromisoformat(s)
    return int(d.timestamp() * 1000)


def fmt(t):
    return (
        datetime.fromtimestamp(t / 1000).astimezone().isoformat(timespec="seconds")
        if t
        else None
    )


def clean(s):
    s = re.sub(
        r"(?i)(?:sk-|ghp_|github_pat_|xox[baprs]-|AKIA|Bearer\s+)[\w.-]{10,}",
        "[凭据已遮盖]",
        s,
    )
    s = re.sub(
        r'(?i)((?:password|api[_ -]?key|token|secret|密码|口令|验证码|密钥)\s*["\x27]*\s*(?:[=:：]|是|为)?\s*["\x27]*)[^\s，,。;]{4,}',
        r"\1[已遮盖]",
        s,
    )
    return s[:3000] + ("…" if len(s) > 3000 else "")


class Reader:
    def __init__(self, home=DEFAULT_HOME):
        self.home = Path(home).expanduser().resolve()
        self.db = self.home / "messages.sqlite3"

    def connect(self):
        db = sqlite3.connect(self.db.as_uri() + "?mode=ro", uri=True, timeout=8)
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA query_only=on")
        return db

    def status(self):
        paused = (self.home / "paused").exists()
        status_path = self.home / "status.json"
        obj = (
            json.loads(status_path.read_text())
            if status_path.exists()
            else {"errors": []}
        )
        obj["paused"] = paused
        obj["bound"] = (self.home / "settings.json").exists()
        if not self.db.exists() or "time" not in obj:
            return obj
        with closing(self.connect()) as db:
            if not db.execute(
                "SELECT 1 FROM sqlite_master WHERE name='messages'"
            ).fetchone():
                return obj
            obj["last_run"] = fmt(obj.pop("time") * 1000)
            obj["paused"] = (self.home / "paused").exists()
            obj.update(
                dict(
                    db.execute("""select count(*) as available,sum(mine) as mine,
                min(ts) as earliest,max(ts) as latest from messages m join chats c on c.id=m.chat
                where active and not deleted and kind!='system'""").fetchone()
                )
            )
            for k in ["earliest", "latest"]:
                obj[k] = fmt(obj[k])
            return obj

    def chats(self):
        with closing(self.connect()) as db:
            result = [
                dict(r)
                for r in db.execute("""SELECT c.id,c.name,c.mode,c.external,c.synced,c.error,
            count(m.id) as available,max(m.ts) as latest FROM chats c LEFT JOIN messages m
            ON c.id=m.chat AND NOT m.deleted AND m.kind!='system' WHERE c.active
            GROUP BY c.id ORDER BY latest DESC""")
            ]
            for c in result:
                c["latest"] = fmt(c["latest"])
                c["synced"] = fmt(c["synced"] * 1000)
            return result

    def search(
        self,
        keyword="",
        chat="",
        sender="",
        start="",
        end="",
        mine=None,
        limit=20,
        message_id="",
        before_ms=None,
    ):
        where = ["c.active", "NOT m.deleted", "m.kind!='system'"]
        params = []
        for value, expr in [
            (keyword, "instr(lower(m.text),lower(?))"),
            (chat, "instr(lower(c.name||c.id),lower(?))"),
            (sender, 'instr(lower(coalesce(p.name,"")||m.sender),lower(?))'),
            (message_id, "m.id=?"),
        ]:
            if value:
                where.append(expr)
                params.append(value)
        if start:
            where.append("m.ts>=?")
            params.append(ms(start))
        if end:
            where.append("m.ts<?")
            params.append(ms(end))
        if mine is not None:
            where.append("m.mine=?")
            params.append(int(mine))
        if before_ms:
            where.append("m.ts<?")
            params.append(before_ms)
        params.append(max(1, min(100, int(limit))))
        sql = (
            """SELECT m.id,m.ts,c.name AS chat,m.chat AS chat_id,m.sender AS sender_id,
               p.name AS sender,m.mine,m.kind,m.text,m.parent,m.thread
               FROM messages m JOIN chats c ON c.id=m.chat LEFT JOIN people p ON p.id=m.sender
               WHERE """
            + " AND ".join(where)
            + " ORDER BY m.ts DESC,m.id DESC LIMIT ?"
        )
        with closing(self.connect()) as db:
            results = []
            for r in db.execute(sql, params):
                item = dict(r)
                item["time"] = fmt(r["ts"])
                item["text"] = clean(r["text"])
                item["mine"] = bool(r["mine"])
                if not item["sender"]:
                    item["sender"] = (
                        "应用" if r["sender_id"].startswith("cli_") else "未知"
                    )
                if message_id and r["kind"] == "merge_forward":
                    item["forwarded_quotes"] = [
                        {
                            "sender": x["name"] or x["sender"],
                            "time": fmt(x["ts"]),
                            "kind": x["kind"],
                            "text": clean(x["text"]),
                        }
                        for x in db.execute(
                            "SELECT q.*,p.name FROM quotes q LEFT JOIN people p ON p.id=q.sender WHERE q.wrapper=? ORDER BY q.ts LIMIT 100",
                            (r["id"],),
                        )
                    ]
                results.append(item)
            return results
