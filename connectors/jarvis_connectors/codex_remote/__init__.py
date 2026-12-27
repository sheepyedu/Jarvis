"""Remote Codex text and pointer cache. All reads except probe/sync/fetch are offline."""

import base64
import hashlib
import json
import os
import re
import sqlite3
import subprocess
import sys
import uuid
from contextlib import closing
from datetime import datetime, timezone
from importlib import import_module
from pathlib import Path

from . import reader

HOME = Path.home() / "Library/Application Support/Jarvis/codex-remote"
DIRECTORY_EXAMPLES = {
    "default": "~/.codex",
    "linux": ["/home/<user>/.codex", "/root/.codex"],
    "macos": "/Users/<user>/.codex",
    "custom": "/data/dev/codex-profile",
    "sessions": "~/.codex/sessions/2026/12/26/rollout-*.jsonl",
    "archived": "~/.codex/archived_sessions/",
    "work": "/srv/projects/demo",
}
DESCRIPTOR = {
    "command": ["jarvis-connect", "codex-remote"],
    "directory_examples": DIRECTORY_EXAMPLES,
    "storage": "filtered_text_and_file_pointers",
    "interval_seconds": 1200,
}
SCHEMA = """
PRAGMA secure_delete=ON;
PRAGMA temp_store=MEMORY;
CREATE TABLE IF NOT EXISTS servers(server_id TEXT PRIMARY KEY,label TEXT,ssh_host TEXT,ssh_port INTEGER,
 ssh_user TEXT,identity_file TEXT,proxy_jump TEXT,codex_dir TEXT,resolved_dir TEXT,enabled INTEGER,
 last_ok TEXT,last_error TEXT);
CREATE TABLE IF NOT EXISTS threads(server_id TEXT,id TEXT,cwd TEXT,created INTEGER,updated INTEGER,
 archived INTEGER,subagent INTEGER,rollout TEXT,bytes INTEGER, PRIMARY KEY(server_id,id));
CREATE TABLE IF NOT EXISTS messages(server_id TEXT,thread_id TEXT,ordinal INTEGER,role TEXT,
 at_ms INTEGER,text TEXT,content_hash TEXT,PRIMARY KEY(server_id,thread_id,ordinal));
CREATE TABLE IF NOT EXISTS files(server_id TEXT,ref_id TEXT,thread_id TEXT,remote_path TEXT,
 provider TEXT,bytes INTEGER,mtime_ms INTEGER,uri TEXT,PRIMARY KEY(server_id,ref_id));
CREATE TABLE IF NOT EXISTS runs(server_id TEXT PRIMARY KEY,at TEXT,cursor_ms INTEGER,
 threads INTEGER,messages INTEGER,files INTEGER,status TEXT);
CREATE TABLE IF NOT EXISTS bindings(server_id TEXT PRIMARY KEY,epoch TEXT,identity TEXT);
CREATE TABLE IF NOT EXISTS cursors(server_id TEXT,thread_id TEXT,mtime_ns INTEGER,max_ordinal INTEGER,
 PRIMARY KEY(server_id,thread_id));
"""
FIELDS = {
    "threads": "id cwd created updated archived subagent rollout bytes",
    "messages": "thread_id ordinal role at_ms text content_hash",
    "files": "ref_id thread_id remote_path provider bytes mtime_ms uri",
}


def ssh_command(server):
    host = server["ssh_host"]
    if not re.fullmatch(r"[a-zA-Z0-9_:][a-zA-Z0-9_.:-]*", host):
        raise ValueError("invalid_host")
    cmd = [
        "/usr/bin/ssh",
        "-T",
        "-oBatchMode=yes",
        "-oStrictHostKeyChecking=yes",
        "-oForwardAgent=no",
        "-oForwardX11=no",
        "-oClearAllForwardings=yes",
        "-oConnectTimeout=10",
        "-oControlPath=none",
    ]
    if server.get("ssh_port") is not None:
        if not 0 < int(server["ssh_port"]) < 65536:
            raise ValueError("invalid_port")
        cmd.extend(["-p", str(server["ssh_port"])])
    for key, opt, pattern in [
        ("ssh_user", "-l", r"[A-Za-z0-9_][A-Za-z0-9_.-]*"),
        ("proxy_jump", "-J", r"[A-Za-z0-9_\[][A-Za-z0-9_:.,@\[\]-]*"),
    ]:
        value = server.get(key)
        if value:
            if not re.fullmatch(pattern, value) or ",-" in value:
                raise ValueError("invalid_" + key)
            cmd.extend([opt, value])
    if server.get("identity_file"):
        cmd.extend(["-i", os.path.expanduser(server["identity_file"])])
    return cmd + [host, "python3 -I -B -"]


