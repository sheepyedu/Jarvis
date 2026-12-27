"""Local Messages snapshot, shared by CLI and the fixed-purpose macOS helper.
Keep this module standalone and compatible with the Apple Python 3.9 runtime.
"""

import fcntl
import hashlib
import json
import os
import plistlib
import re
import sqlite3
import tempfile
import time
import unicodedata
from collections import Counter
from contextlib import closing, contextmanager
from pathlib import Path

from .. import filter_gate

HOME = Path.home() / "Library/Application Support/Jarvis/messages"
SOURCE = Path.home() / "Library/Messages/chat.db"
APPLE_EPOCH_MS = 978307200000
SECRET = re.compile(
    r"验证[号码]|校验码|动态(?:口令|密码|码)|一次性(?:口令|密码|代码)|安全码|"
    r"核销码|取件(?:码|号)|取货码|提货码|签收码|取餐码|登录码|确认码|授权码|"
    r"随机密码|密保|密码|口令|重设链接|驗證碼|認證碼|驗證代碼|"
    r"pass(?:word|code)|\botp\b|verification|验证码|one[ -]?time|"
    r"\b(?:security|login|sign[ -]?in|auth(?:entication)?|access|reset|confirmation|recovery)\s*code|"
    r"\bcode\b.{0,24}\d|\d.{0,25}\bcode\b|"
    r"(?:token|api[_ -]?key|secret|signature|[?&]code)\s*[:=]|\b(?:sk-|github_pat_|ghp_)[\w-]{10,}",
    re.IGNORECASE,
)
DIGITS = re.compile(r"(?<!\d)\d{4,8}(?!\d)")


def norm(s):
    return "".join(
        x
        for x in unicodedata.normalize("NFKC", s or "")
        if unicodedata.category(x) != "Cf" and x not in "\x00\ufffc"
    ).strip()


def sensitive(s):
    return bool(
        SECRET.search(s)
        or SECRET.search(re.sub(r"\s+", "", s))
        or re.search(r"(?<!\d)(?:\d[ -]?){4,8}(?!\d)", s)
        and re.search(r"码|code|PIN|验证|登入", s, re.IGNORECASE)
    )


def mask(s):
    return DIGITS.sub("[数字已隐藏]", s)


def label(value):
    s = norm(value)
    if not s or sensitive(s):
        return "未知"
    if "@" in s:
        return s[:1] + "***@***"
    if re.search(r"\d{3}", s):
        return "***" + re.sub(r"\D", "", s)[-3:]
    return s[:80]


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()[:32]


def stamp(value):
    n = int(value or 0)
    if not n:
        return 0
    divisor = (
        1000000
        if abs(n) > 10**16
        else 1000
        if abs(n) > 10**13
        else 1
        if abs(n) > 10**10
        else None
    )
    return APPLE_EPOCH_MS + (n // divisor if divisor else n * 1000)


def attributed(raw):
    """Decode only the first NSString, bounded by byte length and end marker."""
    if not raw or b"streamtyped" not in raw[:30]:
        return ""
    marker = raw.find(b"NSString", 0, 160)
    if marker < 0:
        return ""
    start = raw.find(b"\x01+", marker, marker + 32)
    if start < 0 or start + 2 >= len(raw):
        return ""
    pos = start + 2
    tag = raw[pos]
    pos += 1
    if tag in (129, 130):
        width = 2 if tag == 129 else 4
        size = int.from_bytes(raw[pos : pos + width], "little")
        pos += width
    elif tag < 128:
        size = tag
    else:
        return ""
    if size > 2_000_000 or raw[pos + size : pos + size + 1] != b"\x86":
        return ""
    try:
        return raw[pos : pos + size].decode("utf-8")
    except UnicodeError:
        return ""


def card(raw):
    """Do not unarchive native objects, URLs, actions, images or arbitrary data."""
    if not raw or len(raw) > 4_000_000 or not raw.startswith(b"bplist"):
        return ""
    try:
        plist = plistlib.loads(raw)
        objects = plist["$objects"]
        root = objects[plist["$top"]["root"].data]
        fields = {
            objects[k.data]: objects[v.data]
            for k, v in zip(root["NS.keys"], root["NS.objects"])
        }
        for key in ("AccessibilityLabel", "ldtext"):
            if isinstance(fields.get(key), str) and fields[key].strip():
                return fields[key]
    except (
        ValueError,
        IndexError,
        KeyError,
        TypeError,
        AttributeError,
        OverflowError,
        plistlib.InvalidFileException,
    ):
        return ""
    return ""


class Problem(Exception):
    pass


def write_json(path, data):
    fd, tmp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(data, f)
        os.replace(tmp, path)
    finally:
        Path(tmp).unlink(missing_ok=True)


@contextmanager
def readonly(path):
    try:
        db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=8)
    except sqlite3.Error:
        raise Problem("messages_unavailable") from None
    with closing(db):
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA query_only=ON")
        db.execute("PRAGMA trusted_schema=OFF")
        db.execute("PRAGMA temp_store=MEMORY")
        db.execute("BEGIN")
        yield db


