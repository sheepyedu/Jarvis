"""Receive explicit timeline observations or import a user-supplied X archive."""

import json
import os
import re
import sqlite3
import tempfile
import time
from contextlib import closing, contextmanager
from datetime import UTC, datetime
from pathlib import Path

from .. import filter_gate

HOME = Path.home() / "Library/Application Support/Jarvis/x"
ACTIONS = {"post", "reply", "like", "bookmark", "history"}
HANDLE = re.compile(r"[A-Za-z0-9_]{1,15}")
ID = re.compile(r"[1-9][0-9]{0,19}")


class Problem(Exception):
    pass


def handle(s):
    value = s.lstrip("@").lower()
    if not HANDLE.fullmatch(value):
        raise Problem("invalid_handle")
    return value


def atomic(file, obj):
    fd, tmp = tempfile.mkstemp(dir=file.parent)
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(obj, f, ensure_ascii=False)
        os.replace(tmp, file)
    finally:
        Path(tmp).unlink(missing_ok=True)


def clean(s):
    if not isinstance(s, str):
        raise Problem("invalid_text")
    if re.search(
        r"(?i)验证码|一次性密码|verification code|password\s*[:=]|bearer\s+\S+|(?:sk-|github_pat_|ghp_)[\w-]{10,}|(?:access_token|token|api_key|secret)=",
        s,
    ):
        return "[敏感内容已隐藏]"
    s = re.sub(r"https?://[^\s]+", "[链接]", s)
    s = re.sub(r"[\w.+-]+@[\w.-]+\.[A-Za-z]+", "[邮箱]", s)
    return re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f]", "", s).strip()[:4000]


def timestamp(s):
    if not s:
        return None
    try:
        d = datetime.fromisoformat(s)
    except ValueError:
        d = datetime.strptime(s, "%a %b %d %H:%M:%S %z %Y")
    if d.tzinfo is None:
        raise Problem("missing_timezone")
    return int(d.timestamp() * 1000)


def now():
    return int(datetime.now(UTC).timestamp() * 1000)


FIELDS = "account kind id author published first_seen last_seen body partial source"
SCHEMA = """
CREATE TABLE IF NOT EXISTS events(account TEXT,kind TEXT,id TEXT,author TEXT,published INTEGER,
 first_seen INTEGER,last_seen INTEGER,body TEXT,partial INTEGER,source TEXT,
 PRIMARY KEY(account,kind,id));
CREATE INDEX IF NOT EXISTS by_time ON events(last_seen);
CREATE TABLE IF NOT EXISTS observations(account TEXT PRIMARY KEY,at INTEGER,category TEXT,n INTEGER);
"""


