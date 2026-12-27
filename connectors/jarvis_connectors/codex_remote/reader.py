"""Standalone remote reader, shared by SSH and the daemon. Python 3.9+."""

import base64
import hashlib
import json
import os
import re
import shutil
import sqlite3
import stat
import subprocess
import threading
from contextlib import closing, contextmanager
from datetime import datetime
from pathlib import Path


def clean(text):
    return re.sub(
        r"(?i)(?:bearer\s+|(?:password|api[_-]?key|token|secret)[\"']?\s*[:=]\s*[\"']?)[^\s\"']+|(?:sk-|ghp_|github_pat_)[\w-]{12,}|data:[^\s,]+;base64,[\w+/=]+|(?<!\w)[a-zA-Z0-9+/]{512,}={0,2}",
        "[redacted]",
        text,
    )


def resolve_root(value):
    if value in ("$CODEX_HOME", "${CODEX_HOME}"):
        value = os.environ.get("CODEX_HOME")
        if not value:
            raise ValueError("codex_home_unset")
    if (
        not isinstance(value, str)
        or not value.startswith(("/", "~/"))
        or ".." in Path(value).parts
    ):
        raise ValueError("invalid_codex_dir")
    path = Path(value).expanduser()
    if path.is_symlink() or path == Path("/") or not path.is_dir():
        raise ValueError("invalid_codex_dir")
    for p in path.parents:
        if p.is_symlink() and not (
            str(p) in ("/tmp", "/var") and str(p.resolve()) == "/private" + str(p)
        ):
            raise ValueError("unsafe_codex_dir")
    return path.resolve(strict=True)


def digest(data):
    return hashlib.sha256(data.encode()).hexdigest()


def ms(value):
    if not value:
        return 0
    if isinstance(value, str) and not value.isdigit():
        return int(
            datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp() * 1000  # noqa: FURB162 - Python 3.9
        )
    return int(value) if int(value) >= 10**11 else int(value) * 1000


def paths(root, folder):
    top = root / folder
    if top.is_symlink() or not top.exists():
        return

    def fail(exc):
        raise exc

    for directory, dirs, files in os.walk(top, onerror=fail):
        p = Path(directory)
        dirs[:] = [d for d in dirs if not (p / d).is_symlink()]
        for name in files:
            path = p / name
            if stat.S_ISREG(path.lstat().st_mode) and path.resolve(strict=True) == path:
                yield path


def database(root, prefix):
    return max(
        (
            p
            for p in root.glob(prefix + "_*.sqlite")
            if p.stem[len(prefix) + 1 :].isdigit()
            and not p.is_symlink()
            and p.is_file()
        ),
        key=lambda p: int(p.stem.split("_")[-1]),
        default=None,
    )


def connect(path):
    if any(
        Path(str(path) + suffix).is_symlink() for suffix in ("-wal", "-shm", "-journal")
    ):
        raise ValueError("unsafe_sqlite_sidecar")
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=5)
    db.execute("PRAGMA query_only=ON")
    db.execute("PRAGMA trusted_schema=OFF")
    db.execute("PRAGMA temp_store=MEMORY")
    return closing(db)


@contextmanager
def lines(path):
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as f:
        if path.suffix != ".zst":
            yield f
            return
        try:
            from compression import zstd
        except ImportError:
            if not shutil.which("zstd"):
                raise RuntimeError("zstd_unavailable")
            with subprocess.Popen(
                ["zstd", "-dcq"],
                stdin=f,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
            ) as proc:
                try:
                    yield proc.stdout
                finally:
                    proc.stdout.close()
                if proc.wait():
                    raise RuntimeError("invalid_zstd")
        else:
            with zstd.open(f, "rb") as stream:
                yield stream


def records(path):
    with lines(path) as stream:
        for line in stream:
            if not line.strip():
                continue
            try:
                row = json.loads(line)
            except ValueError:
                if not line.endswith(b"\n"):
                    break
                raise ValueError("invalid_rollout")
            if isinstance(row, dict) and isinstance(row.get("payload"), dict):
                yield row


