"""MaterialStore owns consent. A project stores only its selected immutable revisions."""

from __future__ import annotations

import base64
import fcntl
import hashlib
import json
import os
import sqlite3
import stat
from contextlib import closing, contextmanager
from pathlib import Path
from uuid import UUID, uuid4

from dreamlite.catalog import search
from dreamlite.store import Store, pack, require

from .sources import MAX_FILE, parse

# The application never opens the old Research directory or grants in it.
SCHEMA = """
CREATE TABLE project(name TEXT, runs INTEGER DEFAULT 0, calls INTEGER DEFAULT 0,
                     charged INTEGER DEFAULT 0);
CREATE TABLE membership(id INTEGER PRIMARY KEY, origin TEXT UNIQUE, revision TEXT,
                        anchors TEXT, gaps TEXT, coverage TEXT DEFAULT '[]',
                        repaired TEXT DEFAULT '[]');
CREATE TRIGGER detach AFTER DELETE ON docs BEGIN
    DELETE FROM membership WHERE id=old.id;
    UPDATE membership SET repaired='[]' WHERE id IN (
        SELECT j.value FROM memory m, json_each(m.dependencies) j
        WHERE EXISTS(SELECT 1 FROM json_each(m.dependencies) WHERE value=old.id)
    );
    DELETE FROM replaced WHERE newer IN (
        SELECT m.id FROM memory m, json_each(m.dependencies) j WHERE j.value=old.id
    );
END;
"""


def merge(spans):
    result = []
    for a, b in sorted(map(tuple, spans)):
        if result and a <= result[-1][1]:
            result[-1][1] = max(b, result[-1][1])
        else:
            result.append([a, b])
    return result


def read_regular(directory, name, limit):
    require(name not in ("", ".", "..") and "/" not in name)
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        require(
            stat.S_ISREG(info.st_mode)
            and info.st_nlink == 1
            and 0 < info.st_size <= limit
        )
        data = stream.read(limit + 1)
        require(len(data) == info.st_size)
        return data


