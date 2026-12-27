"""WhatsApp for Mac. Local, selected text only. No network or client automation."""

import json
import sqlite3
import time
from contextlib import closing, contextmanager
from pathlib import Path

from .. import filter_gate
from ..messages import MessagesConnector, Problem
from ..messages.engine import (
    APPLE_EPOCH_MS,
    SCHEMA,
    digest,
    label,
    norm,
    readonly,
    sensitive,
    write_json,
)

HOME = Path.home() / "Library/Application Support/Jarvis/whatsapp"
SOURCE = (
    Path.home()
    / "Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite"
)
REQUIRED = {
    "Z_METADATA": "Z_UUID",
    "ZWACHATSESSION": "Z_PK ZCONTACTJID ZPARTNERNAME ZHIDDEN ZREMOVED ZARCHIVED",
    "ZWAMESSAGE": "ZCHATSESSION ZISFROMME ZTEXT ZSTANZAID ZMESSAGEDATE ZMESSAGETYPE ZGROUPEVENTTYPE ZMESSAGEERRORSTATUS ZGROUPMEMBER ZFROMJID ZPUSHNAME",
    "ZWAGROUPMEMBER": "Z_PK ZCHATSESSION ZMEMBERJID ZCONTACTNAME",
}
CHATS = """SELECT Z_PK, ZCONTACTJID, ZPARTNERNAME FROM ZWACHATSESSION
 WHERE ZHIDDEN=0 AND ZREMOVED=0 AND ZARCHIVED=0 AND ZCONTACTJID IS NOT NULL"""
TEXT = """SELECT m.ZCHATSESSION, m.ZISFROMME, m.ZSTANZAID, m.ZMESSAGEDATE,
 m.ZTEXT, m.ZFROMJID, m.ZPUSHNAME, g.ZMEMBERJID, g.ZCONTACTNAME
 FROM ZWAMESSAGE m LEFT JOIN ZWAGROUPMEMBER g
 ON g.Z_PK=m.ZGROUPMEMBER AND g.ZCHATSESSION=m.ZCHATSESSION
 WHERE m.ZMESSAGETYPE=0 AND coalesce(m.ZGROUPEVENTTYPE,0)=0
 AND coalesce(m.ZMESSAGEERRORSTATUS,0)=0 AND m.ZISFROMME IN (0,1)
 AND m.ZMESSAGEDATE>0 AND m.ZSTANZAID<>'' AND m.ZTEXT IS NOT NULL
 AND m.ZCHATSESSION IN ({})"""


def store_id(db):
    for table, fields in REQUIRED.items():
        if not set(fields.split()) <= {
            r[1] for r in db.execute(f"PRAGMA table_info({table})")
        }:
            raise Problem("unsupported_schema")
    ids = db.execute("SELECT Z_UUID FROM Z_METADATA LIMIT 2").fetchall()
    if len(ids) != 1 or not ids[0][0]:
        raise Problem("unknown_store")
    return digest("whatsapp:" + str(ids[0][0]))


def visible(db, key):
    out = {}
    for pk, jid, name in db.execute(CHATS):
        if not jid.endswith(("@lid", "@s.whatsapp.net", "@g.us", "@c.us")):
            continue
        group = jid.endswith("@g.us")
        out[pk] = (
            digest(key + ":" + jid),
            label(name or ("群聊" if group else jid)),
            group,
            jid,
        )
    return out


def event(row, chat, key):
    cid, name, group, jid = chat
    body = norm(row["ZTEXT"])
    if not body or sensitive(body):
        return None
    mine = bool(row["ZISFROMME"])
    if mine:
        actor, aid = "我", "self"
    elif group:
        member = row["ZMEMBERJID"] or row["ZFROMJID"]
        if member and member.endswith("@g.us"):
            member = None
        aid = digest(key + ":" + member) if member else None
        actor = label(row["ZCONTACTNAME"] or row["ZPUSHNAME"] or member)
    else:
        actor, aid = name, digest(key + ":" + jid)
    ts = APPLE_EPOCH_MS + round(row["ZMESSAGEDATE"] * 1000)
    mid = digest(cid + ":" + str(int(mine)) + ":" + row["ZSTANZAID"])
    return (
        mid,
        cid,
        name,
        "WhatsApp",
        ts,
        ts,
        actor,
        aid,
        int(mine),
        "text",
        body,
        None,
        0,
    )


