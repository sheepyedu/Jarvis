"""Pointer-only inventory of Codex threads and Orca conversations."""

import fcntl
import json
import os
import re
import sqlite3
import subprocess
from contextlib import closing
from datetime import UTC, datetime
from pathlib import Path

from .. import filter_gate
from . import reader

HOME = Path.home() / "Library/Application Support/Jarvis/codex"
DESCRIPTOR = {
    "auth": "local_or_ssh_alias",
    "command": ["jarvis-connect", "codex"],
    "fields": [
        {"name": "host", "control": "ssh_alias", "default": "local"},
        {"name": "background", "control": "toggle", "local_only": True},
    ],
    "storage": "references_only",
    "remote_schedule": False,
    "actions": ["probe", "sync", "list", "read", "files", "status", "forget"],
}


def validate(host):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,99}", host):
        raise ValueError("ssh_alias_required")
    return host


def fetch(host, request=None):
    validate(host)
    from ..jarvis.timing import preference

    orca_rule = preference(HOME.parent, "orca")
    linked = (
        orca_rule.get("orcaLink") is True
        and orca_rule.get("enabled", True)
        and not (HOME.parent / "local_agents/paused").exists()
    )
    if host == "local":
        return reader.run(request, include_orca=linked)
    # All executable arguments are constant. No paths or user queries in the remote command.
    program = (
        Path(reader.__file__).read_text()
        + "\nprint(json.dumps(run("
        + repr(request)
        + (", True" if linked else "")
        + "),ensure_ascii=True))\n"
    )
    proc = subprocess.run(
        [
            "/usr/bin/ssh",
            "-T",
            "-oBatchMode=yes",
            "-oStrictHostKeyChecking=yes",
            "-oForwardAgent=no",
            "-oForwardX11=no",
            "-oClearAllForwardings=yes",
            "-oConnectTimeout=10",
            host,
            "python3 -I -B -",
        ],
        input=program.encode(),
        capture_output=True,
        timeout=60,
        check=False,
    )
    if proc.returncode:
        raise RuntimeError(
            "ssh_failed" if proc.returncode == 255 else "remote_reader_failed"
        )
    return json.loads(proc.stdout)


SCHEMA = """
CREATE TABLE IF NOT EXISTS threads(host TEXT,id TEXT,cwd TEXT,created INTEGER,updated INTEGER,
 archived INTEGER,subagent INTEGER,rollout TEXT,bytes INTEGER,history TEXT,resolved INTEGER,
 PRIMARY KEY(host,id)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS links(host TEXT,session TEXT,id TEXT,journal TEXT,
 PRIMARY KEY(host,session)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS files(host TEXT,path TEXT,provider TEXT,bytes INTEGER,
 PRIMARY KEY(host,path)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS runs(host TEXT PRIMARY KEY,at TEXT,empty_orca INTEGER,
 has_state INTEGER,has_orca INTEGER,has_history INTEGER) WITHOUT ROWID;
"""
TABLES = {
    "threads": "id cwd created updated archived subagent rollout bytes history resolved",
    "links": "session id journal",
    "files": "path provider bytes",
}


