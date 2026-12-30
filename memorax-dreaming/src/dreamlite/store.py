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


# Start with no task grants. Each pass adds only unmasked tasks whose other
# dependencies are already authorized. A masked sibling cannot veto a live grant.
READABLE = """
WITH RECURSIVE
rules AS (SELECT slot,source FROM pointers WHERE kind='directive'),
tasks AS (SELECT slot,source,deps FROM pointers WHERE kind='task'),
explicit AS (SELECT source FROM rules WHERE source IS NOT NULL),
live(ids) AS (
    SELECT '[]' UNION
    SELECT (SELECT json_group_array(DISTINCT t.source) FROM tasks t
            WHERE t.slot NOT IN (SELECT slot FROM rules)
            AND NOT EXISTS (
                SELECT 1 FROM json_each(t.deps) j LEFT JOIN docs s ON s.id=j.value
                WHERE s.id IS NULL OR s.suspended
                   OR (s.id IN retired AND s.id NOT IN explicit)
                   OR (s.id<>t.source AND s.id NOT IN explicit
                       AND s.id IN (SELECT source FROM tasks)
                       AND s.id NOT IN (SELECT value FROM json_each(live.ids)))))
    FROM live)
SELECT * FROM docs d WHERE NOT d.suspended AND
    (d.id IN explicit OR (d.id NOT IN retired AND
        (d.id NOT IN (SELECT source FROM tasks)
         OR d.id IN (SELECT value FROM live,json_each(ids)))))
"""

DDL = f"""
PRAGMA user_version=3;
CREATE TABLE authority(scope TEXT, uuid TEXT, epoch INTEGER);
CREATE TABLE docs(id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, body TEXT, suspended INTEGER DEFAULT 0);
CREATE TABLE memory(id INTEGER PRIMARY KEY AUTOINCREMENT, slot TEXT, version INTEGER,
 title TEXT, body TEXT, spans TEXT, dependencies TEXT, UNIQUE(slot,version));
CREATE TABLE pointers(kind TEXT, slot TEXT, title TEXT, source INTEGER, deps TEXT,
 handle TEXT DEFAULT (lower(hex(randomblob(10)))), PRIMARY KEY(kind,slot));
CREATE TABLE repair(source INTEGER PRIMARY KEY);
CREATE TABLE retired(source INTEGER PRIMARY KEY);
CREATE TABLE replaced(old INTEGER PRIMARY KEY, newer INTEGER);
CREATE VIEW readable AS {READABLE};
"""


class Context(dict):
    """Stable entry keys. Retain explicit pointer lookup by host slot for v2 clients."""

    def __missing__(self, slot):
        for item in self.values():
            if item.get("kind") and item["title"] == slot:
                return item
        raise KeyError(slot)


