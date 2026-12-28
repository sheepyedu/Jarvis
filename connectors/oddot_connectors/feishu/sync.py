"""Feishu history and incremental reconciliation."""

import concurrent.futures
import contextlib
import fcntl
import json
import os
import sqlite3
import tempfile
import time
from pathlib import Path

from .. import filter_gate
from .extra import supplement
from .query import Reader
from .transport import DEFAULT_HOME, OfficialCLI, Problem, Transport


def atomic(path, value):
    fd, tmp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(value, f)
        os.replace(tmp, path)
    finally:
        Path(tmp).unlink(missing_ok=True)


def pages(get, path, **params):
    seen = set()
    while True:
        d = get(path, **params)
        yield from d.get("items") or []
        if not d.get("has_more"):
            return
        t = d.get("page_token")
        if not t or t in seen:
            raise Problem("pagination")
        params["page_token"] = t
        seen.add(t)


def plain(obj):
    if isinstance(obj, str):
        return obj
    if isinstance(obj, list):
        return "".join(map(plain, obj))
    if not isinstance(obj, dict):
        return ""
    tag = obj.get("tag")
    if tag == "at":
        return "@" + str(obj.get("user_name") or obj.get("user_id", ""))
    if tag in ["img", "media", "emotion"]:
        return "[" + tag + "]"
    if "text" in obj:
        return plain(obj["text"]) + (" " + str(obj["href"]) if obj.get("href") else "")
    if "content" in obj and isinstance(obj["content"], list):
        return "\n".join(
            filter(
                None,
                [plain(obj.get("title"))] + [plain(line) for line in obj["content"]],
            )
        )
    return str(obj.get("file_name") or obj.get("title") or obj.get("summary") or "")


def body(m):
    if m.get("deleted"):
        return ""
    v = m.get("body", {}).get("content", "")
    try:
        d = json.loads(v)
    except (TypeError, ValueError):
        d = v
    text = plain(d) or "[" + m["msg_type"] + "]"
    for a in sorted(m.get("mentions") or [], key=lambda a: -len(a.get("key", ""))):
        if a.get("key") and a.get("name"):
            text = text.replace(a["key"], "@" + a["name"])
    return text


def init(db, uid):
    db.executescript("""
    PRAGMA secure_delete=ON;
    CREATE TABLE IF NOT EXISTS account(uid TEXT PRIMARY KEY);
    CREATE TABLE IF NOT EXISTS chats(id TEXT PRIMARY KEY,name TEXT,mode TEXT,external INTEGER,active INTEGER,synced INTEGER DEFAULT 0,members INTEGER DEFAULT 0,error TEXT);
    CREATE TABLE IF NOT EXISTS people(id TEXT PRIMARY KEY,name TEXT);
    CREATE TABLE IF NOT EXISTS messages(id TEXT PRIMARY KEY,chat TEXT,ts INTEGER,updated INTEGER,sender TEXT,mine INTEGER,kind TEXT,text TEXT,deleted INTEGER,parent TEXT,thread TEXT);
    CREATE TABLE IF NOT EXISTS checked(id TEXT PRIMARY KEY,at INTEGER);
    CREATE TABLE IF NOT EXISTS quotes(wrapper TEXT, ref TEXT, ts INTEGER, sender TEXT, kind TEXT, text TEXT, PRIMARY KEY(wrapper,ref));
    CREATE INDEX IF NOT EXISTS by_chat ON messages(chat,ts);
    CREATE INDEX IF NOT EXISTS by_time ON messages(ts);
    """)
    identity = db.execute("SELECT uid FROM account").fetchone()
    if identity and identity[0] != uid:
        raise Problem("account_changed")
    db.execute("INSERT OR IGNORE INTO account VALUES(?)", (uid,))
    db.commit()