class Engine:
    def __init__(self, home=HOME):
        self.home = Path(home).expanduser().absolute()
        self.cfg = self.home / "settings.json"
        self.db = self.home / "events.sqlite3"
        self.paused = self.home / "paused"

    def settings(self):
        if not self.cfg.exists():
            raise Problem("not_bound")
        return json.loads(self.cfg.read_text())

    def bind(self, account, kinds):
        account = handle(account)
        if not kinds or not set(kinds) <= ACTIONS:
            raise Problem("invalid_scope")
        self.home.mkdir(mode=0o700, parents=True, exist_ok=True)
        if self.cfg.exists() and self.settings()["account"] != account:
            raise Problem("account_changed")
        if self.db.exists():
            with closing(self.read()) as d:
                if d.execute(
                    "SELECT 1 FROM events WHERE account<>? LIMIT 1", (account,)
                ).fetchone():
                    raise Problem("different_cache")
        cfg = {"account": account, "kinds": sorted(set(kinds))}
        if self.cfg.exists() and self.settings().get("archive_uid"):
            cfg["archive_uid"] = self.settings()["archive_uid"]
        atomic(self.cfg, cfg)
        return cfg

    def read(self):
        d = sqlite3.connect(self.db.as_uri() + "?mode=ro", uri=True, timeout=10)
        d.row_factory = sqlite3.Row
        d.execute("PRAGMA query_only=on")
        return d

    @contextmanager
    def writer(self, cfg):
        self.db.touch(mode=0o600, exist_ok=True)
        with closing(sqlite3.connect(self.db, timeout=10)) as d, d:
            d.execute("PRAGMA secure_delete=ON")
            d.executescript(SCHEMA)
            d.execute("BEGIN IMMEDIATE")
            if self.settings() != cfg or self.paused.exists():
                raise Problem("binding_changed")
            yield d

    def accept(self, account, category, entries, origin="extension"):
        if self.paused.exists():
            raise Problem("paused")
        cfg = self.settings()
        who = handle(account)
        if cfg["account"] != who:
            raise Problem("account_changed")
        if category not in cfg["kinds"]:
            raise Problem("scope_denied")
        if not isinstance(entries, list) or len(entries) > 500:
            raise Problem("invalid_batch")
        seen = now()
        rows = {}
        for e in entries:
            kind = e.get("kind")
            if kind != category:
                raise Problem("mixed_scope")
            key = str(e["id"])
            if not ID.fullmatch(key):
                raise Problem("bad_id")
            author = handle(e["author"]) if e.get("author") else None
            if kind in ("post", "reply") and author != who:
                raise Problem("wrong_author")
            if origin == "extension" and not author:
                raise Problem("missing_author")
            text = clean(e.get("text", ""))
            published = timestamp(e.get("published"))
            partial = (
                bool(e.get("partial", True)) or not text or text != e.get("text", "")
            )
            rows[key] = (
                who,
                kind,
                key,
                author,
                published,
                seen,
                seen,
                text,
                int(partial),
                origin,
            )
        with self.writer(cfg) as d:
            def approve(candidates, record_type):
                return filter_gate.filter_tuples(
                    self.home, "x", candidates, FIELDS, scope=(who, category),
                    record_type=record_type, key=2, rev=4, omit=("first_seen", "last_seen"),
                )

            incoming = rows.values()
            approved, dropped = approve(incoming, "event")
            if approved is not incoming:
                # The upsert preserves a longer, complete version over a partial
                # observation. Do not let that bypass a changed policy.
                retained = []
                for row in approved:
                    prior = d.execute(
                        "SELECT * FROM events WHERE account=? AND kind=? AND id=?", row[:3]
                    ).fetchone()
                    if prior and prior[7] != row[7] and (
                        prior[8] < row[8] or prior[8] == row[8] and len(prior[7]) > len(row[7])
                    ):
                        retained.append(prior)
                if retained:
                    checked, revoked = approve(retained, "retained_event")
                    dropped.update(revoked)
                    if checked != retained:
                        d.executemany("INSERT OR REPLACE INTO events VALUES(?,?,?,?,?,?,?,?,?,?)", checked)
            d.executemany("DELETE FROM events WHERE account=? AND kind=? AND id=?",
                          ((who, category, key) for key in dropped))
            before = d.execute("SELECT count(*) FROM events").fetchone()[0]
            d.executemany(
                """INSERT INTO events VALUES(?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(account,kind,id) DO UPDATE SET last_seen=excluded.last_seen,
             author=coalesce(excluded.author,events.author),published=coalesce(excluded.published,events.published),
             body=CASE WHEN excluded.partial<events.partial OR (excluded.partial=events.partial AND length(excluded.body)>=length(events.body)) THEN excluded.body ELSE events.body END,
             partial=min(events.partial,excluded.partial),source=CASE WHEN events.source=excluded.source THEN events.source ELSE 'multiple' END""",
                approved,
            )
            if origin == "extension":
                d.execute(
                    "INSERT OR REPLACE INTO observations VALUES(?,?,?,?)",
                    (who, seen, category, len(rows)),
                )
            count = d.execute("SELECT count(*) FROM events").fetchone()[0]
        # Archive binding may own a larger transaction around several accepts.
        if origin == "extension" or type(self).writer is Engine.writer:
            filter_gate.after_sync("x", records=len(approved))
        return {
            "ok": True,
            "observed": len(rows),
            "new": count - before,
            "category": category,
        }

    def delivery(self, category=""):
        if self.cfg.exists() and self.settings().get("mode") == "archive":
            return False
        # X is push-only. A frequency is a per-category delivery limit, never
        # permission for Jarvis to launch a browser or retrieve additional pages.
        from ..jarvis.timing import DEFAULT_MINUTES, preference

        rule = preference(self.home.parent, "x")
        if not rule.get("enabled", True):
            return False
        minutes = rule.get("minutes", DEFAULT_MINUTES)
        if minutes < 0:
            return True
        if minutes == 0:
            return 0 <= time.time() - rule.get("manualAt", 0) < 300
        if not category or not self.db.exists():
            return True
        with closing(self.read()) as db:
            row = db.execute(
                "SELECT MAX(last_seen) FROM events WHERE account=? AND kind=? AND source IN ('extension','multiple')",
                (self.settings()["account"], category),
            ).fetchone()
        return not row[0] or now() - row[0] >= minutes * 60000

    def receive(self, packet):
        if packet.get("op") == "probe":
            cfg = self.settings()
            return {
                "account": cfg["account"],
                "kinds": cfg["kinds"],
                "ok": True,
                "paused": self.paused.exists() or not self.delivery(),
            }
        if packet.get("op") != "observe":
            raise Problem("invalid_operation")
        if not self.delivery(packet["category"]):
            return {"ok": True, "observed": 0, "new": 0, "deferred": True}
        return self.accept(packet["account"], packet["category"], packet["entries"])
