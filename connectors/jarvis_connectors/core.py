"""Provider-independent bounded snapshot store."""

import contextlib
import hashlib
import json
import os
import re
import sqlite3
import time
from collections.abc import Iterable
from dataclasses import asdict, dataclass, field
from datetime import UTC, datetime
from typing import Protocol

from . import accounts, filter_gate

ROOT = accounts.root() / "connectors"


def key(kind, profile):
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", profile):
        raise ValueError("profile")
    return f"{kind}:{profile}"


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def utc(ts=None):
    return datetime.fromtimestamp(time.time() if ts is None else ts, UTC).isoformat(
        timespec="seconds"
    )


@dataclass
class Item:
    id: str
    updated: str
    title: str
    body: str
    actor: str = ""
    url: str = ""
    meta: dict = field(default_factory=dict)


class Source(Protocol):
    def identity(self) -> str: ...
    def items(self, limit: int, previous: dict[str, Item]) -> Iterable[Item]: ...


class Http:
    def __init__(self, base, token, **headers):
        import requests
        from requests.adapters import HTTPAdapter
        from urllib3.util.retry import Retry

        self.base = base
        self.session = requests.Session()
        self.session.headers.update({"Authorization": f"Bearer {token}", **headers})
        self.session.mount(
            "https://",
            HTTPAdapter(
                max_retries=Retry(
                    total=3,
                    allowed_methods={"GET", "POST"},
                    backoff_factor=0.8,
                    status_forcelist=(429, 500, 502, 503, 504),
                )
            ),
        )

    def request(self, path, **kwargs):
        r = self.session.request(
            "POST" if "json" in kwargs else "GET",
            self.base + path,
            timeout=(8, 35),
            allow_redirects=False,
            **kwargs,
        )
        if r.status_code != 200:
            raise RuntimeError("http_" + str(r.status_code))
        return r.json()


def linked_source_enabled(store, source):
    """Honor the live connector switch even for a previously linked meeting folder."""
    from .jarvis.timing import preference

    root = store.path.parent.parent
    return (
        source in ("calendar", "usage")
        and not (root / source / "paused").exists()
        and preference(root, source).get("enabled", True)
    )