def fetch(server, request):
    # Only a fixed command crosses the remote shell. Untrusted values stay in JSON.
    program = (
        Path(reader.__file__).read_text()
        + "\nrequest=json.loads("
        + repr(json.dumps(request))
        + ")\n"
        + """
try:
    print(json.dumps(run(request)))
except Exception as exc:
    code=str(exc)
    print(json.dumps({"error":code if re.fullmatch("[a-z_]+",code) else "remote_reader_failed"}))
"""
    )
    try:
        result = subprocess.run(
            ssh_command(server),
            check=False,
            input=program.encode(),
            capture_output=True,
            timeout=180,
        )
    except (OSError, subprocess.TimeoutExpired):
        raise RuntimeError("host_offline") from None
    if result.returncode:
        if result.returncode == 255 and any(
            mark in (result.stderr or b"")
            for mark in (
                b"REMOTE HOST IDENTIFICATION HAS CHANGED",
                b"Host key verification failed",
            )
        ):
            raise RuntimeError("host_identity_changed")
        raise RuntimeError(
            "host_offline" if result.returncode == 255 else "remote_reader_failed"
        )
    data = json.loads(result.stdout)
    if "error" in data:
        raise RuntimeError(data["error"])
    return data


def gate_module(home):
    try:
        return import_module("jarvis_connectors.filter_gate")
    except ModuleNotFoundError as exc:
        if exc.name != "jarvis_connectors.filter_gate":
            raise
        if (home.parent / "filter/config-v1.json").exists():
            raise RuntimeError("filter_unavailable") from None
        return None


def revision(row):
    return row.get("content_hash", row.get("mtime_ms", row.get("updated")))


def key(table, row):
    if table == "messages":
        return row["thread_id"] + "/" + str(row["ordinal"])
    return row["id" if table == "threads" else "ref_id"]