def save(db, m, cid, uid):
    if m.get("chat_id") != cid:
        raise Problem("chat_mismatch")
    info = m.get("sender")
    sender = info.get("id") if isinstance(info, dict) else None
    sender = sender.strip() if isinstance(sender, str) else ""
    if not sender and not m.get("deleted"):
        sender = "unknown"
    for mention in m.get("mentions") or []:
        if (
            not m.get("deleted")
            and str(mention.get("id", "")).startswith("ou_")
            and mention.get("name")
        ):
            db.execute(
                "INSERT OR IGNORE INTO people VALUES(?,?)",
                (mention["id"], mention["name"]),
            )
    ts = int(m["create_time"])
    db.execute(
        """INSERT INTO messages VALUES(?,?,?,?,?,?,?,?,?,?,?)
    ON CONFLICT(id) DO UPDATE SET updated=excluded.updated,kind=excluded.kind,text=excluded.text,
    sender=CASE WHEN excluded.deleted OR excluded.sender='unknown'
                THEN messages.sender ELSE excluded.sender END,
    mine=CASE WHEN excluded.deleted OR excluded.sender='unknown'
              THEN messages.mine ELSE excluded.mine END,
    deleted=excluded.deleted,parent=excluded.parent,thread=excluded.thread
    WHERE messages.deleted=0 AND (excluded.deleted OR excluded.updated>=messages.updated)""",
        (
            m["message_id"],
            cid,
            ts,
            int(m.get("update_time") or ts),
            sender,
            int(sender == uid),
            m["msg_type"],
            body(m),
            int(bool(m.get("deleted"))),
            m.get("parent_id") or m.get("root_id"),
            m.get("thread_id"),
        ),
    )