class Store:
    def __init__(self, root=ROOT):
        root.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.path = root / "records.sqlite3"
        os.close(os.open(self.path, os.O_CREAT | os.O_WRONLY, 0o600))
        with self.open() as db:
            db.executescript("""
            CREATE TABLE IF NOT EXISTS records(source TEXT,id TEXT,stamp TEXT,payload TEXT,PRIMARY KEY(source,id));
            CREATE TABLE IF NOT EXISTS notion_edits(source TEXT,id TEXT,stamp TEXT,payload TEXT,PRIMARY KEY(source,id,stamp));
            CREATE TABLE IF NOT EXISTS snapshot_options(source TEXT PRIMARY KEY,options TEXT);
            CREATE TABLE IF NOT EXISTS state(source TEXT PRIMARY KEY,account TEXT,last_ok TEXT,last_error TEXT,window INTEGER);
            CREATE TABLE IF NOT EXISTS snapshot_order(
                generation INTEGER PRIMARY KEY AUTOINCREMENT, source TEXT UNIQUE,
                started INTEGER NOT NULL, finished INTEGER NOT NULL DEFAULT 0
            );
            """)

    @contextlib.contextmanager
    def open(self):
        with contextlib.closing(sqlite3.connect(self.path, timeout=10)) as db, db:
            db.execute("pragma secure_delete=on")
            yield db

    def status(self):
        with self.open() as db:
            db.row_factory = sqlite3.Row
            return [
                dict(r)
                for r in db.execute("""SELECT s.source,last_ok,last_error,window,count(id) AS total,
             min(stamp) AS earliest,max(stamp) AS latest FROM state s LEFT JOIN records r ON s.source=r.source GROUP BY s.source""")
            ]

    def search(self, source=None, keyword="", limit=10, record_id=None):
        # Filter old linked snapshots before matching text and applying LIMIT.
        # Cloud meetings and uploaded attendance reports have independent grants.
        meetings = source is None or source.startswith(("zoom-local:", "tencent-meeting:"))
        calendar = not meetings or linked_source_enabled(self, "calendar")
        usage = not meetings or linked_source_enabled(self, "usage")
        with self.open() as db:
            for src, payload in db.execute(
                """SELECT source,payload FROM records WHERE (? IS NULL OR source=?)
              AND (source NOT LIKE 'zoom-local:%' AND source NOT LIKE 'tencent-meeting:%'
                OR ((? OR (id NOT LIKE 'invite-%' AND coalesce(json_extract(payload,'$.meta.kind'),'') != 'calendar_invite'))
                AND (? OR (id NOT LIKE 'usage-%' AND coalesce(json_extract(payload,'$.meta.kind'),'') != 'app_usage'))))
              AND (? IS NULL OR id=?) AND (instr(lower(json_extract(payload,'$.title')),lower(?))
              OR instr(lower(json_extract(payload,'$.body')),lower(?)) OR instr(lower(json_extract(payload,'$.actor')),lower(?)))
              ORDER BY stamp DESC,id LIMIT ?""",
                (
                    source,
                    source,
                    calendar,
                    usage,
                    record_id,
                    record_id,
                    keyword,
                    keyword,
                    keyword,
                    limit,
                ),
            ):
                yield {"source": src, **json.loads(payload)}

    def purge(self, name):
        with self.open() as db:
            for table in (
                "records", "state", "snapshot_options", "notion_edits", "snapshot_order"
            ):
                db.execute(f"DELETE FROM {table} WHERE source=?", (name,))

    def check_account(self, name, identity):
        account = digest(identity)
        with self.open() as db:
            old = db.execute(
                "SELECT account FROM state WHERE source=?", (name,)
            ).fetchone()
            if old and old[0] and old[0] != account:
                raise RuntimeError("account_changed")
        return account

    def options(self, name):
        with self.open() as db:
            row = db.execute(
                "SELECT options FROM snapshot_options WHERE source=?", (name,)
            ).fetchone()
        return json.loads(row[0]) if row else {}

    def _start_sync(self, name):
        # Order requests before any provider I/O. Purge removes the row, so a
        # reconnected profile gets a fresh generation even for the same account.
        with self.open() as db:
            db.execute(
                """INSERT INTO snapshot_order(source,started) VALUES(?,1)
                   ON CONFLICT(source) DO UPDATE SET started=started+1""",
                (name,),
            )
            return db.execute(
                "SELECT generation,started FROM snapshot_order WHERE source=?", (name,)
            ).fetchone()

    @staticmethod
    def _finish_sync(db, ticket):
        # Advance only in the transaction that publishes the snapshot or error.
        # A newer request still fetching (or interrupted) need not block this one.
        generation, started = ticket
        result = db.execute(
            """UPDATE snapshot_order SET finished=?
               WHERE generation=? AND finished<?""",
            (started, generation, started),
        )
        return result.rowcount == 1

    @staticmethod
    def _retain_complete_notion(db, name, account, items):
        # Called under the publication lock. Another writer may have completed
        # this exact revision since the fetch began, including during --full.
        for key, item in items.items():
            if not item.meta.get("partial") or item.meta.get("private") or item.meta.get("unknown_blocks"):
                continue
            row = db.execute(
                """SELECT r.payload,e.payload FROM records r JOIN state s USING(source)
                   LEFT JOIN notion_edits e ON r.source=e.source AND r.id=e.id AND e.stamp=?
                   WHERE r.source=? AND r.id=? AND s.account=?""",
                (item.updated, name, key, account),
            ).fetchone()
            if not row:
                continue
            current = json.loads(row[0])
            if current["meta"].get("private") or current["meta"].get("unknown_blocks"):
                continue
            for raw in row:
                if not raw:
                    continue
                prior = Item(**json.loads(raw))
                if prior.updated != item.updated or prior.meta.get("parent") != item.meta.get("parent"):
                    continue
                if any(prior.meta.get(flag) for flag in ("private", "partial", "unknown_blocks")):
                    continue
                items[key] = prior
                break

    @staticmethod
    def _review_notion_history(db, root, name, account, items):
        """Do not copy unapproved old content into history under a new policy."""
        for table in ("records", "notion_edits"):
            cursor = db.execute(
                f"SELECT id,stamp,payload FROM {table} WHERE source=?", (name,)
            )
            for page in filter_gate.chunks(cursor):
                history = []
                for key, stamp, raw in page:
                    item = Item(**json.loads(raw))
                    if key in items and item != items[key]:
                        history.append(item)
                if not history:
                    continue
                def identifier(item):
                    return json.dumps([item.id, item.updated], separators=(",", ":"))

                approved, denied = filter_gate.apply_filter(
                    root, "notion", history, scope=(name, account), record_type="notion_edit",
                    record_id=identifier, revision=lambda i: i.updated, payload=asdict,
                )
                db.executemany(
                    f"DELETE FROM {table} WHERE source=? AND id=? AND stamp=?",
                    ((name, *json.loads(key)) for key in denied),
                )
                if filter_gate.registry.active(filter_gate.BEFORE):
                    db.executemany(
                        f"UPDATE {table} SET payload=? WHERE source=? AND id=? AND stamp=?",
                        ((json.dumps(asdict(i), ensure_ascii=False), name, i.id, i.updated)
                         for i in approved),
                    )

    def sync(self, name, provider: Source, limit=20, full=False, *, options=None):
        if not 1 <= limit <= (100000 if name.startswith("usage:") else 10000):
            raise ValueError("limit")
        ticket = self._start_sync(name)
        try:
            with self.open() as db:
                identity = provider.identity()
                account = self.check_account(name, identity)
                # A rebind between the account check and this read must not
                # pass the new account's cached items to the old provider.
                previous = (
                    {}
                    if full or (name.startswith("notion:") and options is not None and options != self.options(name))
                    else {
                        i: Item(**json.loads(p))
                        for i, p in db.execute(
                            """SELECT id,payload FROM records JOIN state USING(source)
                               WHERE source=? AND account=?""",
                            (name, account),
                        )
                    }
                )
                items = {i.id: i for i in provider.items(limit, previous)}
                source = name.partition(":")[0]
                root = filter_gate.root_for(self.path.parent)
                if source == "zoom-local" and not filter_gate.configured(root, source):
                    source = "zoom"

                def approve(candidates, record_type="item"):
                    return filter_gate.apply_filter(
                        root, source, candidates, scope=(name, account), record_type=record_type,
                        record_id=lambda i: i.id, revision=lambda i: i.updated, payload=asdict,
                    )

                candidates = items.values()
                kept, dropped = approve(candidates)
                gated = kept is not candidates
                if gated:
                    items = {i.id: i for i in kept}
                db.execute("BEGIN IMMEDIATE")
                if not self._finish_sync(db, ticket):
                    raise RuntimeError("sync_superseded")
                self.check_account(name, identity)
                if name.startswith("notion:"):
                    def withdraw(ids):
                        for table in ("records", "notion_edits"):
                            db.executemany(
                                f"DELETE FROM {table} WHERE source=? AND id=?",
                                ((name, key) for key in ids),
                            )

                    if dropped:
                        withdraw(dropped)
                    changed_options = options is not None and options != self.options(name)
                    if not changed_options:
                        partial = {k: v for k, v in items.items() if v.meta.get("partial")}
                        self._retain_complete_notion(db, name, account, items)
                        # A retained full revision has different content from the
                        # partial row the filter saw. It needs its own approval.
                        restored = [items[k] for k, v in partial.items() if items[k] is not v]
                        if restored:
                            kept, revoked = approve(restored, "retained_item")
                            items.update((i.id, i) for i in kept)
                            for key in revoked:
                                items.pop(key, None)
                            withdraw(revoked)
                    if gated:
                        self._review_notion_history(db, root, name, account, items)
                    # Retries can complete a previously truncated revision.
                    db.execute(
                        """INSERT INTO notion_edits
                        SELECT source,id,stamp,payload FROM records WHERE source=?
                        AND COALESCE(json_extract(payload,'$.meta.private'),0)=0
                        AND COALESCE(json_extract(payload,'$.meta.unknown_blocks'),0)=0
                        ON CONFLICT(source,id,stamp) DO UPDATE SET payload=excluded.payload
                        WHERE json_extract(notion_edits.payload,'$.meta.partial')=1
                        AND COALESCE(json_extract(excluded.payload,'$.meta.partial'),0)=0""",
                        (name,),
                    )
                    # A change of options alone does not revoke every page.
                    # Do not let an older full copy shadow a limited revision
                    # after the next refresh with the new options.
                    if changed_options:
                        db.executemany(
                            "DELETE FROM notion_edits WHERE source=? AND id=? AND stamp=?",
                            [(name, i.id, i.updated) for i in items.values() if i.meta.get("partial")],
                        )
                db.execute("DELETE FROM records WHERE source=?", (name,))
                db.executemany(
                    "INSERT INTO records VALUES(?,?,?,?)",
                    [
                        (
                            name,
                            i.id,
                            i.updated,
                            json.dumps(asdict(i), ensure_ascii=False),
                        )
                        for i in items.values()
                    ],
                )
                if name.startswith("notion:"):
                    db.execute("""DELETE FROM notion_edits AS e WHERE source=? AND NOT EXISTS
                        (SELECT 1 FROM records r WHERE r.source=e.source AND r.id=e.id
                         AND COALESCE(json_extract(r.payload,'$.meta.private'),0)=0
                         AND COALESCE(json_extract(r.payload,'$.meta.unknown_blocks'),0)=0)""",(name,))
                if options is not None:
                    db.execute(
                        "REPLACE INTO snapshot_options VALUES(?,?)",
                        (name, json.dumps(options)),
                    )
                db.execute(
                    "REPLACE INTO state VALUES(?,?,?,?,?)",
                    (name, account, utc(), None, limit),
                )
            filter_gate.after_sync(source, records=len(items))
            return {
                "source": name,
                "records": len(items),
                "reused": sum(i is previous.get(i.id) for i in items.values()),
                "partial": sum(bool(i.meta.get("partial")) for i in items.values()),
            }
        except Exception as ex:
            with self.open() as db:
                if self._finish_sync(db, ticket):
                    db.execute(
                        "INSERT INTO state(source,last_error) VALUES(?,?) ON CONFLICT(source) DO UPDATE SET last_error=excluded.last_error",
                        (name, reason(ex)),
                    )
            raise


# Report only these known local failure categories. SQLite diagnostics can
# include full paths, identifiers and SQL. Keep them out of receipts and the UI.
LOCAL_SYNC_ERRORS = frozenset({
    "filter_unavailable", "filter_rejected", "filter_timeout",
    "usage_permission", "usage_missing", "usage_busy", "usage_schema",
    "usage_db_unavailable", "usage_damaged", "local_cache_busy",
    "local_cache_unavailable", "local_cache_full", "calendar_not_determined",
    "calendar_write_only", "calendar_denied", "calendar_restricted",
    "calendar_unavailable", "narrow_window", "sync_superseded",
})


def reason(ex):
    msg = str(ex)
    if isinstance(ex, RuntimeError) and msg in LOCAL_SYNC_ERRORS:
        return msg
    if re.fullmatch(
        r"http_\d{3}|account_changed|not_connected|scope_or_refresh_token|imap_(?:address|host|port|folder|password|uidvalidity|uid|failed|fetch|login_rejected)|invalid_cursor|invalid_message",
        msg,
    ):
        return msg
    return type(ex).__name__
