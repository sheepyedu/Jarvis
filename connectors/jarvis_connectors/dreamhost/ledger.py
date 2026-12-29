"""One SQLite file per project. Only a validated chain prefix is ever replayed."""

from __future__ import annotations

import json
import os
import sqlite3
from contextlib import contextmanager
from dataclasses import dataclass, field, replace
from pathlib import Path
from uuid import UUID, uuid4

from dreaming import MemoryStore, Notebook, Scope, StorageConflictError
from dreaming.agent.coverage import Coverage
from dreaming.wiki.pipeline import WikiChange, WikiChanges, working_copy
from pydantic import TypeAdapter

from .sources import Material, digest, extract

_MATERIAL = TypeAdapter(Material)


def decode_material(data):
    fields = json.loads(data)
    fields.setdefault("layout", 1)
    return _MATERIAL.validate_python(fields)


_EDITS = TypeAdapter(tuple[WikiChange, ...])


class ReplacementRequired(ValueError):
    def __init__(self, confirmation, releases, pages, sources):
        super().__init__("Replacement requires confirmation")
        self.impact = {
            "confirmation": confirmation,
            "releases": releases,
            "pages": pages,
            "sources": sources,
        }


def _table(db, name):
    return db.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (name,)
    ).fetchone()


def sharing(db):
    if db.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='sharing'"
    ).fetchone():
        row = db.execute("SELECT mode,head,manifest FROM sharing").fetchone()
        if row:
            return row[0], row[1], json.loads(row[2])
    return "private", 0, {}


def unshare(db):
    db.execute(
        "CREATE TABLE IF NOT EXISTS sharing(mode TEXT,head INTEGER,manifest TEXT)"
    )
    db.execute("DELETE FROM sharing")


SCHEMA = """
CREATE TABLE project(id TEXT PRIMARY KEY, name TEXT, generation INTEGER, epoch INTEGER, head INTEGER, grant_epoch INTEGER DEFAULT 0);
CREATE TABLE sources(id TEXT PRIMARY KEY, origin TEXT UNIQUE, revision INTEGER, material BLOB);
CREATE TABLE releases(id INTEGER PRIMARY KEY AUTOINCREMENT, manifest TEXT, edits BLOB,
                      notes TEXT, refs TEXT, ranges TEXT, metrics TEXT);
"""


@dataclass(frozen=True)
class Version:
    project: str
    name: str
    generation: int
    share_epoch: int = field(compare=False)
    head: int
    grant_epoch: int
    external: bool = False

    @property
    def epoch(self):
        # Compatibility with 1.04 share confirmations. Research uses grant_epoch.
        return self.share_epoch


@dataclass
class Snapshot:
    version: Version
    scope: Scope
    store: MemoryStore
    sources: dict
    manifest: dict
    library: dict
    coverage: Coverage
    published: dict
    metrics: dict
    superseded: dict = field(default_factory=dict)

    @property
    def pages(self):
        return self.store.wiki_pages(self.scope)

    @property
    def chunks(self):
        return {c.chunk_id: c for chunks in self.library.values() for c in chunks}

    def vault(self):
        return working_copy(uuid4(), self.library, self.pages, scope=self.scope)

    def covered(self, doc):
        return sum(b - a for a, b in self.coverage.spans.get(doc, ()))

    def focus(self):
        fresh = [
            doc
            for doc, chunks in self.library.items()
            if str(chunks[0].input_id) not in self.published
        ]
        if fresh:
            return fresh
        unseen = [doc for doc in self.library if not self.covered(doc)]
        if unseen:
            return unseen
        return [
            doc
            for doc, chunks in self.library.items()
            if self.covered(doc) < sum(len(c.text) for c in chunks)
        ] or list(self.library)