class RemoteCodexConnector:
    def __init__(self, home=HOME, *, transport=None, filter_fn=None):
        self.home = Path(home)
        self.dbpath = self.home / "store.sqlite3"
        self.transport = transport or fetch
        self.filter_fn = filter_fn

    def open(self):
        self.home.mkdir(mode=0o700, parents=True, exist_ok=True)
        if self.home.is_symlink() or self.home.stat().st_mode & 0o077:
            raise PermissionError("private_dir_required")
        fd = os.open(self.dbpath, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        try:
            os.fchmod(fd, 0o600)
        finally:
            os.close(fd)
        db = sqlite3.connect(self.dbpath, timeout=15)
        db.row_factory = sqlite3.Row
        db.executescript(SCHEMA)
        return closing(db)

    def add(
        self,
        server_id,
        ssh_host=None,
        *,
        label=None,
        ssh_port=None,
        ssh_user=None,
        identity_file=None,
        proxy_jump=None,
        codex_dir="~/.codex",
        enabled=True,
    ):
        if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}", server_id):
            raise ValueError("invalid_server_id")
        if (
            not (
                codex_dir in ("$CODEX_HOME", "${CODEX_HOME}")
                or codex_dir.startswith(("/", "~/"))
            )
            or ".." in Path(codex_dir).parts
        ):
            raise ValueError("invalid_codex_dir")
        values = (
            server_id,
            label or server_id,
            ssh_host or server_id,
            ssh_port,
            ssh_user,
            identity_file,
            proxy_jump,
            codex_dir,
        )
        ssh_command(
            dict(
                zip(
                    [
                        "server_id",
                        "label",
                        "ssh_host",
                        "ssh_port",
                        "ssh_user",
                        "identity_file",
                        "proxy_jump",
                        "codex_dir",
                    ],
                    values,
                )
            )
        )
        with self.open() as db, db:
            db.execute("BEGIN IMMEDIATE")
            existing = db.execute(
                "SELECT * FROM servers WHERE server_id=?", (server_id,)
            ).fetchone()
            if existing:
                if tuple(existing)[2:8] != values[2:]:
                    raise ValueError("server_binding_conflict")
                db.execute(
                    "UPDATE servers SET label=?,enabled=? WHERE server_id=?",
                    (values[1], int(enabled), server_id),
                )
                return {"server_id": server_id}
            db.execute(
                "INSERT INTO servers VALUES(?,?,?,?,?,?,?,?,NULL,?,NULL,NULL)",
                (*values, int(enabled)),
            )
            db.execute(
                "INSERT INTO bindings VALUES(?,?,NULL)", (server_id, uuid.uuid4().hex)
            )
        return {"server_id": server_id}

    def list_servers(self):
        return self._rows("SELECT * FROM servers ORDER BY server_id")

    def _rows(self, query, args=()):
        with self.open() as db:
            return [dict(r) for r in db.execute(query, args)]

    def _server(self, sid):
        matches = self._rows(
            "SELECT * FROM servers JOIN bindings USING(server_id) WHERE server_id=?",
            (sid,),
        )
        if not matches:
            raise ValueError("unknown_server")
        return matches[0]

    def forget(self, server_id, *, remove=False):
        with self.open() as db, db:
            for table in ("messages", "files", "threads", "cursors", "runs"):
                db.execute(f"DELETE FROM {table} WHERE server_id=?", (server_id,))
            if remove:
                for table in ("servers", "bindings"):
                    db.execute(f"DELETE FROM {table} WHERE server_id=?", (server_id,))
            else:
                db.execute(
                    "UPDATE servers SET resolved_dir=NULL,last_ok=NULL,last_error=NULL WHERE server_id=?",
                    (server_id,),
                )
                db.execute(
                    "UPDATE bindings SET epoch=?,identity=NULL WHERE server_id=?",
                    (uuid.uuid4().hex, server_id),
                )
        return {"server_id": server_id, "forgotten": True}

    def remove(self, server_id):
        return self.forget(server_id, remove=True)

    def _remote(self, server, action, **params):
        if not server["enabled"]:
            raise RuntimeError("disabled")
        try:
            return self.transport(
                server,
                dict(
                    action=action,
                    codex_dir=server["codex_dir"],
                    resolved_dir=server["resolved_dir"],
                    binding=server["identity"],
                    **params,
                ),
            )
        except (OSError, subprocess.TimeoutExpired):
            raise RuntimeError("host_offline") from None

    def probe(self, server_id, *, app_server=False):
        data = self._remote(self._server(server_id), "scan", app_server=app_server)
        return {
            "resolved_dir": data["resolved_dir"],
            "threads": len(data["threads"]),
            "files": len(data["files"]),
        }

    def _approve(self, scope, table, rows, predicate):
        gate = gate_module(self.home)
        if gate:
            rows, _ = gate.apply_filter(
                gate.root_for(self.home),
                "codex-remote",
                rows,
                scope=scope,
                record_type=table[:-1],
                record_id=lambda r: key(table, r),
                revision=revision,
            )
        if predicate and table != "threads":
            rows = [r for r in rows if predicate(dict(r, kind=table[:-1])) is True]
        return list(rows)

    def sync(self, server_id, *, app_server=False, filter_fn=None):
        server = self._server(server_id)
        try:
            result = self._sync(server, app_server, filter_fn or self.filter_fn)
            gate = sys.modules.get("jarvis_connectors.filter_gate")
            if gate and hasattr(gate, "after_sync"):
                gate.after_sync("codex-remote", records=result["messages"])
            return result
        except Exception as exc:
            error = (
                str(exc) if re.fullmatch("[a-z_]{1,64}", str(exc)) else "sync_failed"
            )
            with self.open() as db, db:
                db.execute(
                    """UPDATE servers SET last_error=? WHERE server_id=? AND EXISTS
                            (SELECT 1 FROM bindings WHERE server_id=? AND epoch=?)""",
                    (error, server_id, server_id, server["epoch"]),
                )
            raise

    def _sync(self, server, app_server, predicate):
        sid = server["server_id"]
        with self.open() as db:
            db.execute("BEGIN")
            previous = db.execute(
                "SELECT at,cursor_ms FROM runs WHERE server_id=?", (sid,)
            ).fetchone()
            known = {
                r["id"]: dict(r, hashes={})
                for r in db.execute(
                    """SELECT id,updated,bytes,mtime_ns,max_ordinal FROM threads t JOIN cursors c
                   ON c.server_id=t.server_id AND c.thread_id=t.id WHERE t.server_id=?""",
                    (sid,),
                )
            }
            for uid, n, h in db.execute(
                "SELECT thread_id,ordinal,content_hash FROM messages WHERE server_id=?",
                (sid,),
            ):
                if uid in known:
                    known[uid]["hashes"][str(n)] = h
        data = self._remote(
            server,
            "sync",
            known=known,
            since_ms=(previous[1] if previous else 0) - 120000,
            app_server=app_server,
        )
        unavailable = data.get("unavailable", 0)
        status = "partial" if unavailable else "ok"
        scope = (sid, server["epoch"], data["binding"], data["resolved_dir"])
        candidates = {t: [] for t in FIELDS}
        for table, fields in FIELDS.items():
            for row in data[table]:
                if table == "files":
                    row["uri"] = "jarvis-remote://" + sid + "/" + row["ref_id"]
                candidates[table].append(
                    dict(server_id=sid, **{k: row[k] for k in fields.split()})
                )
        # Re-evaluate existing approvals, including records outside the incremental transfer.
        # A previously rejected record never needs a plaintext retry cache.
        rejected_ids = {}
        for table in FIELDS:
            old = {
                key(table, r): r
                for r in self._rows(f"SELECT * FROM {table} WHERE server_id=?", (sid,))
            }
            merged = dict(old)
            merged.update((key(table, r), r) for r in candidates[table])
            accepted = self._approve(scope, table, list(merged.values()), predicate)
            rejected_ids[table] = set(merged) - {key(table, r) for r in accepted}
            candidates[table] = [r for r in accepted if old.get(key(table, r)) != r]
        rejected = rejected_ids["threads"]
        now = datetime.now(timezone.utc).isoformat()  # noqa: UP017 - Apple Python 3.9
        cursor = max(
            [previous[1] if previous else 0] + [t["updated"] for t in data["threads"]]
        )
        with self.open() as db, db:
            db.execute("BEGIN IMMEDIATE")
            current = db.execute(
                "SELECT epoch FROM bindings WHERE server_id=?", (sid,)
            ).fetchone()
            run = db.execute(
                "SELECT at,cursor_ms FROM runs WHERE server_id=?", (sid,)
            ).fetchone()
            if not current or current[0] != server["epoch"] or run != previous:
                raise RuntimeError("sync_superseded")
            for uid in rejected:
                for table, column in (
                    ("threads", "id"),
                    ("cursors", "thread_id"),
                    ("files", "thread_id"),
                    ("messages", "thread_id"),
                ):
                    db.execute(
                        f"DELETE FROM {table} WHERE server_id=? AND {column}=?",
                        (sid, uid),
                    )
            db.executemany(
                "DELETE FROM messages WHERE server_id=? AND thread_id=? AND ordinal=?",
                ((sid, *k.rsplit("/", 1)) for k in rejected_ids["messages"]),
            )
            db.executemany(
                "DELETE FROM files WHERE server_id=? AND ref_id=?",
                ((sid, k) for k in rejected_ids["files"]),
            )
            for table, fields in FIELDS.items():
                names = ["server_id"] + fields.split()
                db.executemany(
                    f"INSERT OR REPLACE INTO {table} VALUES ({','.join('?' for _ in names)})",
                    (
                        tuple(row[k] for k in names)
                        for row in candidates[table]
                        if row.get("thread_id") not in rejected
                    ),
                )
            for t in data["threads"]:
                uid = t["id"]
                if uid not in rejected and uid in data["checked"]:
                    db.execute(
                        "INSERT OR REPLACE INTO cursors VALUES(?,?,?,?)",
                        (
                            sid,
                            uid,
                            t.get("mtime_ns"),
                            max(data["checked"][uid], default=-1),
                        ),
                    )
            counts = [
                db.execute(
                    f"SELECT count(*) FROM {table} WHERE server_id=?", (sid,)
                ).fetchone()[0]
                for table in FIELDS
            ]
            db.execute(
                "INSERT OR REPLACE INTO runs VALUES(?,?,?,?,?,?,?)",
                (sid, now, cursor, *counts, status),
            )
            db.execute(
                "UPDATE servers SET last_ok=?,last_error=NULL,resolved_dir=? WHERE server_id=?",
                (now, data["resolved_dir"], sid),
            )
            db.execute(
                "UPDATE bindings SET identity=? WHERE server_id=?",
                (data["binding"], sid),
            )
        return dict(
            server_id=sid,
            status=status,
            unavailable=unavailable,
            received=len(data["messages"]),
            **dict(zip(FIELDS, counts)),
        )

    def sync_all(self):
        results = []
        for server in self.list_servers():
            if server["enabled"]:
                sid = server["server_id"]
                try:
                    results.append(self.sync(sid))
                except Exception:  # noqa: BLE001 - isolate each remote host
                    results.append(
                        {"server_id": sid, "status": self._server(sid)["last_error"]}
                    )
        return results

    def status(self, server_id):
        return self._rows(
            """SELECT s.server_id,s.last_ok,s.last_error,s.resolved_dir,
                r.cursor_ms,r.threads,r.messages,r.files,coalesce(s.last_error,r.status,'new') AS status
                FROM servers s LEFT JOIN runs r USING(server_id) WHERE s.server_id=?""",
            (server_id,),
        )[0]

    def _visible(self, table, query, args):
        # A newly enabled or tightened policy must not expose an older cache while offline.
        gate = gate_module(self.home)
        rows = self._rows(query, args)
        if not gate or not rows:
            return rows
        root = gate.root_for(self.home)
        source = "codex-remote"
        policy = gate._config(root, source)
        if not policy:
            return rows
        sid = args[0]
        server = self._server(sid)
        binding = [sid, server["epoch"], server["identity"], server["resolved_dir"]]
        kind = table[:-1]

        def digest(values):
            return hashlib.sha256(gate.encode(values)).hexdigest()

        scope = digest([str(root.absolute()), source, binding, kind])
        path = root / "filter/decisions-v1.sqlite3"
        if path.is_symlink() or not path.is_file():
            return []
        result = []
        with closing(
            sqlite3.connect(path.absolute().as_uri() + "?mode=ro", uri=True)
        ) as db:
            db.execute("PRAGMA trusted_schema=OFF")
            db.execute("PRAGMA query_only=ON")
            for row in rows:
                identifier = key(table, row)
                h = digest(
                    [
                        {
                            "id": identifier,
                            "rev": str(revision(row)),
                            "source": source,
                            "record_type": kind,
                            "payload": row,
                        }
                    ]
                )
                if db.execute(
                    """SELECT 1 FROM decisions WHERE scope=? AND policy=? AND record_id=?
                               AND content_hash=? AND keep=1""",
                    (scope, policy["policy_version"], identifier, h),
                ).fetchone():
                    result.append(row)
        if gate._config(root, source) != policy:
            raise RuntimeError("filter_changed")
        return result

    def threads(self, server_id, limit=100, offset=0):
        return self._visible(
            "threads",
            "SELECT * FROM threads WHERE server_id=? ORDER BY updated DESC,id LIMIT ? OFFSET ?",
            (server_id, limit, offset),
        )

    def messages(self, server_id, thread_id, limit=100, offset=0):
        return self._visible(
            "messages",
            "SELECT * FROM messages WHERE server_id=? AND thread_id=? ORDER BY ordinal LIMIT ? OFFSET ?",
            (server_id, thread_id, limit, offset),
        )

    def search(self, server_id, query, limit=100, offset=0):
        return self._visible(
            "messages",
            """SELECT * FROM messages WHERE server_id=? AND instr(lower(text),lower(?))>0
                           ORDER BY at_ms DESC,thread_id,ordinal LIMIT ? OFFSET ?""",
            (server_id, query, limit, offset),
        )

    def files(self, server_id, thread_id=None, limit=100, offset=0):
        return self._visible(
            "files",
            """SELECT * FROM files WHERE server_id=? AND (? IS NULL OR thread_id=?)
                           ORDER BY ref_id LIMIT ? OFFSET ?""",
            (server_id, thread_id, thread_id, limit, offset),
        )

    def fetch_file(self, server_id, ref_id, dest_path):
        server = self._server(server_id)

        def lookup():
            matches = self._visible(
                "files",
                "SELECT * FROM files WHERE server_id=? AND ref_id=?",
                (server_id, ref_id),
            )
            if not matches or not server["identity"]:
                raise ValueError("unknown_reference")
            return matches[0]

        ref = lookup()
        result = self._remote(server, "fetch", ref=ref)
        data = base64.b64decode(result["data"], validate=True)
        if (
            len(data) != ref["bytes"]
            or hashlib.sha256(data).hexdigest() != result["sha256"]
        ):
            raise RuntimeError("file_changed")
        if self._server(server_id)["epoch"] != server["epoch"] or lookup() != ref:
            raise RuntimeError("reference_revoked")
        dest = Path(dest_path)
        fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        try:
            with os.fdopen(fd, "wb") as out:
                out.write(data)
        except BaseException:
            dest.unlink()
            raise
        return {"path": str(dest), "bytes": len(data), "sha256": result["sha256"]}


CodexRemoteConnector = RemoteCodexConnector