REQUIRED = {
    "message": {
        "guid",
        "text",
        "date",
        "is_from_me",
        "service",
        "handle_id",
        "attributedBody",
        "date_retracted",
        "is_spam",
        "is_sent",
        "is_finished",
        "is_system_message",
        "schedule_state",
    },
    "chat": {"guid", "display_name", "chat_identifier", "is_blackholed", "style"},
    "chat_message_join": {"message_id", "chat_id"},
    "chat_recoverable_message_join": {"message_id"},
    "handle": {"id"},
}


def select_sql(db, with_body=True):
    cols = {}
    for table, required in REQUIRED.items():
        cols[table] = {r[1] for r in db.execute("PRAGMA table_info(" + table + ")")}
        if not required <= cols[table]:
            raise Problem("unsupported_schema")
    fields = [
        "c.guid chat_key",
        "c.display_name",
        "c.chat_identifier",
        "c.style",
        "m.service",
        "m.date",
        "m.is_from_me",
    ]
    if with_body:
        fields += ["m.guid", "m.text", "m.attributedBody", "h.id sender"]
        for key in (
            "subject",
            "associated_message_type",
            "cache_has_attachments",
            "date_edited",
            "reply_to_guid",
            "thread_originator_guid",
        ):
            fields.append("m." + key if key in cols["message"] else "NULL AS " + key)
        fields.append(
            "CASE WHEN length(m.payload_data)<=4000000 THEN m.payload_data END AS payload"
            if "payload_data" in cols["message"]
            else "NULL AS payload"
        )
    return (
        "SELECT "
        + ",".join(fields)
        + """ FROM chat_message_join j
      JOIN message m ON m.rowid=j.message_id JOIN chat c ON c.rowid=j.chat_id
      LEFT JOIN handle h ON h.rowid=m.handle_id
      WHERE NOT EXISTS (SELECT 1 FROM chat_recoverable_message_join r WHERE r.message_id=m.rowid)
      AND coalesce(m.date_retracted,0)=0 AND coalesce(m.is_spam,0)=0
      AND coalesce(m.is_system_message,0)=0 AND coalesce(c.is_blackholed,0)=0
      AND coalesce(m.schedule_state,0)=0 AND m.is_finished=1
      AND (m.is_from_me=0 OR m.is_sent=1) AND m.date>0 AND m.guid IS NOT NULL AND c.guid IS NOT NULL"""
    )


def chat_name(row):
    return label(
        row["display_name"]
        or ("群聊" if row["style"] == 43 else row["chat_identifier"])
    )


def decode(row, cid):
    text = norm(row["text"]) or norm(attributed(row["attributedBody"]))
    title = norm(card(row["payload"]))
    subject = norm(row["subject"])
    if any(sensitive(x) for x in (text, title, subject)):
        return None
    reaction = row["associated_message_type"] or 0
    kind = (
        "reaction"
        if 2000 <= reaction < 4000
        else "card"
        if title
        else "text"
        if text
        else "attachment"
        if row["cache_has_attachments"]
        else "unknown"
    )
    body = "\n".join(dict.fromkeys(x for x in [subject, text, title] if x))
    body = mask(body) or "[" + kind + "]"
    mine = bool(row["is_from_me"])
    parent = row["reply_to_guid"] or row["thread_originator_guid"]
    ts = stamp(row["date"])
    return (
        digest(row["guid"]),
        cid,
        chat_name(row),
        row["service"] or "unknown",
        ts,
        stamp(row["date_edited"]) or ts,
        "我" if mine else label(row["sender"]),
        "self" if mine else digest(row["sender"] or row["chat_key"]),
        int(mine),
        kind,
        body,
        digest(parent) if parent else None,
        int(bool(row["cache_has_attachments"])),
    )


SCHEMA = """CREATE TABLE IF NOT EXISTS events(
 id TEXT, chat_id TEXT, chat TEXT, service TEXT, ts INTEGER, updated INTEGER, actor TEXT,
 actor_id TEXT, mine INTEGER, kind TEXT, body TEXT, parent TEXT, attachment INTEGER,
 PRIMARY KEY(id,chat_id));
 CREATE INDEX IF NOT EXISTS event_time ON events(ts);
 CREATE INDEX IF NOT EXISTS chat_time ON events(chat_id,ts);"""