def thread(uid, meta):
    if not isinstance(uid, str) or not re.fullmatch(
        r"[a-zA-Z0-9][a-zA-Z0-9._:-]{0,199}", uid
    ):
        raise ValueError("invalid_thread_id")
    return {
        "id": uid,
        "cwd": meta.get("cwd"),
        "created": ms(meta.get("createdAt") or meta.get("timestamp")),
        "updated": ms(meta.get("updatedAt")),
        "archived": int(bool(meta.get("archived"))),
        "subagent": int("subagent" in str(meta.get("source")).lower()),
        "rollout": None,
        "bytes": 0,
    }


def inventory(root):
    state = database(root, "state")
    history = database(root, "thread_history")
    rows = {}
    if state:
        with connect(state) as db:
            for uid, cwd, created, updated, archived, source in db.execute(
                "SELECT id,cwd,created_at,updated_at,archived,source FROM threads"
            ):
                rows[uid] = thread(
                    uid,
                    {
                        "cwd": cwd,
                        "createdAt": created,
                        "updatedAt": updated,
                        "archived": archived,
                        "source": source,
                    },
                )
    if history:
        with connect(history) as db:
            for uid, stamp in db.execute(
                """SELECT thread_id,max(created_at_ms) FROM thread_items
                WHERE item_type IN ('userMessage','agentMessage') GROUP BY thread_id"""
            ):
                t = rows.setdefault(uid, thread(uid, {}))
                t["updated"] = max(t["updated"], stamp or 0)
                t["history"] = True
    for folder in ("sessions", "archived_sessions"):
        for path in paths(root, folder):
            if not re.fullmatch(r"rollout-.*\.jsonl(?:\.zst)?", path.name):
                continue
            with closing(records(path)) as events:
                first = next(events, {})
            meta = first["payload"] if first.get("type") == "session_meta" else {}
            match = re.search(
                r"([0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})\.jsonl",
                path.name,
            )
            uid = meta.get("id") or (
                match[1] if match else path.name[8:].split(".jsonl")[0]
            )
            t = rows.setdefault(uid, thread(uid, meta))
            if "subagent" in str(meta.get("source")).lower():
                t["subagent"] = 1
            s = path.stat()
            if s.st_mtime_ns >= t.get("mtime_ns", 0):
                t.update(
                    rollout=str(path),
                    bytes=s.st_size,
                    mtime_ns=s.st_mtime_ns,
                    updated=max(t["updated"], s.st_mtime_ns // 1000000),
                    archived=int(folder == "archived_sessions"),
                )
    if not rows and not (
        state
        or history
        or any(
            (root / d).is_dir() and not (root / d).is_symlink()
            for d in ("sessions", "archived_sessions")
        )
    ):
        raise RuntimeError("no_source")
    return rows


def attachment(root, path):
    s = path.stat()
    rel = path.relative_to(root)
    return {
        "ref_id": digest(str(rel)),
        "thread_id": rel.parts[1] if len(rel.parts) > 2 else None,
        "remote_path": str(path),
        "provider": "codex",
        "bytes": s.st_size,
        "mtime_ms": s.st_mtime_ns // 1000000,
    }


def read_file(root, ref):
    # Pin every ancestor with a directory fd. Never open a client-supplied absolute path directly.
    rel = Path(ref["remote_path"]).relative_to(root)
    if (
        len(rel.parts) < 2
        or rel.parts[0] != "attachments"
        or ".." in rel.parts
        or digest(str(rel)) != ref["ref_id"]
    ):
        raise ValueError("unsafe_reference")
    fd = os.open(root, os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
    try:
        for i, name in enumerate(rel.parts):
            child = os.open(
                name,
                os.O_RDONLY
                | os.O_NOFOLLOW
                | os.O_NONBLOCK
                | (os.O_DIRECTORY if i < len(rel.parts) - 1 else 0),
                dir_fd=fd,
            )
            os.close(fd)
            fd = child
        s = os.fstat(fd)
        if not stat.S_ISREG(s.st_mode) or (s.st_size, s.st_mtime_ns // 1000000) != (
            ref["bytes"],
            ref["mtime_ms"],
        ):
            raise ValueError("file_changed")
        with os.fdopen(fd, "rb", closefd=False) as f:
            data = f.read(s.st_size + 1)
        if len(data) != s.st_size or os.fstat(fd).st_mtime_ns != s.st_mtime_ns:
            raise ValueError("file_changed")
        return {
            "data": base64.b64encode(data).decode(),
            "sha256": hashlib.sha256(data).hexdigest(),
        }
    finally:
        os.close(fd)


def visible(item):
    kind = item.get("type")
    if kind == "message":
        role = item.get("role")
        content = item.get("content")
    elif kind in ("userMessage", "user_message"):
        role = "user"
        content = item.get("content", item.get("message"))
    elif kind in ("agentMessage", "agent_message"):
        role = "assistant"
        content = item.get("text", item.get("message"))
    else:
        return
    if role not in ("user", "assistant") or item.get("hidden"):
        return
    if isinstance(content, list):
        content = "\n".join(
            b["text"]
            for b in content
            if isinstance(b, dict)
            and b.get("type") in ("text", "input_text", "output_text")
            and isinstance(b.get("text"), str)
        )
    if isinstance(content, str) and content.strip() and "\x00" not in content:
        if role == "user" and content.lstrip().startswith(
            (
                "<environment_context>",
                "<permissions instructions>",
                "# AGENTS.md instructions for ",
                "<turn_aborted>",
            )
        ):
            return
        return role, clean(content)


def log_messages(path):
    # Avoid double-counting event_msg mirrors while preserving repeated user prompts.
    entries = []
    canonical = set()
    for row in records(path):
        if row["type"] not in ("response_item", "event_msg"):
            continue
        pair = visible(row["payload"])
        if not pair:
            continue
        primary = row["type"] == "response_item"
        if primary:
            canonical.add(pair[0])
        entries.append((primary, ms(row.get("timestamp")), pair))
    for n, (primary, stamp, pair) in enumerate(entries):
        if primary or pair[0] not in canonical:
            yield n, stamp, pair


def native_messages(root, t):
    if t.get("history"):
        with connect(database(root, "thread_history")) as db:
            found = False
            for n, kind, stamp, raw in db.execute(
                """SELECT rollout_ordinal,item_type,created_at_ms,item_json FROM thread_items
                WHERE thread_id=? AND item_type IN ('userMessage','agentMessage') ORDER BY rollout_ordinal""",
                (t["id"],),
            ):
                item = json.loads(raw)
                item["type"] = kind
                pair = visible(item)
                if pair:
                    found = True
                    yield n, stamp, pair
            if found:
                return
    if t["rollout"]:
        yield from log_messages(Path(t["rollout"]))
    elif not t.get("history"):
        raise RuntimeError("history_unavailable")


class AppServer:
    """Explicit opt-in only. The protocol allowlist excludes all thread mutations."""

    def __init__(self, root):
        self.proc = subprocess.Popen(
            ["codex", "app-server", "--listen", "stdio://"],
            cwd=root,
            env=dict(os.environ, CODEX_HOME=str(root)),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
        )
        self.serial = 0
        self.timeout = threading.Timer(150, self.proc.kill)
        self.timeout.daemon = True
        self.timeout.start()

    def send(self, data):
        self.proc.stdin.write(json.dumps(data) + "\n")
        self.proc.stdin.flush()

    def call(self, method, params):
        if method not in (
            "initialize",
            "thread/list",
            "thread/turns/list",
            "thread/items/list",
        ):
            raise ValueError("read_only")
        self.serial += 1
        self.send({"id": self.serial, "method": method, "params": params})
        for line in self.proc.stdout:
            reply = json.loads(line)
            if reply.get("id") == self.serial:
                if "error" in reply:
                    raise RuntimeError(
                        "unsupported_app_server_" + method.replace("/", "_")
                    )
                return reply["result"]
        raise RuntimeError("app_server_closed")

    def pages(self, method, **params):
        seen = set()
        while True:
            page = self.call(method, dict(params, limit=100))
            yield from page["data"]
            cursor = page.get("nextCursor")
            if not cursor:
                return
            if cursor in seen:
                raise RuntimeError("repeated_cursor")
            seen.add(cursor)
            params["cursor"] = cursor

    def inventory(self):
        self.call(
            "initialize",
            {
                "clientInfo": {"name": "jarvis_history", "version": "1.02"},
                "capabilities": {"experimentalApi": True},
            },
        )
        self.send({"method": "initialized", "params": {}})
        rows = {}
        for archived in (False, True):
            for meta in self.pages("thread/list", archived=archived):
                uid = meta["id"]
                rows[uid] = thread(uid, dict(meta, archived=archived))
        return rows

    def messages(self, uid):
        turns = {
            t["id"]: ms(t.get("startedAt"))
            for t in self.pages("thread/turns/list", threadId=uid, sortDirection="asc")
        }
        for n, row in enumerate(
            self.pages("thread/items/list", threadId=uid, sortDirection="asc")
        ):
            pair = visible(row.get("item", row))
            if pair:
                yield (
                    n,
                    ms(row.get("createdAt")) or turns.get(row.get("turnId"), 0),
                    pair,
                )

    def close(self):
        self.timeout.cancel()
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
        self.proc.stdout.close()


def run(request):
    root = resolve_root(request.get("codex_dir", request.get("codex_home", "~/.codex")))
    if request.get("resolved_dir") and request["resolved_dir"] != str(root):
        raise ValueError("root_changed")
    # Bind the subscription to this remote account and directory, even if an SSH alias is retargeted.
    host = digest(
        json.dumps(
            [
                os.uname().nodename,
                os.getuid(),
                str(root),
                root.stat().st_dev,
                root.stat().st_ino,
            ]
        )
    )
    if request.get("binding") and request["binding"] != host:
        raise ValueError("host_changed")
    action = request.get("action", "scan")
    if action == "fetch":
        try:
            return read_file(root, request["ref"])
        except OSError:
            raise ValueError("unsafe_reference") from None
    if action not in ("scan", "messages", "sync"):
        raise ValueError("invalid_action")
    server = AppServer(root) if request.get("app_server") is True else None
    try:
        rows = server.inventory() if server else inventory(root)
        selected = {k: t for k, t in rows.items() if not t["subagent"]}
        files = [
            attachment(root, p)
            for p in paths(root, "attachments")
            if p.relative_to(root).parts[1] not in rows
            or p.relative_to(root).parts[1] in selected
        ]
        result = {
            "binding": host,
            "resolved_dir": str(root),
            "threads": list(selected.values()),
            "files": files,
            "messages": [],
            "checked": {},
            "unavailable": 0,
        }
        if action == "scan":
            return result
        if action == "messages":
            uid = request.get("thread_id", request.get("id"))
            selected = {uid: selected[uid]}
        for uid, t in selected.items():
            if not server and not t.get("history") and not t["rollout"]:
                if action == "messages":
                    raise RuntimeError("history_unavailable")
                # A dangling registry entry must never suppress unrelated, readable threads.
                result["unavailable"] += 1
                continue
            prior = request.get("known", {}).get(uid, {})
            if (
                not t.get("history")
                and not server
                and t["rollout"]
                and prior.get("mtime_ns") == t.get("mtime_ns")
                and prior.get("bytes") == t["bytes"]
                and prior.get("updated") == t["updated"]
                and t["updated"] < request.get("since_ms", 0)
            ):
                continue
            source = server.messages(uid) if server else native_messages(root, t)
            checked = result["checked"][uid] = []
            for n, stamp, (role, text) in source:
                checked.append(n)
                h = digest(json.dumps([role, stamp, text], ensure_ascii=False))
                if (
                    n > request.get("after", -1)
                    and prior.get("hashes", {}).get(str(n)) != h
                ):
                    result["messages"].append(
                        {
                            "thread_id": uid,
                            "ordinal": n,
                            "role": role,
                            "at_ms": stamp,
                            "text": text,
                            "content_hash": h,
                        }
                    )
        return result
    finally:
        if server:
            server.close()
