"""One database per authority. Handles belong to one grant generation and one reader."""

import hashlib
import json
import secrets
import sqlite3
from contextlib import contextmanager


def pack(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def require(value):
    if not value:
        raise PermissionError("Invalid or expired grant")


def key(slot):
    require(isinstance(slot, str) and slot.strip())
    return hashlib.sha256(slot.encode()).hexdigest()


DDL = """
CREATE TABLE authority(scope TEXT, uuid TEXT, epoch INTEGER);
CREATE TABLE docs(id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, body TEXT, suspended INTEGER DEFAULT 0);
CREATE TABLE memory(id INTEGER PRIMARY KEY AUTOINCREMENT, slot TEXT, version INTEGER,
 title TEXT, body TEXT, spans TEXT, dependencies TEXT, UNIQUE(slot,version));
CREATE TABLE pointers(kind TEXT, slot TEXT, title TEXT, source INTEGER, PRIMARY KEY(kind,slot));
"""


class Store:
    def __init__(self, path, scope, create=False):
        require(len(scope) == 2 and all(type(x) is str and x for x in scope))
        if create:
            path.touch(mode=0o600, exist_ok=False)
        db = self.db = sqlite3.connect(
            path.resolve().as_uri() + "?mode=rw", uri=True, timeout=30
        )
        db.row_factory = sqlite3.Row
        try:
            db.execute("PRAGMA secure_delete=ON")
            db.execute("PRAGMA temp_store=MEMORY")
            if create:
                db.executescript(DDL)
                db.execute(
                    "INSERT INTO authority VALUES(?,?,0)",
                    (pack(scope), secrets.token_hex(16)),
                )
                db.commit()
            self.owner = tuple(
                db.execute("SELECT scope,uuid FROM authority").fetchone()
            )
            require(self.owner[0] == pack(scope))
        except BaseException:
            db.close()
            raise

    def close(self):
        self.db.close()

    def snapshot(self):
        stamp = tuple(self.db.execute("SELECT * FROM authority").fetchone())
        require(stamp[:2] == self.owner)
        return stamp

    def view(self, snapshot=None):
        stamp = self.snapshot()
        require(snapshot is None or snapshot == stamp)
        return View(self, stamp)

    @contextmanager
    def transaction(self, stamp=None, advance=False):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            live = self.snapshot()
            require(stamp is None or live == stamp)
            yield self.db
            if advance:
                self.db.execute("UPDATE authority SET epoch=epoch+1")

    def import_all(self, docs):
        with self.transaction(advance=True) as db:
            db.executemany("INSERT INTO docs(id,title,body) VALUES(?,?,?)", docs)

    def add(self, title, text):
        with self.transaction() as db:
            return db.execute(
                "INSERT INTO docs(title,body) VALUES(?,?)", (title, text)
            ).lastrowid

    def available(self, ids):
        return all(
            self.db.execute(
                "SELECT 1 FROM docs WHERE id=? AND NOT suspended", (i,)
            ).fetchone()
            for i in ids
        )

    def suspend(self, n, state):
        with self.transaction(advance=True) as db:
            require(
                db.execute(
                    "UPDATE docs SET suspended=? WHERE id=?", (bool(state), n)
                ).rowcount
                == 1
            )

    def revoke(self, n):
        with self.transaction(advance=True) as db:
            require(db.execute("DELETE FROM docs WHERE id=?", (n,)).rowcount == 1)
            # Every version, including indirect exposures and never-reopened rows.
            db.execute(
                """UPDATE memory SET title=NULL,body=NULL,spans=NULL,dependencies=NULL
                          WHERE EXISTS(SELECT 1 FROM json_each(memory.dependencies) WHERE value=?)""",
                (n,),
            )
            db.execute(
                "UPDATE pointers SET source=NULL,title=NULL WHERE source=?", (n,)
            )

    def history(self, slot):
        return [
            dict(x)
            for x in self.db.execute(
                "SELECT * FROM memory WHERE slot=? ORDER BY version", (key(slot),)
            )
            if x["body"] is not None and self.available(json.loads(x["dependencies"]))
        ]

    def direct(self, slot, n):
        with self.transaction(advance=True) as db:
            require(n is None or self.available([n]))
            db.execute(
                "INSERT OR REPLACE INTO pointers VALUES('directive',?,?,?)",
                (key(slot), slot, n),
            )

    def active(self):
        return list(
            self.db.execute("""SELECT * FROM memory WHERE id IN
          (SELECT max(id) FROM memory GROUP BY slot) AND body IS NOT NULL ORDER BY id""")
        )

    def context(self):
        stamp = self.snapshot()
        reserved = set()
        result = {}
        # A withdrawn or temporarily inaccessible directive reserves its key.
        for row in self.db.execute("""SELECT p.*,d.body,d.suspended FROM pointers p LEFT JOIN docs d
           ON d.id=p.source ORDER BY p.kind"""):
            if row["slot"] in reserved:
                continue
            reserved.add(row["slot"])
            if row["body"] is not None and not row["suspended"]:
                result[row["title"]] = {
                    "id": self.handle(stamp, row["slot"], row["source"]),
                    "text": row["body"],
                }
        view = self.view(stamp)
        for entry in self.active():
            if entry["slot"] not in reserved and (item := view.visible(entry)):
                result.setdefault(entry["title"], item)
        require(stamp == self.snapshot())
        return result

    @staticmethod
    def handle(stamp, slot, n):
        return hashlib.sha256(pack([stamp, slot, n]).encode()).hexdigest()

    def expand(self, handle):
        for item in self.context().values():
            if len(handle) == 64 and item["id"] == handle:
                return item["text"]
        raise PermissionError("Expired handle")


class View:
    def __init__(self, store, stamp):
        self.store, self.stamp = store, stamp
        self.exposed = set()
        self.receipts = {}

    def check(self):
        require(self.stamp == self.store.snapshot())

    def fetch(self, n, start=0, stop=None):
        self.check()
        require(type(n) is int and type(start) is int)
        row = self.store.db.execute(
            "SELECT body FROM docs WHERE id=? AND NOT suspended", (n,)
        ).fetchone()
        require(row)
        text = row[0]
        stop = len(text) if stop is None else stop
        require(type(stop) is int and 0 <= start < stop <= len(text))
        self.check()
        self.exposed.add(n)
        token = "D" + str(len(self.receipts) + 1)
        spans = [[n, start, stop]]
        self.receipts[token] = spans
        return {"id": token, "text": text[start:stop], "spans": spans}

    def visible(self, row):
        self.check()
        if not row or row["body"] is None:
            return None
        mask = self.store.db.execute(
            """SELECT d.body,d.suspended FROM pointers p
              LEFT JOIN docs d ON d.id=p.source WHERE p.kind='directive' AND p.slot=?""",
            (row["slot"],),
        ).fetchone()
        if mask and (mask[1] or mask[0] != row["body"]):
            return None
        deps = json.loads(row["dependencies"])
        if not self.store.available(deps):
            return None
        self.check()
        self.exposed.update(deps)
        token = "M" + str(row["id"])
        spans = json.loads(row["spans"])
        self.receipts[token] = spans
        return {"id": token, "title": row["title"], "text": row["body"], "spans": spans}

    def memory(self, slot):
        return self.visible(
            self.store.db.execute(
                "SELECT * FROM memory WHERE slot=? ORDER BY version DESC LIMIT 1",
                (key(slot),),
            ).fetchone()
        )

    def publish(self, slot, expected, text, receipts, *, title=None):
        require(
            isinstance(text, str)
            and text.strip()
            and receipts
            and all(k in self.receipts for k in receipts)
        )
        spans = [s for k in dict.fromkeys(receipts) for s in self.receipts[k]]
        with self.store.transaction(self.stamp) as db:
            current = db.execute(
                "SELECT coalesce(max(version),0) FROM memory WHERE slot=?", (key(slot),)
            ).fetchone()[0]
            require(current == expected and self.store.available(self.exposed))
            db.execute(
                """INSERT INTO memory(slot,version,title,body,spans,dependencies)
                         VALUES(?,?,?,?,?,?)""",
                (
                    key(slot),
                    expected + 1,
                    title or slot,
                    text,
                    pack(spans),
                    pack(sorted(self.exposed)),
                ),
            )
        return expected + 1

    def working(self, slot, n):
        with self.store.transaction(self.stamp) as db:
            require(self.store.available([n]))
            db.execute(
                "INSERT OR REPLACE INTO pointers VALUES('task',?,?,?)",
                (key(slot), slot, n),
            )

    def replace_tasks(self, ids):
        with self.store.transaction(self.stamp, advance=True) as db:
            require(set(ids) <= self.exposed and self.store.available(ids))
            db.execute("DELETE FROM pointers WHERE kind='task'")
            for n in ids:
                slot = "event/" + str(n)
                db.execute(
                    "INSERT INTO pointers VALUES('task',?,?,?)", (key(slot), slot, n)
                )