class Store:
    def __init__(self, path, scope, create=False):
        require(len(scope) == 2 and all(type(x) is str and x for x in scope))
        if path is None:
            # Host-managed publications stage in RAM. No second on-disk corpus.
            require(create)
        elif create:
            path.touch(mode=0o600, exist_ok=False)
        db = self.db = sqlite3.connect(
            ":memory:" if path is None else path.resolve().as_uri() + "?mode=rw",
            uri=True,
            timeout=30,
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
            require(db.execute("PRAGMA user_version").fetchone()[0] == 3)
            self.owner = tuple(
                db.execute("SELECT scope,uuid FROM authority").fetchone()
            )
            require(self.owner[0] == pack(scope))
            if not create:
                # Correct persisted R3 views without mutating archived databases.
                db.execute("CREATE TEMP VIEW readable AS " + READABLE)
        except BaseException:
            db.close()
            raise

    def key(self, slot):
        require(isinstance(slot, str) and slot.strip())
        return hashlib.sha256(pack([self.owner, slot]).encode()).hexdigest()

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
            start = db.execute(
                "SELECT seq FROM sqlite_sequence WHERE name='docs'"
            ).fetchone()
            floor = start[0] if start else 0
            ids = set()
            for n, title, text in docs:
                require(type(n) is int and n > floor and n not in ids)
                db.execute(
                    "INSERT INTO docs(id,title,body) VALUES(?,?,?)", (n, title, text)
                )
                ids.add(n)
            return ids

    def add(self, title, text):
        with self.transaction() as db:
            return db.execute(
                "INSERT INTO docs(title,body) VALUES(?,?)", (title, text)
            ).lastrowid

    def available(self, ids):
        return all(
            self.db.execute(
                "SELECT 1 FROM readable WHERE id=?",
                (i,),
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

            db.execute(
                "UPDATE pointers SET handle=lower(hex(randomblob(10))) WHERE source=?",
                (n,),
            )

    def revoke(self, n):
        require(type(n) is int and n > 0)
        with self.transaction(advance=True) as db:
            require(db.execute("DELETE FROM docs WHERE id=?", (n,)).rowcount == 1)
            db.execute("DELETE FROM retired WHERE source=?", (n,))
            db.execute("DELETE FROM repair WHERE source=?", (n,))
            db.execute(
                """INSERT OR IGNORE INTO repair
                SELECT DISTINCT j.value FROM memory m, json_each(m.dependencies) j
                JOIN docs d ON d.id=j.value
                WHERE EXISTS(SELECT 1 FROM json_each(m.dependencies) WHERE value=?)""",
                (n,),
            )
            # Every version, including indirect exposures and never-reopened rows.
            db.execute(
                """UPDATE memory SET title=NULL,body=NULL,spans=NULL,dependencies=NULL
                          WHERE EXISTS(SELECT 1 FROM json_each(memory.dependencies) WHERE value=?)""",
                (n,),
            )
            db.execute(
                """DELETE FROM pointers WHERE kind='task' AND (source=? OR EXISTS(
                SELECT 1 FROM json_each(pointers.deps) WHERE value=?))""",
                (n, n),
            )
            db.execute(
                """UPDATE pointers SET source=NULL,title=NULL,deps=NULL,handle=NULL
                  WHERE source=? OR EXISTS(SELECT 1 FROM json_each(pointers.deps) WHERE value=?)""",
                (n, n),
            )

    def history(self, slot):
        return [
            dict(x)
            for x in self.db.execute(
                "SELECT * FROM memory WHERE slot=? ORDER BY version", (self.key(slot),)
            )
            if x["body"] is not None and self.available(json.loads(x["dependencies"]))
        ]

    def direct(self, slot, n):
        with self.transaction(advance=True) as db:
            if n is not None:
                require(type(n) is int)
                db.execute("DELETE FROM retired WHERE source=?", (n,))
                require(
                    db.execute(
                        "SELECT 1 FROM docs WHERE id=? AND NOT suspended", (n,)
                    ).fetchone()
                )
            db.execute(
                """INSERT OR IGNORE INTO retired
                SELECT source FROM pointers WHERE kind='directive' AND slot=?
                AND source IS NOT NULL AND source IS NOT ?""",
                (self.key(slot), n),
            )
            db.execute(
                "INSERT OR REPLACE INTO pointers(kind,slot,title,source,deps) VALUES('directive',?,?,?,?)",
                (self.key(slot), slot if n else None, n, pack([n] if n else [])),
            )

    def supersede(self, old, newer):
        with self.transaction(advance=True) as db:
            live = {x["id"] for x in self.active()}
            for previous, current in zip(old, newer, strict=True):
                require(previous in live and current in live and current not in old)
                db.execute("INSERT INTO replaced VALUES(?,?)", (previous, current))

    def active(self):
        return list(
            self.db.execute("""SELECT * FROM memory WHERE id IN
          (SELECT max(id) FROM memory GROUP BY slot) AND body IS NOT NULL
          AND id NOT IN (SELECT old FROM replaced) ORDER BY id""")
        )

    def context(self):
        stamp = self.snapshot()
        reserved = set()
        result = Context()
        # A withdrawn or temporarily inaccessible directive reserves its key.
        for row in self.db.execute("""SELECT p.*,d.body,d.suspended FROM pointers p LEFT JOIN docs d
           ON d.id=p.source ORDER BY p.kind"""):
            if row["slot"] in reserved:
                continue
            reserved.add(row["slot"])
            if (
                row["body"] is not None
                and not row["suspended"]
                and self.available(json.loads(row["deps"]))
            ):
                token = "M@" + row["handle"]
                result[token] = {
                    "id": token,
                    "kind": row["kind"],
                    "title": row["title"],
                    "text": row["body"],
                    "spans": [[row["source"], 0, len(row["body"])]],
                }
        view = self.view(stamp)
        for entry in self.active():
            if entry["slot"] not in reserved and (item := view.visible(entry["id"])):
                result[item["id"]] = item
        require(stamp == self.snapshot())
        return result

    def expand(self, handle):
        for item in self.context().values():
            if item.get("kind") and item["id"] == handle:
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
        require(type(n) is int and type(start) is int and self.store.available([n]))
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

    def visible(self, number):
        self.check()
        require(type(number) is int)
        row = self.store.db.execute(
            """SELECT * FROM memory m WHERE id=?
            AND id NOT IN (SELECT old FROM replaced)
            AND NOT EXISTS(SELECT 1 FROM memory newer WHERE newer.slot=m.slot AND newer.version>m.version)""",
            (number,),
        ).fetchone()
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
        self.check()
        n = self.store.db.execute(
            "SELECT max(id) FROM memory WHERE slot=?", (self.store.key(slot),)
        ).fetchone()[0]
        return self.visible(n) if n else None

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
                "SELECT coalesce(max(version),0) FROM memory WHERE slot=?",
                (self.store.key(slot),),
            ).fetchone()[0]
            require(current == expected and self.store.available(self.exposed))
            db.execute(
                """INSERT INTO memory(slot,version,title,body,spans,dependencies)
                         VALUES(?,?,?,?,?,?)""",
                (
                    self.store.key(slot),
                    expected + 1,
                    title or slot,
                    text,
                    pack(spans),
                    pack(sorted(self.exposed)),
                ),
            )
        return expected + 1

    def commit_batch(self, namespace, rows):
        with self.store.transaction(self.stamp) as db:
            require(self.store.available(self.exposed))
            for j, row in enumerate(rows):
                refs = [
                    s for k in dict.fromkeys(row["sources"]) for s in self.receipts[k]
                ]
                require(row["title"].strip() and row["text"].strip() and refs)
                db.execute(
                    """INSERT INTO memory(slot,version,title,body,spans,dependencies)
                       VALUES(?,1,?,?,?,?)""",
                    (
                        self.store.key(f"{namespace}/{j}"),
                        row["title"],
                        row["text"],
                        pack(refs),
                        pack(sorted(self.exposed)),
                    ),
                )

    def working(self, slot, n):
        with self.store.transaction(self.stamp, advance=True) as db:
            # A new host assignment is independent of another slot's priority.
            require(
                type(n) is int
                and db.execute(
                    "SELECT 1 FROM docs WHERE id=? AND NOT suspended AND id NOT IN retired",
                    (n,),
                ).fetchone()
            )
            db.execute(
                "INSERT OR REPLACE INTO pointers(kind,slot,title,source,deps) VALUES('task',?,?,?,?)",
                (self.store.key(slot), slot, n, pack(sorted(self.exposed | {n}))),
            )

        self.stamp = (*self.stamp[:2], self.stamp[2] + 1)

    def replace_tasks(self, ids):
        with self.store.transaction(self.stamp, advance=True) as db:
            require(set(ids) <= self.exposed and self.store.available(ids))
            db.execute("DELETE FROM pointers WHERE kind='task'")
            for n in ids:
                slot = "event/" + str(n)
                db.execute(
                    "INSERT INTO pointers(kind,slot,title,source,deps) VALUES('task',?,?,?,?)",
                    (self.store.key(slot), slot, n, pack([n])),
                )