class MessagesConnector:
    source_name = "messages"

    def __init__(self, home=HOME, source=SOURCE):
        self.home = Path(home).expanduser().absolute()
        self.source = Path(source).expanduser().absolute()
        self.settings = self.home / "settings.json"
        self.db = self.home / "events.sqlite3"
        self.paused = self.home / "paused"
        self.state = self.home / "status.json"

    @contextmanager
    def locked(self):
        self.home.mkdir(parents=True, exist_ok=True, mode=0o700)
        with (self.home / "sync.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Problem("sync_busy") from None
            yield

    def identity(self):
        try:
            st = self.source.stat()
        except OSError:
            raise Problem("messages_unavailable") from None
        return digest(str(self.source) + ":" + str(st.st_ino))

    def probe(self):
        with readonly(self.source) as db:
            sql = select_sql(db, False)
            return {
                "accessible": True,
                "services": dict(
                    db.execute(
                        "SELECT service,count(*) FROM (" + sql + ") GROUP BY service"
                    )
                ),
            }

    def discover(self):
        with readonly(self.source) as db:
            sql = select_sql(db, False)
            return [
                {
                    "chat_id": digest(r["chat_key"]),
                    "chat": chat_name(r),
                    "count": r["n"],
                    "services": r["services"],
                }
                for r in db.execute(
                    "SELECT chat_key,display_name,chat_identifier,style,count(*) n,group_concat(distinct service) services FROM ("
                    + sql
                    + ") GROUP BY chat_key ORDER BY max(date) DESC"
                )
            ]

    def bind(self, all_chats=False, include=(), exclude=()):
        with self.locked():
            if bool(all_chats) == bool(include):
                raise Problem("choose_all_or_list")
            ids = {r["chat_id"] for r in self.discover()}
            chosen = (ids if all_chats else set(include)) - set(exclude)
            if (
                not chosen
                or not (set(include) | set(exclude)) <= ids
                or set(include) & set(exclude)
            ):
                raise Problem("invalid_selection")
            cfg = {
                "source": self.identity(),
                "all": bool(all_chats),
                "include": list(include),
                "exclude": list(exclude),
            }
            if (
                self.settings.exists()
                and json.loads(self.settings.read_text())["source"] != cfg["source"]
            ):
                raise Problem("source_changed")
            if self.db.exists():
                with closing(sqlite3.connect(self.db)) as db, db:
                    db.execute("PRAGMA secure_delete=ON")
                    db.execute("CREATE TEMP TABLE chosen(id TEXT PRIMARY KEY)")
                    db.executemany(
                        "INSERT INTO chosen VALUES(?)", [(x,) for x in chosen]
                    )
                    db.execute(
                        "DELETE FROM events WHERE chat_id NOT IN (SELECT id FROM chosen)"
                    )
            write_json(self.settings, cfg)
            return {"bound": True, "selected": len(chosen)}

    def sync(self):
        with self.locked():
            if self.paused.exists():
                return {"paused": True}
            if not self.settings.exists():
                raise Problem("not_bound")
            now = int(time.time())
            state = json.loads(self.state.read_text()) if self.state.exists() else {}
            try:
                result = self._sync(json.loads(self.settings.read_text()))
            except Exception as e:
                state.update(
                    last_attempt=now,
                    error=str(e) if isinstance(e, (Problem, filter_gate.FilterUnavailableError)) else type(e).__name__,
                )
                write_json(self.state, state)
                raise
            state = dict(result, last_attempt=now, last_ok=now, error=None)
            write_json(self.state, state)
            filter_gate.after_sync(self.source_name, **result)
            return state

    def _sync(self, cfg):
        if self.identity() != cfg["source"]:
            raise Problem("source_changed")
        self.db.touch(mode=0o600, exist_ok=True)
        with readonly(self.source) as src, closing(sqlite3.connect(self.db)) as db:
            sql = select_sql(src)
            db.execute("PRAGMA secure_delete=ON")
            db.execute("PRAGMA temp_store=MEMORY")
            db.executescript(SCHEMA)
            db.execute("CREATE TEMP TABLE snapshot AS SELECT * FROM events WHERE 0")
            db.execute("CREATE UNIQUE INDEX snapshot_key ON snapshot(id,chat_id)")
            stats = Counter(selected=0, filtered=0)
            with db:
                for row in src.execute(sql):
                    cid = digest(row["chat_key"])
                    if cid in cfg["exclude"] or (
                        not cfg["all"] and cid not in cfg["include"]
                    ):
                        continue
                    stats["selected"] += 1
                    event = decode(row, cid)
                    if event is None:
                        stats["filtered"] += 1
                        continue
                    db.execute(
                        "INSERT OR REPLACE INTO snapshot VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        event,
                    )
                stats["filtered"] += filter_gate.filter_stage(
                    db, "snapshot", self.home, "messages", cfg["source"],
                    lambda r: r[0] + ":" + r[1], 5, "message",
                )
                if self.identity() != cfg["source"]:
                    raise Problem("source_changed")
                stats["removed"] = db.execute(
                    "DELETE FROM events WHERE NOT EXISTS (SELECT 1 FROM snapshot s WHERE s.id=events.id AND s.chat_id=events.chat_id)"
                ).rowcount
                stats["changed_or_new"] = db.execute(
                    "INSERT OR REPLACE INTO events SELECT * FROM snapshot EXCEPT SELECT * FROM events"
                ).rowcount
            return dict(stats)