class Library:
    """Serialize short local changes with Swift's directory flock, never a model call."""

    def __init__(self, root: Path):
        self.root = root
        self.projects = root / ".reading"

    @contextmanager
    def lock(self):
        fd = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            data = read_regular(fd, "index-v1.json", 64 * 1024**2)
            self.fingerprint = hashlib.sha256(data).hexdigest()
            entries = json.loads(data)
            self.index = {row["id"]: row for row in entries.values()}
            require(len(self.index) == len(entries))
            for key, row in self.index.items():
                require(str(UUID(key)).upper() == key)
                require(str(UUID(row["folder"])).upper() == row["folder"])
            self.projects.mkdir(mode=0o700, exist_ok=True)
            require(not self.projects.is_symlink())
            yield fd
        finally:
            os.close(fd)

    def open(self, key, create=False):
        require(str(UUID(key)) == key)
        path = self.projects / (key + ".sqlite3")
        if not create:
            info = path.lstat()
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1)
        return closing(Store(path, (key, str(os.getuid())), create))

    def create(self, name):
        name = name.strip()
        require(0 < len(name) <= 100 and "\0" not in name)
        key = str(uuid4())
        with self.open(key, True) as store:
            store.db.executescript(SCHEMA)
            with store.transaction() as db:
                db.execute("INSERT INTO project(name) VALUES(?)", (name,))
        return key

    def reconcile(self, store):
        # A missing UUID or a new immutable folder is a durable tombstone.
        # Store.revoke erases every exposed version, including uncited siblings.
        for n, origin, revision in list(
            store.db.execute("SELECT id,origin,revision FROM membership")
        ):
            if self.index.get(origin, {}).get("folder") != revision:
                store.revoke(n)

    def sync(self):
        projects = []
        failed = 0
        for path in sorted(self.projects.glob("*.sqlite3")):
            try:
                with self.open(path.stem) as store:
                    self.reconcile(store)
                    (name,) = store.db.execute("SELECT name FROM project").fetchone()
                    members = [
                        r[0] for r in store.db.execute("SELECT origin FROM membership")
                    ]
                    repairs = store.db.execute(
                        "SELECT count(*) FROM repair"
                    ).fetchone()[0]
                    projects.append(
                        {
                            "id": path.stem,
                            "name": name,
                            "members": members,
                            "repairs": repairs,
                        }
                    )
            except (OSError, ValueError, TypeError, sqlite3.Error):
                # Still purge other projects. Never present a partial cleanup as success.
                failed += 1
        return {"projects": projects, "failed": failed}

    def add(self, store, directory, selection):
        require(0 < len(selection) <= 500)
        # One transaction, no partial attachment if a later parse fails.
        with store.transaction(advance=True) as db:
            for origin, revision in selection.items():
                row = self.index[origin]
                require(revision == row["folder"])
                folder = os.open(
                    revision,
                    os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                    dir_fd=directory,
                )
                try:
                    name = row["name"]
                    raw = read_regular(
                        folder,
                        "_" + name[1:] if name.startswith(".") else name,
                        MAX_FILE,
                    )
                finally:
                    os.close(folder)
                require(len(raw) == row["size"])
                require(
                    hashlib.sha256(raw).digest()
                    == base64.b64decode(row["digest"], validate=True)
                )
                source = parse(name, raw)
                require(
                    any(
                        "[UNPARSED_VISUAL_PAGES]" not in line and line.strip()
                        for line in source.text.splitlines()
                    )
                )
                n = db.execute(
                    "INSERT INTO docs(title,body) VALUES(?,?)",
                    (source.title, source.text),
                ).lastrowid
                db.execute(
                    "INSERT INTO membership(id,origin,revision,anchors,gaps) VALUES(?,?,?,?,?)",
                    (
                        n,
                        origin,
                        revision,
                        pack(source.anchors),
                        pack(source.missing_pages),
                    ),
                )

    def show(self, store):
        name, runs, calls, charged = store.db.execute(
            "SELECT * FROM project"
        ).fetchone()
        sources = []
        for (
            n,
            title,
            size,
            origin,
            revision,
            gaps,
            spans,
            repair,
        ) in store.db.execute("""
                SELECT d.id,title,length(body),origin,revision,gaps,coverage,r.source IS NOT NULL
                FROM docs d JOIN membership m USING(id) LEFT JOIN repair r ON r.source=d.id
                ORDER BY d.id"""):
            sources.append(
                {
                    "id": n,
                    "title": title,
                    "size": size,
                    "origin": origin,
                    "revision": revision,
                    "gaps": json.loads(gaps),
                    "repair": bool(repair),
                    "covered": sum(b - a for a, b in json.loads(spans)),
                }
            )
        return {
            "name": name,
            "sources": sources,
            "notes": list(store.context().values()),
            "epoch": store.snapshot()[2],
            "runs": runs,
            "calls": calls,
            "charged": charged,
        }

    def inspect(self, store, request):
        require(request["epoch"] == store.snapshot()[2])
        if "term" in request:
            term = request["term"].strip()
            require(2 <= len(term) <= 512)
            hits = [
                (n, max(0, pos - 530), pos + 890) for n, pos in search(store, [term])
            ]
        else:
            hits = [request["span"]]
        items = []
        for n, a, b in hits:
            title, body, anchors = store.db.execute(
                "SELECT title,body,anchors FROM readable JOIN membership USING(id) WHERE id=?",
                (n,),
            ).fetchone()
            require(0 <= a < len(body) and a < b <= a + 16000)
            b = min(b, len(body))
            labels = [label for start, label in json.loads(anchors) if start < b]
            first = sum(start <= a for start, _ in json.loads(anchors)) - 1
            label = " – ".join(dict.fromkeys([labels[first], labels[-1]]))
            items.append(
                {
                    "title": title,
                    "location": label,
                    "text": body[a:b],
                    "start": a,
                    "end": b,
                    "source": n,
                }
            )
        return {"items": items}