class WhatsAppConnector(MessagesConnector):
    """Reuse only the local lock, cache query, scope and synchronization lifecycle."""

    source_name = "whatsapp"

    def __init__(self, home=HOME, source=SOURCE):
        super().__init__(home, source)

    @contextmanager
    def opened(self):
        try:
            with readonly(self.source) as db:
                yield db, store_id(db)
        except Problem as e:
            if str(e) == "messages_unavailable":
                raise Problem("whatsapp_unavailable") from None
            raise
        except sqlite3.DatabaseError as e:
            if getattr(e, "sqlite_errorcode", None) == sqlite3.SQLITE_NOTADB:
                raise Problem("unsupported_store") from None
            raise

    def identity(self):
        with self.opened() as (_, key):
            return key

    def discover(self):
        with self.opened() as (db, key):
            return [
                {"chat_id": cid, "chat": name, "group": group}
                for cid, name, group, _ in visible(db, key).values()
            ]

    def probe(self):
        with self.opened() as (db, key):
            return {
                "accessible": True,
                "visible_chats": len(visible(db, key)),
                "matches_binding": json.loads(self.settings.read_text())["source"]
                == key
                if self.settings.exists()
                else None,
            }

    def bind(self, all_chats=False, include=(), exclude=()):
        if self.db.exists():
            with readonly(self.db) as db:
                old = db.execute("SELECT source FROM binding").fetchone()
                if not old or old[0] != self.identity():
                    raise Problem("source_changed")
        return super().bind(all_chats, include, exclude)

    def _approved(self, cursor, chats, key, stats):
        def events():
            for row in cursor:
                stats["selected"] += 1
                item = event(row, chats[row["ZCHATSESSION"]], key)
                if item is None:
                    stats["filtered"] += 1
                else:
                    yield item

        if not filter_gate.enabled(filter_gate.root_for(self.home), "whatsapp"):
            yield from events()
            return
        for rows in filter_gate.chunks(events()):
            kept, dropped = filter_gate.filter_tuples(
                self.home, "whatsapp", rows,
                "id chat_id chat service ts updated actor actor_id mine kind body parent attachment",
                scope=key, record_type="message", rev=5,
            )
            stats["filtered"] += len(dropped)
            # Only approved ids enter seen. The final DELETE also withdraws old approvals.
            yield from kept

    def _sync(self, cfg):
        with self.opened() as (src, key):
            if key != cfg["source"]:
                raise Problem("source_changed")
            chats = visible(src, key)
            chosen = [
                pk
                for pk, (cid, *_) in chats.items()
                if cid not in cfg["exclude"] and (cfg["all"] or cid in cfg["include"])
            ]
            self.db.touch(mode=0o600, exist_ok=True)
            with closing(sqlite3.connect(self.db)) as db:
                db.execute("PRAGMA secure_delete=ON")
                db.execute("PRAGMA temp_store=MEMORY")
                if db.execute("PRAGMA user_version").fetchone()[0] not in (0, 1):
                    raise Problem("unsupported_cache")
                db.executescript(
                    SCHEMA
                    + """
                    CREATE TABLE IF NOT EXISTS binding(source TEXT PRIMARY KEY);
                    CREATE TEMP TABLE seen(id TEXT PRIMARY KEY);
                    PRAGMA user_version=1;"""
                )
                stats = {
                    "selected": 0,
                    "filtered": 0,
                    "changed_or_new": 0,
                    "visible_chats": len(chats),
                    "selected_chats": len(chosen),
                }
                with db:
                    bound = db.execute("SELECT source FROM binding").fetchone()
                    if bound and bound[0] != key:
                        raise Problem("source_changed")
                    db.execute("INSERT OR IGNORE INTO binding VALUES(?)", (key,))
                    for i in range(0, len(chosen), 400):
                        batch = chosen[i : i + 400]
                        sql = TEXT.format(",".join("?" for _ in batch))
                        for item in self._approved(src.execute(sql, batch), chats, key, stats):
                            db.execute(
                                "INSERT OR IGNORE INTO seen VALUES(?)", (item[0],)
                            )
                            prev = db.execute(
                                "SELECT * FROM events WHERE id=? AND chat_id=?",
                                item[:2],
                            ).fetchone()
                            if prev and prev[:5] + prev[6:] == item[:5] + item[6:]:
                                continue
                            if prev:
                                item = (
                                    *item[:5],
                                    max(int(time.time() * 1000), prev[5] + 1),
                                    *item[6:],
                                )
                            db.execute(
                                "INSERT OR REPLACE INTO events VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                                item,
                            )
                            stats["changed_or_new"] += 1
                    if self.identity() != key:
                        raise Problem("source_changed")
                    stats["removed"] = db.execute(
                        "DELETE FROM events WHERE id NOT IN (SELECT id FROM seen)"
                    ).rowcount
                    stats["available"] = db.execute(
                        "SELECT count(*) FROM events"
                    ).fetchone()[0]
                return stats

    def background(self):
        start = time.time_ns()
        try:
            info = self.sync()
            report = {
                "verified": not info.get("paused", False),
                "available": info.get("available"),
                "changed_or_new": info.get("changed_or_new"),
            }
        except Exception as exc:
            write_json(
                self.home / "background.json",
                {
                    "start": start,
                    "verified": False,
                    "error": str(exc)
                    if isinstance(exc, Problem)
                    else type(exc).__name__,
                },
            )
            raise
        write_json(self.home / "background.json", dict(start=start, **report))