class FeishuConnector(Reader):
    """Each application/user pair owns a separate directory."""

    def __init__(self, home=DEFAULT_HOME, transport: Transport | None = None):
        super().__init__(home)
        if transport is None and (self.home/"use-token").exists():
            from ..auth import load
            from .oauth import get_token
            from .transport import UserTokenHTTP
            creds=load("feishu","default")
            transport = UserTokenHTTP(creds["app"],lambda: get_token(self.home))
        self.transport = transport or OfficialCLI(self.home)

    def pages(self, path, **params):
        return pages(self.transport.get, path, **params)

    @contextlib.contextmanager
    def locked(self):
        self.home.mkdir(parents=True, mode=0o700, exist_ok=True)
        with (self.home / "sync.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Problem("sync_busy") from None
            yield

    def discover(self):
        app, uid, name = self.transport.identity()
        chats = [
            {k: c.get(k) for k in ("chat_id", "name", "chat_mode", "external")}
            for c in self.pages(
                "chats", types="group,p2p", sort_type="ByActiveTimeDesc", page_size=100
            )
            if c.get("chat_status") == "normal" and c.get("p2p_target_type") != "bot"
        ]
        return {"app": app, "user": uid, "name": name, "chats": chats}

    def bind(self, *, all_chats=False, include=(), exclude=()):
        with self.locked():
            if bool(include) == bool(all_chats):
                raise Problem("choose_all_or_list")
            info = self.discover()
            ids = {c["chat_id"] for c in info["chats"]}
            if not set(include) <= ids or set(include) & set(exclude):
                raise Problem("invalid_selection")
            old = self.home / "settings.json"
            if old.exists():
                prior = json.loads(old.read_text())
                if any(prior[k] != info[k] for k in ["app", "user"]):
                    raise Problem("wrong_profile")
            cfg = {
                "app": info["app"],
                "user": info["user"],
                "include": list(include),
                "exclude": list(exclude),
                "scope": "all" if all_chats else "selected",
            }
            # Hide deselected history immediately, even before the next successful pull.
            if self.db.exists():
                with contextlib.closing(sqlite3.connect(self.db)) as db:
                    init(db, info["user"])
                    db.execute("UPDATE chats SET active=0")
                    db.commit()
            atomic(old, cfg)
            return {
                "connected": True,
                "scope": cfg["scope"],
                "selected": len((ids if all_chats else set(include)) - set(exclude)),
            }

    def sync(self, full=False):
        with self.locked():
            if (self.home / "paused").exists():
                return {"paused": True}
            try:
                result = self._sync(full)
            except Exception as exc:
                code = str(exc) if isinstance(exc, (Problem, filter_gate.FilterUnavailableError)) else type(exc).__name__
                atomic(
                    self.home / "status.json",
                    {"time": int(time.time()), "errors": [code]},
                )
                raise
            atomic(self.home / "status.json", dict(time=int(time.time()), **result))
            filter_gate.after_sync("feishu", records=result["total"])
            return result

    def _sync(self, full):
        settings = self.home / "settings.json"
        if not settings.exists():
            raise Problem("not_bound")
        cfg = json.loads(settings.read_text())
        # Compatibility with the first deployment, where [] meant all chats.
        if "scope" not in cfg:
            cfg["scope"] = "selected" if cfg["include"] else "all"
        if cfg["scope"] not in ("all", "selected") or (
            cfg["scope"] == "selected" and not cfg["include"]
        ):
            raise Problem("invalid_scope")
        app, uid, name = self.transport.identity()
        if not uid or uid != cfg["user"] or app != cfg["app"]:
            raise Problem("wrong_profile")
        end = int(time.time())
        self.db.touch(mode=0o600, exist_ok=True)
        with contextlib.closing(sqlite3.connect(self.db, timeout=30)) as db:
            init(db, uid)
            chats = {
                c["chat_id"]: c
                for c in self.pages(
                    "chats",
                    types="group,p2p",
                    sort_type="ByActiveTimeDesc",
                    page_size=100,
                )
                if c.get("chat_status") == "normal"
                and c.get("p2p_target_type") != "bot"
                and c["chat_id"] not in cfg["exclude"]
                and (cfg["scope"] == "all" or c["chat_id"] in cfg["include"])
            }
            db.execute("UPDATE chats SET active=0")
            for cid, c in chats.items():
                db.execute(
                    """INSERT INTO chats(id,name,mode,external,active) VALUES(?,?,?,?,1)
                  ON CONFLICT(id) DO UPDATE SET name=excluded.name,mode=excluded.mode,external=excluded.external,active=1""",
                    (
                        cid,
                        c.get("name") or cid,
                        c["chat_mode"],
                        int(c.get("external", False)),
                    ),
                )
                if c.get("p2p_target_id") and c.get("name"):
                    db.execute(
                        "INSERT OR REPLACE INTO people VALUES(?,?)",
                        (c["p2p_target_id"], c["name"]),
                    )
            db.execute("INSERT OR REPLACE INTO people VALUES(?,?)", (uid, name))
            db.commit()
            db.execute(
                "CREATE TABLE IF NOT EXISTS audits(id TEXT PRIMARY KEY,at INTEGER)"
            )
            # Re-check one older history per day, in addition to the rolling overlap.
            due = (
                db.execute("SELECT coalesce(max(at),0) FROM audits").fetchone()[0]
                < end - 86400
            )
            audit_id = None
            if due and not full:
                row = db.execute(
                    "SELECT c.id FROM chats c LEFT JOIN audits a ON a.id=c.id WHERE c.active ORDER BY coalesce(a.at,0),c.id LIMIT 1"
                ).fetchone()
                if row:
                    audit_id = row[0]
            before = db.execute("SELECT count(*) FROM messages").fetchone()[0]
            gated = filter_gate.enabled(filter_gate.root_for(self.home), "feishu")
            if gated:
                # One publication transaction across chat pages, replies and forwards.
                db.execute("BEGIN IMMEDIATE")
                result = [self.pull(c, uid, end, full or c["chat_id"] == audit_id, db)
                          for c in chats.values()]
            else:
                with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
                    result = list(
                        pool.map(
                            lambda c: self.pull(
                                c, uid, end, full or c["chat_id"] == audit_id
                            ),
                            chats.values(),
                        )
                    )
            extra = supplement(
                db, uid, end, full, self.transport.get, self.pages, self.save_batch,
                body, Problem, self.home, gated,
            )
            for cid, (_, errs) in zip(chats, result):
                if (full or cid == audit_id) and not errs:
                    db.execute("INSERT OR REPLACE INTO audits VALUES(?,?)", (cid, end))
            db.commit()
            total = db.execute("SELECT count(*) FROM messages").fetchone()[0]
            return {
                "chats": len(chats),
                "seen": sum(n for n, _ in result),
                "new": total - before,
                "errors": extra + [e for _, es in result for e in es],
                "total": total,
            }

    def save_batch(self, db, rows, cid, uid):
        if any(m.get("chat_id") != cid for m in rows):
            raise Problem("chat_mismatch")
        kept, dropped = filter_gate.apply_filter(
            filter_gate.root_for(self.home), "feishu", rows, scope=uid, record_type="message",
            record_id=lambda m: m["message_id"],
            revision=lambda m: m.get("update_time") or m["create_time"],
            payload=lambda m: {**m, "body": body(m)},
        )
        if dropped:
            # A withdrawn parent is no longer discovered by the thread poll.
            # Purge the now-unreachable cached replies and their forwarded quotes.
            db.execute("CREATE TEMP TABLE IF NOT EXISTS revoked(id TEXT PRIMARY KEY)")
            db.execute("DELETE FROM revoked")
            db.executemany("INSERT INTO revoked VALUES(?)", ((key,) for key in dropped))
            dropped = {key for (key,) in db.execute("""
                WITH RECURSIVE removed(id) AS (
                    SELECT id FROM revoked UNION
                    SELECT m.id FROM messages m JOIN removed r ON m.parent=r.id
                ) SELECT id FROM removed
            """)}
            db.executemany("DELETE FROM messages WHERE id=?", ((key,) for key in dropped))
            db.executemany("DELETE FROM quotes WHERE wrapper=? OR ref=?",
                           ((key, key) for key in dropped))
            db.executemany("DELETE FROM checked WHERE id=?", ((key,) for key in dropped))
        for m in kept:
            save(db, m, cid, uid)

    def pull(self, c, uid, end, full, shared=None):
        cid = c["chat_id"]
        connection = (contextlib.nullcontext(shared) if shared is not None else
                      contextlib.closing(sqlite3.connect(self.db, timeout=30)))
        with connection as db:
            last, members = db.execute(
                "SELECT synced,members FROM chats WHERE id=?", (cid,)
            ).fetchone()
            issues = []
            count = 0
            if c["chat_mode"] == "group" and end - members >= 86400:
                try:
                    people = [
                        (m["member_id"], m["name"])
                        for m in self.pages(
                            "chats/" + cid + "/members",
                            page_size=100,
                            member_id_type="open_id",
                        )
                        if m.get("name")
                    ]
                    db.executemany("INSERT OR REPLACE INTO people VALUES(?,?)", people)
                    db.execute("UPDATE chats SET members=? WHERE id=?", (end, cid))
                    if shared is None:
                        db.commit()
                except Problem as exc:
                    issues.append("members:" + str(exc))
            kw = {
                "container_id_type": "chat",
                "container_id": cid,
                "page_size": 50,
                "sort_type": "ByCreateTimeDesc",
                "end_time": str(end),
            }
            if last and not full:
                kw["start_time"] = str(max(0, last - 7200))
            try:
                for batch in filter_gate.chunks(self.pages("messages", **kw), 50):
                    self.save_batch(db, batch, cid, uid)
                    count += len(batch)
                    if shared is None:
                        db.commit()
                db.execute("UPDATE chats SET synced=? WHERE id=?", (end, cid))
            except Problem as exc:
                issues.append("messages:" + str(exc))
            db.execute("UPDATE chats SET error=? WHERE id=?", (",".join(issues), cid))
            if shared is None:
                db.commit()
            return count, issues