class CodexConnector:
    def __init__(self, home=HOME):
        self.home = Path(home)
        self.dbpath = self.home / "refs.sqlite3"

    def open(self, write=False):
        if write:
            self.home.mkdir(mode=0o700, parents=True, exist_ok=True)
            if (
                self.home.is_symlink()
                or self.home.stat().st_mode & 0o077
                or self.dbpath.is_symlink()
            ):
                raise PermissionError("private_dir_required")
            os.close(os.open(self.dbpath, os.O_CREAT | os.O_WRONLY, 0o600))
            db = sqlite3.connect(self.dbpath, timeout=10)
            db.execute("PRAGMA secure_delete=ON")
            db.executescript(SCHEMA)
        else:
            db = sqlite3.connect(self.dbpath.as_uri() + "?mode=ro", uri=True)
        db.row_factory = sqlite3.Row
        return closing(db)

    def sync(self, host="local"):
        validate(host)
        self.home.mkdir(mode=0o700, parents=True, exist_ok=True)
        if self.home.is_symlink() or self.home.stat().st_mode & 0o077:
            raise PermissionError("private_dir_required")
        fd = os.open(
            self.home / (host + ".lock"),
            os.O_CREAT | os.O_APPEND | os.O_WRONLY | os.O_NOFOLLOW,
            0o600,
        )
        with os.fdopen(fd, "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            data = fetch(host)
            counts = {}
            with self.open(True) as db, db:
                db.execute("BEGIN IMMEDIATE")
                old = db.execute("SELECT * FROM runs WHERE host=?", (host,)).fetchone()
                if old and any(
                    old[k] and not data[k] and not (k == "has_orca" and data.get("orca_skipped"))
                    for k in ("has_state", "has_orca", "has_history")
                ):
                    raise RuntimeError("source_unavailable")
                rejected_threads = set()
                rejected_sessions = set()
                for table, fields in TABLES.items():
                    cols = fields.split()
                    previous = {
                        r[1]: tuple(r)[1:]
                        for r in db.execute(
                            f"SELECT * FROM {table} WHERE host=?", (host,)
                        )
                    }
                    current = {
                        r[cols[0]]: tuple(r[k] for k in cols) for r in data[table]
                    }
                    if len(current) != len(data[table]):
                        raise RuntimeError("duplicate_key")
                    if previous and not current and table == "threads":
                        raise RuntimeError("empty_source")
                    candidates = data[table]
                    if table == "links" and rejected_threads:
                        candidates = [row for row in candidates if row["id"] not in rejected_threads]
                    if table == "files" and (rejected_threads or rejected_sessions):
                        candidates = [
                            row for row in candidates
                            if Path(row["path"]).parent.name not in (
                                rejected_threads if row["provider"] == "codex" else rejected_sessions
                            )
                        ]
                    kept, dropped = filter_gate.apply_filter(
                        filter_gate.root_for(self.home), "codex", candidates,
                        scope=host, record_type=table[:-1],
                        record_id=lambda r, key=cols[0]: r[key],
                        revision=lambda r: r.get("updated", r.get("bytes", "")),
                        payload=lambda r, names=cols: {k: r[k] for k in names},
                    )
                    if table == "threads":
                        rejected_threads = dropped
                    elif table == "links":
                        rejected_sessions = {r["session"] for r in data[table]} - {r["session"] for r in kept}
                    if kept is not data[table]:
                        current = {r[cols[0]]: tuple(r[k] for k in cols) for r in kept}
                    removed = previous.keys() - current.keys()
                    changed = [
                        (host, *v) for k, v in current.items() if previous.get(k) != v
                    ]
                    db.executemany(
                        f"DELETE FROM {table} WHERE host=? AND {cols[0]}=?",
                        [(host, k) for k in removed],
                    )
                    marks = ",".join("?" for _ in range(len(cols) + 1))
                    db.executemany(
                        f"INSERT OR REPLACE INTO {table} VALUES ({marks})", changed
                    )
                    counts[table] = {"upserted": len(changed), "removed": len(removed)}
                db.execute(
                    "INSERT OR REPLACE INTO runs VALUES(?,?,?,?,?,?)",
                    (
                        host,
                        datetime.now(UTC).isoformat(timespec="seconds"),
                        data["empty_orca"],
                        data["has_state"],
                        data["has_orca"],
                        data["has_history"],
                    ),
                )
            filter_gate.after_sync("codex", changes=counts)
            return {"host": host, "changes": counts, "status": self.status(host)}

    def status(self, host="local"):
        validate(host)
        if not self.dbpath.exists():
            return {"indexed": False}
        with self.open() as db:
            run = db.execute("SELECT * FROM runs WHERE host=?", (host,)).fetchone()
            if not run:
                return {"indexed": False}
            totals = db.execute(
                """SELECT count(*) threads,coalesce(sum(subagent),0) subagents,
              count(rollout) paths,count(history) projected,coalesce(sum(bytes),0) referenced_bytes,
              coalesce(sum(resolved),0) remapped,coalesce(sum(archived),0) archived,
              count(*) filter(where history is null and not exists
              (select 1 from links l where l.host=t.host and l.id=t.id)) no_reader
              FROM threads t WHERE host=?""",
                (host,),
            ).fetchone()
            return {
                "indexed": True,
                **dict(run),
                **dict(totals),
                "orca": db.execute(
                    "select count(*) from links where host=?", (host,)
                ).fetchone()[0],
                "attachments": db.execute(
                    "select count(*) from files where host=?", (host,)
                ).fetchone()[0],
                "index_bytes_all_hosts": self.dbpath.stat().st_size,
            }

    def search(
        self,
        host="local",
        *,
        project="",
        orca=False,
        subagents=False,
        limit=20,
        offset=0,
    ):
        validate(host)
        if not (1 <= limit <= 10000 and offset >= 0):
            raise ValueError("pagination")
        with self.open() as db:
            rows = db.execute(
                """SELECT t.*, group_concat(l.session) sessions,max(l.journal) journal
                FROM threads t LEFT JOIN links l ON l.host=t.host AND l.id=t.id
                WHERE t.host=? AND (? OR NOT t.subagent)
                AND (?='' OR instr(lower(t.cwd),lower(?))) AND (NOT ? OR l.session IS NOT NULL)
                GROUP BY t.host,t.id ORDER BY t.updated DESC,t.id LIMIT ? OFFSET ?""",
                (host, subagents, project, project, orca, limit, offset),
            )
            result = []
            for r in rows:
                obj = dict(r)
                sessions = obj.pop("sessions")
                obj["orca_sessions"] = sessions.split(",") if sessions else []
                result.append(obj)
            return result

    def files(self, host="local", limit=20, offset=0):
        validate(host)
        if not (1 <= limit <= 10000 and offset >= 0):
            raise ValueError("pagination")
        with self.open() as db:
            return [
                dict(r)
                for r in db.execute(
                    "SELECT * FROM files WHERE host=? ORDER BY path LIMIT ? OFFSET ?",
                    (host, limit, offset),
                )
            ]

    def read(
        self, uid, host="local", *, via="auto", after=-1, limit=10, chars=1000, skip=0
    ):
        validate(host)
        uid = uid.removeprefix("orca_session_id:").removeprefix("orca:")
        if not reader.UUID.fullmatch(uid) or via not in ("auto", "orca", "codex"):
            raise ValueError("invalid_identifier")
        with self.open() as db:
            matches = db.execute(
                """select t.id,t.history,l.session from threads t left join links l
              on l.host=t.host and l.id=t.id where t.host=? and (t.id=? or l.session=?)""",
                (host, uid, uid),
            ).fetchall()
        if not matches:
            raise ValueError("unknown_session")
        rec = matches[0]
        if via == "auto":
            via = "orca" if rec["session"] else "codex"
        if via == "orca" and len(matches) > 1:
            raise ValueError("specify_orca_session")
        if (via == "orca" and not rec["session"]) or (
            via == "codex" and not rec["history"]
        ):
            raise ValueError("source_not_available")
        request = {
            "id": rec["session"] if via == "orca" else rec["id"],
            "via": via,
            "after": int(after),
            "limit": int(limit),
            "chars": int(chars),
            "skip": int(skip),
            "native": rec["id"],
        }
        if not (
            -1 <= after < 2**63
            and 1 <= limit <= 50
            and 1 <= chars <= 4000
            and skip >= 0
            and (skip == 0 or limit == 1)
        ):
            raise ValueError("invalid_page")
        return {"host": host, "via": via, **fetch(host, request)}

    def forget(self, host):
        validate(host)
        with self.open(True) as db, db:
            db.execute("PRAGMA secure_delete=ON")
            for table in (*TABLES, "runs"):
                db.execute(f"DELETE FROM {table} WHERE host=?", (host,))
        return {"forgotten": host}