class Project:
    def __init__(self, root: Path, key: str):
        self.id = str(UUID(key))
        self.path = root / (self.id + ".sqlite3")

    @classmethod
    def create(cls, root, name):
        if not 1 <= len(name.strip()) <= 120:
            raise ValueError("Invalid project name")
        root.mkdir(mode=0o700, parents=True, exist_ok=True)
        project = cls(root, str(uuid4()))
        project.path.touch(mode=0o600, exist_ok=False)
        with project.connection(write=True) as db:
            db.executescript(SCHEMA)
            db.execute(
                "INSERT INTO project VALUES (?,?,0,0,0,0)", (project.id, name.strip())
            )
        return project

    @contextmanager
    def connection(self, *, write=False):
        mode = "rw" if write else "ro"
        db = sqlite3.connect(
            self.path.resolve().as_uri() + "?mode=" + mode, uri=True, timeout=10
        )
        try:
            with db:
                if write:
                    db.execute("PRAGMA secure_delete=ON")
                db.execute("BEGIN IMMEDIATE" if write else "BEGIN")
                if (
                    write
                    and len(db.execute("PRAGMA table_info(project)").fetchall()) == 5
                ):
                    db.execute(
                        "ALTER TABLE project ADD COLUMN grant_epoch INTEGER DEFAULT 0"
                    )
                    db.execute("UPDATE project SET grant_epoch=epoch")
                yield db
        finally:
            db.close()

    def version(self, db=None):
        if db is None:
            with self.connection() as conn:
                return self.version(conn)
        row = db.execute("SELECT * FROM project WHERE id=?", (self.id,)).fetchone()
        if not row:
            raise ValueError("Unknown project")
        return Version(*row) if len(row) == 6 else Version(*row, row[3])

    def check(self, version, *, pinned=False):
        live = self.version()
        if (
            live.grant_epoch != version.grant_epoch
            or (version.external and live.share_epoch != version.share_epoch)
            or (not pinned and live != version)
        ):
            raise StorageConflictError("Project changed. Reopen the project.")

    def material(self, key, epoch):
        """Only decode one authorized source. No release replay for scrolling."""
        with self.connection() as db:
            if self.version(db).epoch != epoch:
                raise ValueError("Expired preview or evidence")
            row = db.execute(
                "SELECT revision,material FROM sources WHERE id=?", (key,)
            ).fetchone()
            if not row:
                raise StorageConflictError("Material no longer available")
            return row[0], decode_material(row[1])

    def cached(self, slot, token):
        with self.connection() as db:
            if _table(db, "projection"):
                row = db.execute(
                    "SELECT data FROM projection WHERE slot=? AND token=?",
                    (slot, token),
                ).fetchone()
                return row[0] if row else None

    def remember(self, version, slot, token, data):
        # Never let a stale builder repopulate data after a revoke or a share change.
        if len(data) > 64 * 1024**2:
            return
        with self.connection(write=True) as db:
            live = self.version(db)
            if (
                live.grant_epoch != version.grant_epoch
                or live.share_epoch != version.share_epoch
            ):
                return
            if not version.external and live != version:
                return
            db.execute(
                "CREATE TABLE IF NOT EXISTS projection(slot TEXT PRIMARY KEY, token TEXT, data BLOB)"
            )
            db.execute(
                "INSERT OR REPLACE INTO projection VALUES (?,?,?)", (slot, token, data)
            )

    def _invalidate(self, db, key):
        unshare(db)
        if _table(db, "projection"):
            db.execute("DELETE FROM projection")
        # The agent could see the whole manifest, including uncited titles.
        for seq, manifest in db.execute("SELECT id,manifest FROM releases ORDER BY id"):
            if key in json.loads(manifest):
                db.execute("DELETE FROM releases WHERE id>=?", (seq,))
                break
        db.execute("""UPDATE project SET generation=generation+1, epoch=epoch+1, grant_epoch=grant_epoch+1,
                      head=coalesce((SELECT max(id) FROM releases),0)""")
        if _table(db, "succession"):
            db.execute("DELETE FROM succession WHERE older=? OR newer=?", (key, key))
        db.execute("DELETE FROM sources WHERE id=?", (key,))

    def revoke(self, key, revision):
        with self.connection(write=True) as db:
            if not db.execute(
                "SELECT 1 FROM sources WHERE id=? AND revision=?", (key, revision)
            ).fetchone():
                raise StorageConflictError("Material changed")
            self._invalidate(db, key)
            return self.version(db)

    def share(self, mode, expected):
        with self.connection(write=True) as db:
            v = self.version(db)
            if tuple(expected) != (v.generation, v.head, v.share_epoch) and not (
                mode == "private" and tuple(expected)[-1:] == (v.share_epoch,)
            ):
                raise StorageConflictError("Confirm current scope")
            head = 0
            if mode == "raw":
                manifest = dict(db.execute("SELECT id,revision FROM sources"))
            elif mode == "release" and v.head:
                head = v.head
                manifest = json.loads(
                    db.execute(
                        "SELECT manifest FROM releases WHERE id=?", (head,)
                    ).fetchone()[0]
                )
            elif mode == "private":
                manifest = {}
            else:
                raise ValueError("Unknown or unavailable sharing mode")
            unshare(db)
            if _table(db, "projection"):
                db.execute("DELETE FROM projection WHERE slot IN ('shared','show')")
            db.execute(
                "INSERT INTO sharing VALUES(?,?,?)", (mode, head, json.dumps(manifest))
            )
            db.execute("UPDATE project SET epoch=epoch+1")
            return len(manifest)

    def shared(self):
        with self.connection() as db:
            return sharing(db)

    def ingest(self, paths, **options):
        version = self.version()
        materials = [(digest(os.fsencode(p.resolve())), extract(p)) for p in paths]
        return self.add(version, materials, **options)

    def add(self, version, materials, *, target=None, choice=None, confirmation=None):
        materials = list(materials)
        if len({o for o, _ in materials}) != len(materials) or (
            target and len(materials) != 1
        ):
            raise ValueError("Choose each source once")
        ids = []
        with self.connection(write=True) as db:
            if self.version(db) != version:
                raise StorageConflictError("Project changed during import")
            changes = {}
            for origin, material in materials:
                old = db.execute(
                    "SELECT id,revision,material FROM sources WHERE origin=?", (origin,)
                ).fetchone()
                if target:
                    if old and old[0] != target:
                        raise ValueError("Another material already occupies this path")
                    old = db.execute(
                        "SELECT id,revision,material FROM sources WHERE id=?", (target,)
                    ).fetchone()
                    if not old:
                        raise StorageConflictError("Unknown replacement target")
                if (
                    old
                    and replace(decode_material(old[2]), upstream=material.upstream)
                    != material
                ):
                    changes[origin] = old[:2]
            fingerprint = digest(
                json.dumps(
                    [
                        vars(version),
                        target,
                        [(o, digest(_MATERIAL.dump_json(m))) for o, m in materials],
                    ]
                ).encode()
            )
            if choice and (
                choice not in ("replace", "copy") or fingerprint != confirmation
            ):
                raise StorageConflictError("Replacement plan changed")
            if changes and not choice:
                affected = {r[0] for r in changes.values()}
                releases = 0
                pages = set()
                for manifest, edits in db.execute(
                    "SELECT manifest,edits FROM releases ORDER BY id"
                ):
                    if affected.intersection(json.loads(manifest)):
                        releases += 1
                        pages.update(
                            x.page.wiki_id for x in _EDITS.validate_json(edits)
                        )
                raise ReplacementRequired(
                    fingerprint, releases, len(pages), len(changes)
                )
            for origin, material in materials:
                if origin in changes:
                    key, rev = changes[origin]
                    if choice == "copy":
                        older = key
                        key, rev = str(uuid4()), 0
                        db.execute(
                            "CREATE TABLE IF NOT EXISTS succession(older TEXT PRIMARY KEY, newer TEXT)"
                        )
                        db.execute("INSERT INTO succession VALUES (?,?)", (older, key))
                        if db.execute(
                            "SELECT 1 FROM sources WHERE origin=?", (origin,)
                        ).fetchone():
                            db.execute(
                                "UPDATE sources SET origin=? WHERE origin=?",
                                (str(uuid4()), origin),
                            )
                    else:
                        self._invalidate(db, key)
                    db.execute(
                        "INSERT INTO sources VALUES(?,?,?,?)",
                        (key, origin, rev + 1, _MATERIAL.dump_json(material)),
                    )
                    db.execute("UPDATE project SET generation=generation+1")
                    ids.append(key)
                    continue
                if target:
                    db.execute(
                        "UPDATE sources SET origin=?,material=? WHERE id=?",
                        (origin, _MATERIAL.dump_json(material), target),
                    )
                    ids.append(target)
                    continue
                old = db.execute(
                    "SELECT id, revision, material FROM sources WHERE origin=?",
                    (origin,),
                ).fetchone()
                key, rev = str(uuid4()), 1
                if old:
                    key, rev, data = old
                    prior = decode_material(data)
                    if replace(prior, upstream=material.upstream) == material:
                        db.execute(
                            "UPDATE sources SET material=? WHERE id=?",
                            (_MATERIAL.dump_json(material), key),
                        )
                        ids.append(key)
                        continue
                    raise StorageConflictError("Unconfirmed change")
                db.execute(
                    "INSERT INTO sources VALUES (?,?,?,?)",
                    (key, origin, rev, _MATERIAL.dump_json(material)),
                )
                db.execute("UPDATE project SET generation=generation+1")
                ids.append(key)
        return ids

    async def snapshot(self, *, pinned=False, external=False):
        with self.connection() as db:
            version = self.version(db)
            grant = None
            if external:
                mode, head, grant = sharing(db)
                if mode == "private":
                    raise PermissionError("External access disabled")
                version = replace(version, head=head, external=True)
                pinned = True
            rows = db.execute(
                "SELECT id,revision,material FROM sources ORDER BY rowid"
            ).fetchall()
            succession = (
                db.execute("SELECT older,newer FROM succession").fetchall()
                if _table(db, "succession")
                else []
            )
            releases = db.execute(
                "SELECT * FROM releases WHERE id<=? ORDER BY id", (version.head,)
            ).fetchall()
        if (releases[-1][0] if releases else 0) != version.head:
            raise StorageConflictError("Invalid release head")
        published = json.loads(releases[-1][1]) if releases else {}
        if grant is not None:
            if version.head and published != grant:
                raise StorageConflictError("Invalid share")
            published = grant
        sources, manifest, library = {}, {}, {}
        for key, rev, data in rows:
            if pinned and key not in published:
                continue
            source = decode_material(data)
            sources[key] = source
            manifest[key] = rev
            library.update(source.library(key, rev))
        if pinned and manifest != published:
            raise StorageConflictError("Expired share")
        scope = Scope(self.id, str(os.getuid()))
        stage = MemoryStore()
        snapshot = Snapshot(
            version,
            scope,
            stage,
            sources,
            manifest,
            library,
            Coverage(),
            published,
            {},
            {a: b for a, b in succession if a in manifest and b in manifest},
        )
        chunks = snapshot.chunks
        await stage.set_library(scope, chunks.values())
        previous = {}
        for _, frozen, edits, notes, refs, ranges, metrics in releases:
            frozen = json.loads(frozen)
            if not previous.items() <= frozen.items() <= manifest.items():
                raise StorageConflictError("Invalid release ancestry")
            previous = frozen
            notebook = await Notebook.load(stage, scope)
            notebook.restore(json.loads(notes))
            evidence = tuple(chunks[k] for k in json.loads(refs))
            if any(str(c.input_id) not in frozen for c in evidence):
                raise StorageConflictError("Evidence outside release")
            delta = WikiChanges(
                _EDITS.validate_json(edits), notebook, evidence, Coverage()
            )
            await stage.commit_wiki(scope, delta)
            for doc, intervals in json.loads(ranges).items():
                for a, b in intervals:
                    snapshot.coverage.add(doc, a, b - a)
            snapshot.metrics = json.loads(metrics)
        self.check(version, pinned=pinned)
        return snapshot

    async def publish(self, snapshot, delta, metrics):
        numbers = {f"doc:{i}": doc.id for i, doc in snapshot.vault().docs.items()}
        ranges = {numbers[key]: spans for key, spans in delta.coverage.spans.items()}
        await snapshot.store.commit_wiki(snapshot.scope, delta)
        row = (
            json.dumps(snapshot.manifest),
            _EDITS.dump_json(delta.pages),
            json.dumps(delta.notebook.snapshot()),
            json.dumps([c.chunk_id for c in delta.evidence]),
            json.dumps(ranges),
            json.dumps(metrics),
        )
        v = snapshot.version
        with self.connection(write=True) as db:
            seq = db.execute(
                "INSERT INTO releases VALUES (NULL,?,?,?,?,?,?)", row
            ).lastrowid
            changed = db.execute(
                """UPDATE project SET head=? WHERE id=? AND generation=?
                                    AND grant_epoch=? AND head=?""",
                (seq, v.project, v.generation, v.grant_epoch, v.head),
            )
            if changed.rowcount != 1:
                raise StorageConflictError("Concurrent publication or material change")
        return seq
