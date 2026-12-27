"""Loopback runtime. Session owners outlive both SSH and daemon upgrades."""

import argparse
import base64
import fcntl
import getpass
import hmac
import http.server
import json
import mimetypes
import os
import platform
import pty
import re
import secrets
import select
import shutil
import signal
import sqlite3
import stat
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import uuid
from contextlib import closing, contextmanager
from pathlib import Path
from urllib.parse import parse_qsl, urlsplit

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import peer_mcp

try:
    import codex_reader
except ModuleNotFoundError:
    # Source checkout. Deployed releases have their own verified reader.
    sys.path.insert(
        0, str(HERE.parent.parent.parent / "connectors/jarvis_connectors/codex_remote")
    )
    import reader as codex_reader

RING = 2 * 1024 * 1024
CHUNK = 384 * 1024
INLINE_EVENT = 96 * 1024
EVENT_HEAD = 16 * 1024
MAX_EVENT = 8 * 1024 * 1024
UPLOAD_ROOT = Path(tempfile.gettempdir()) / f"jarvis-remote-uploads-{os.getuid()}"
SCHEMA = """
PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS sessions(
 session_id TEXT PRIMARY KEY, operation_id TEXT UNIQUE NOT NULL, kind TEXT, agent TEXT,
 cwd TEXT, pid INTEGER, started_at REAL, heartbeat REAL, exit_code INTEGER, failure TEXT);
CREATE TABLE IF NOT EXISTS events(
 session_id TEXT,seq INTEGER, payload BLOB,PRIMARY KEY(session_id,seq));
CREATE TABLE IF NOT EXISTS inbox(
 id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, action TEXT, payload BLOB);
CREATE INDEX IF NOT EXISTS inbox_session ON inbox(session_id,id);
"""
COMMANDS = {
    "codex": ["codex", "app-server", "--listen", "stdio://"],
    "claude": [
        "claude",
        "--print",
        "--verbose",
        "--output-format",
        "stream-json",
        "--input-format",
        "stream-json",
    ],
    "agy": ["agy", "acp", "--stdio"],
}
PLANS = {
    "codex": ["npm", "install", "-g", "@openai/codex"],
    "claude": ["npm", "install", "-g", "@anthropic-ai/claude-code"],
    "agy": [
        "/bin/bash",
        "-o",
        "pipefail",
        "-c",
        "curl -fsSL https://antigravity.google/cli/install.sh | /bin/bash",
    ],
}


def db_open(state):
    db = sqlite3.connect(state / "sessions.sqlite3", timeout=10)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA secure_delete=ON")
    return closing(db)


def environment():
    env = {
        k: v
        for k, v in os.environ.items()
        if not k.upper().startswith(("JARVIS", "ORCA_", "SSH_", "PYTHON"))
    }
    env["PATH"] = os.pathsep.join(
        [
            env.get("PATH", os.defpath),
            str(Path.home() / ".local/bin"),
            "/opt/homebrew/bin",
            "/usr/local/bin",
            str(Path.home() / ".bun/bin"),
        ]
    )
    return env


def check_input(obj):
    if isinstance(obj, dict):
        for k, v in obj.items():
            key = re.sub("[^a-z]", "", k.lower())
            if key == "config" or any(
                s in key
                for s in ("memory", "mcp", "jarvishome", "dynamictools", "credential")
            ):
                raise ValueError("forbidden_capability")
            check_input(v)
    elif isinstance(obj, list):
        for v in obj:
            check_input(v)
    elif isinstance(obj, str) and re.search(
        r"(?i)(?:/Library/Application Support/Jarvis(?:/|$)|jarvis[_-]memory|memory_search|memory://)",
        obj,
    ):
        raise ValueError("forbidden_memory")


def directory(value):
    p = Path(value).expanduser().resolve(strict=True)
    check_input(str(p))
    if not p.is_dir():
        raise ValueError("invalid_directory")
    return p


def probe_command(argv, cwd=None):
    try:
        r = subprocess.run(
            argv,
            cwd=cwd,
            env=environment(),
            stdin=subprocess.DEVNULL,
            check=False,
            capture_output=True,
            timeout=5,
        )
        return r.returncode, r.stdout.decode(errors="replace").strip()[:500]
    except (OSError, subprocess.TimeoutExpired):
        return None, ""


def doctor():
    agents = {}
    for name, login in (
        ("codex", ["login", "status"]),
        ("claude", ["auth", "status"]),
        ("agy", ["auth", "status"]),
    ):
        path = shutil.which(name, path=environment()["PATH"])
        info = agents[name] = {"path": path, "version": None, "login": "unverifiable"}
        if path:
            info["version"] = probe_command([path, "--version"])[1].split("\n")[0]
            if name == "agy":
                # Unsupported subcommands in some agy builds start an interactive prompt.
                # Only invoke a read-only status command advertised by this binary.
                if not re.search(r"(?m)^\s*auth\b", probe_command([path, "--help"])[1]):
                    continue
                if not re.search(
                    r"(?m)^\s*status\b", probe_command([path, "auth", "--help"])[1]
                ):
                    continue
            rc, out = probe_command([path] + login)
            if rc == 0:
                info["login"] = "ready"
                if name == "claude":
                    try:
                        if json.loads(out).get("loggedIn") is False:
                            info["login"] = "not_logged_in"
                    except (ValueError, AttributeError):
                        info["login"] = "unverifiable"
            elif rc == 1 and name in ("codex", "claude"):
                info["login"] = "not_logged_in"
        else:
            info["install_plan"] = PLANS[name]
    return {
        "os": platform.system(),
        "arch": platform.machine(),
        "python": platform.python_version(),
        "home": str(Path.home()),
        "codex_home": os.getenv("CODEX_HOME", str(Path.home() / ".codex")),
        "agents": agents,
    }


def browse(value):
    path = directory(value)
    entries = []
    for child in sorted(path.iterdir(), key=lambda p: p.name):
        if child.is_symlink():
            kind = "symlink"
        else:
            kind = "directory" if child.is_dir() else "file"
        entries.append({"name": child.name, "kind": kind})

    def git(*args):
        rc, out = probe_command(
            ["git", "--no-optional-locks", "rev-parse", *args], path
        )
        return out if rc == 0 else None

    return {
        "path": str(path),
        "entries": entries,
        "git_root": git("--show-toplevel"),
        "branch": git("--abbrev-ref", "HEAD"),
        "head": git("HEAD"),
    }


def clean_string(value, limit):
    return (
        isinstance(value, str)
        and 1 <= len(value) <= limit
        and not re.search(r"[\x00-\x1f\x7f-\x9f]", value)
    )


def safe_regular_file(path_str):
    if not clean_string(path_str, 4096):
        raise ValueError("invalid_path")
    resolved = Path(path_str).expanduser().resolve(strict=True)
    check_input(str(resolved))
    st = resolved.stat()
    if not stat.S_ISREG(st.st_mode):
        raise ValueError("not_regular")
    # Compare directory identities too, including alternate case on macOS.
    parents = {(s.st_dev, s.st_ino) for s in (p.stat() for p in resolved.parents)}
    for name in (
        ".jarvis-remote",
        ".ssh",
        ".aws",
        ".gnupg",
        "Library/Application Support/Jarvis",
    ):
        forbidden = Path.home() / name
        try:
            info = forbidden.stat()
        except FileNotFoundError:
            continue
        if (info.st_dev, info.st_ino) in parents or resolved == forbidden.resolve():
            raise ValueError("forbidden_path")
    return resolved, st


def file_kind(path, mime):
    family = mime.partition("/")[0]
    suffix = path.suffix.lower()
    if family in ("image", "audio", "video"):
        return family
    if mime == "application/pdf":
        return "pdf"
    if suffix in {
        ".doc",
        ".docx",
        ".xls",
        ".xlsx",
        ".ppt",
        ".pptx",
        ".odt",
        ".ods",
        ".odp",
        ".pages",
        ".numbers",
        ".key",
        ".rtf",
    }:
        return "office"
    if family == "text" or suffix in {
        ".json",
        ".jsonl",
        ".xml",
        ".js",
        ".ts",
        ".swift",
        ".md",
        ".log",
        ".yaml",
        ".yml",
        ".toml",
        ".sh",
        ".py",
    }:
        return "text"
    return "binary"


def read_file(action, data):
    fields = {"path"} if action == "stat" else {"path", "offset", "length"}
    if set(data) != fields:
        raise ValueError("invalid_fields")
    path, st = safe_regular_file(data["path"])
    if action == "stat":
        mime = mimetypes.guess_type(str(path))[0] or "application/octet-stream"
        return {
            "path": str(path),
            "size": st.st_size,
            "mtime": st.st_mtime,
            "ctime": st.st_ctime,
            "is_regular": True,
            "mime": mime,
            "kind": file_kind(path, mime),
        }
    offset, length = data["offset"], data["length"]
    if type(offset) is not int or not 0 <= offset <= sys.maxsize:
        raise ValueError("invalid_offset")
    if type(length) is not int or length < 1:
        raise ValueError("invalid_length")
    if length > CHUNK:
        raise ValueError("chunk_too_large")
    # O_NONBLOCK also protects against a FIFO substituted after the stat.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        opened = os.fstat(fd)
        if not stat.S_ISREG(opened.st_mode) or not os.path.samestat(st, opened):
            raise ValueError("file_changed")
        chunk = os.pread(fd, length, offset)
        return {
            "path": str(path),
            "offset": offset,
            "length": len(chunk),
            "size": opened.st_size,
            "mtime": opened.st_mtime,
            "ctime": opened.st_ctime,
            "eof": offset + len(chunk) >= opened.st_size,
            "data_b64": base64.b64encode(chunk).decode("ascii"),
        }
    finally:
        os.close(fd)


@contextmanager
def upload_directory(name, parent=None, create=True):
    if create:
        try:
            os.mkdir(name, 0o700, dir_fd=parent)
        except FileExistsError:
            pass
    fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    try:
        info = os.fstat(fd)
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
            raise ValueError("unsafe_upload_directory")
        if parent is None:
            # Owners can outlive upgrades. Serialize quota checks, writes and
            # cleanup across daemon threads and independent owner processes.
            fcntl.flock(fd, fcntl.LOCK_EX)
        yield fd
    finally:
        os.close(fd)


def upload_chunk(db, data):
    if set(data) != {
        "session_id",
        "upload_id",
        "filename",
        "offset",
        "data_b64",
        "final",
    }:
        raise ValueError("invalid_fields")
    sid, upload_id, filename = data["session_id"], data["upload_id"], data["filename"]
    if not isinstance(sid, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,160}", sid):
        raise ValueError("invalid_session_id")
    if not isinstance(upload_id, str) or not re.fullmatch(
        r"[A-Za-z0-9_-]{1,64}", upload_id
    ):
        raise ValueError("invalid_upload_id")
    if (
        not clean_string(filename, 180)
        or Path(filename).name != filename
        or filename in (".", "..")
        or "\\" in filename
    ):
        raise ValueError("invalid_filename")
    offset = data["offset"]
    if type(offset) is not int or offset < 0:
        raise ValueError("invalid_offset")
    if type(data["final"]) is not bool or not isinstance(data["data_b64"], str):
        raise ValueError("invalid_upload")
    raw = base64.b64decode(data["data_b64"], validate=True)
    if len(raw) > CHUNK:
        raise ValueError("chunk_too_large")
    name = f"{upload_id}-{filename}"
    with upload_directory(UPLOAD_ROOT) as root:
        if get_session(db, "agent", sid)["verdict"] != "live":
            raise ValueError("agent_not_live")
        with upload_directory(sid, root) as folder:
            total = 0
            for entry in os.listdir(folder):
                info = os.stat(entry, dir_fd=folder, follow_symlinks=False)
                if (
                    not stat.S_ISREG(info.st_mode)
                    or info.st_uid != os.getuid()
                    or info.st_nlink != 1
                ):
                    raise ValueError("unsafe_upload_file")
                total += info.st_size
            try:
                current = os.stat(name, dir_fd=folder, follow_symlinks=False).st_size
            except FileNotFoundError:
                current = 0
            if offset != current:
                raise ValueError("offset_mismatch")
            if current + len(raw) > 25 * 1024 * 1024:
                raise ValueError("file_too_large")
            if total + len(raw) > 64 * 1024 * 1024:
                raise ValueError("session_quota_exceeded")
            flags = (
                os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK
            )
            fd = os.open(name, flags, 0o600, dir_fd=folder)
            try:
                info = os.fstat(fd)
                if (
                    not stat.S_ISREG(info.st_mode)
                    or info.st_uid != os.getuid()
                    or info.st_nlink != 1
                    or info.st_size != offset
                    or stat.S_IMODE(info.st_mode) != 0o600
                ):
                    raise ValueError("unsafe_upload_file")
                view = memoryview(raw)
                while view:
                    written = os.write(fd, view)
                    if not written:
                        raise OSError("upload_failed")
                    view = view[written:]
            finally:
                os.close(fd)
    return {
        "path": str(UPLOAD_ROOT / sid / name),
        "size": offset + len(raw),
        "complete": data["final"],
    }


def size(data):
    rows, cols = int(data.get("rows", 24)), int(data.get("cols", 80))
    if not (1 <= rows <= 65535 and 1 <= cols <= 65535):
        raise ValueError("invalid_dimensions")
    return struct.pack("HHHH", rows, cols, 0, 0)


MANAGED_CLAUDE = (Path("/Library/Application Support/ClaudeCode/managed-settings.json")
                  if sys.platform == "darwin" else Path("/etc/claude-code/managed-settings.json"))


def _claude_models(env):
    # Never send the settings file or environment across the tunnel.
    def read(path):
        try:
            if not path.is_file() or path.is_symlink() or path.stat().st_size > 2_000_000:
                return {}
            data = json.loads(path.read_bytes())
            return data if isinstance(data, dict) else {}
        except (OSError, ValueError, RecursionError):
            return {}

    root = Path(env.get("CLAUDE_CONFIG_DIR", ""))
    if not root.is_absolute():
        root = Path.home() / ".claude"
    user = read(root / "settings.json")
    policy = read(MANAGED_CLAUDE)
    picker = policy.get("modelPicker", user.get("modelPicker"))
    picker = picker if isinstance(picker, dict) else {}
    options = picker.get("options")
    rows = []
    for entry in options[:500] if isinstance(options, list) else []:
        if isinstance(entry, dict) and valid_model(entry.get("model")):
            rows.append({key: entry[key][:limit] for key, limit in
                         (("model", 140), ("label", 120), ("description", 400))
                         if isinstance(entry.get(key), str)})
    local = user.get("env") if isinstance(user.get("env"), dict) else {}
    aliases = {}
    for alias in ("opus", "sonnet", "haiku"):
        key = f"ANTHROPIC_DEFAULT_{alias.upper()}_MODEL"
        value = env.get(key) or local.get(key)
        if valid_model(value):
            aliases[alias] = value
    default = env.get("ANTHROPIC_MODEL") or local.get("ANTHROPIC_MODEL") or user.get("model")
    return dict(agent="claude", picker=dict(options=rows, replaceBuiltInOptions=picker.get("replaceBuiltInOptions") is True),
                aliases=aliases, ids=[default] if valid_model(default) else [])


def valid_model(value):
    return isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_./:+-]{0,139}", value) is not None


def agent_models(data):
    if (set(data) != {"agent", "cwd"} or data["agent"] not in COMMANDS
            or not isinstance(data["cwd"], str)
            or not (data["cwd"] == "~" or data["cwd"].startswith(("/", "~/")))):
        raise ValueError("invalid_model_query")
    agent, cwd, env = data["agent"], directory(data["cwd"]), environment()
    # A menu query cannot choose executable names, flags, or search the workspace for a binary.
    search = os.pathsep.join(p for p in env["PATH"].split(os.pathsep) if os.path.isabs(p))
    binary = shutil.which(agent, path=search)
    if not binary:
        raise ValueError("agent_not_installed")
    if agent == "claude":
        return _claude_models(env)
    env["PATH"] = search
    args = ["models"] if agent == "agy" else COMMANDS["codex"][1:]
    child = subprocess.Popen([binary, *args], cwd=cwd, env=env, stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0, start_new_session=True)
    deadline = time.monotonic() + 12
    remaining = 2_000_000
    pending = bytearray()

    def receive():
        nonlocal remaining
        wait = deadline - time.monotonic()
        if wait <= 0 or not select.select([child.stdout], [], [], wait)[0]:
            raise ValueError("model_query_timeout")
        chunk = os.read(child.stdout.fileno(), 65536)
        remaining -= len(chunk)
        if remaining < 0:
            raise ValueError("model_query_too_large")
        pending.extend(chunk)
        return bool(chunk)

    def rpc(method, params, seq=None):
        packet = dict(method=method, params=params)
        if seq is not None:
            packet["id"] = seq
        child.stdin.write(json.dumps(packet).encode() + b"\n")
        while seq is not None:
            while b"\n" not in pending:
                if not receive():
                    raise ValueError("model_query_failed")
            line, _, rest = pending.partition(b"\n")
            pending[:] = rest
            response = json.loads(line)
            if response.get("id") == seq:
                if not isinstance(response.get("result"), dict):
                    raise ValueError("model_query_failed")
                return response["result"]

    try:
        if agent == "agy":
            child.stdin.close()
            while receive():
                pass
            try:
                if child.wait(timeout=max(0, deadline - time.monotonic())) != 0:
                    raise ValueError("model_query_failed")
            except subprocess.TimeoutExpired:
                raise ValueError("model_query_timeout") from None
            models = []
            for line in pending.decode("utf-8", "replace").splitlines():
                model, sep, label = line.partition("\t")
                if sep and valid_model(model):
                    models.append(model + "\t" + label[:200])
                if len(models) >= 500:
                    break
            return dict(agent=agent, models="\n".join(models))
        rpc("initialize", {"clientInfo": {"name": "jarvis_mac", "title": "Jarvis", "version": "1"},
                           "capabilities": {"experimentalApi": True}}, 1)
        rpc("initialized", {})
        models, params, seen = [], {"limit": 100}, set()
        for seq in range(2, 7):
            page = rpc("model/list", params, seq)
            for row in page.get("data", []):
                if isinstance(row, dict) and valid_model(row.get("model")) and not row.get("hidden"):
                    models.append({k: row[k] for k in ("model", "displayName", "supportedReasoningEfforts",
                        "defaultReasoningEffort", "serviceTiers", "inputModalities") if k in row})
                    if len(models) == 500:
                        break
            cursor = page.get("nextCursor")
            if not cursor or cursor in seen or len(models) == 500:
                break
            if not isinstance(cursor, str) or len(cursor) > 4096:
                raise ValueError("invalid_cursor")
            seen.add(cursor)
            params["cursor"] = cursor
        return dict(agent=agent, models=models)
    finally:
        child.stdin.close()
        child.stdout.close()
        try:
            child.wait(timeout=0.4)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        child.wait()


def agent_command(name, peer, model=None, effort=None):
    cmd = COMMANDS[name].copy()
    env = environment()
    if model is not None:
        if name != "claude" or not valid_model(model):
            raise ValueError("invalid_model")
        cmd += ["--model", model]
    if effort is not None:
        if name != "claude" or effort not in ("low", "medium", "high", "xhigh", "max"):
            raise ValueError("invalid_effort")
        cmd += ["--effort", effort]
    if peer is not None:
        if set(peer) != {"bridge_url", "token", "group_id", "jarvis_session_id"}:
            raise ValueError("invalid_peer")
        env.update(
            zip(
                peer_mcp.ENV_KEYS,
                [
                    peer[k]
                    for k in ("bridge_url", "token", "group_id", "jarvis_session_id")
                ],
            )
        )
        peer_mcp.scope(env)
        args = ["-I", "-B", str(HERE / "peer_mcp.py")]
        if name == "codex":
            for key, value in (
                ("command", sys.executable),
                ("args", args),
                ("env_vars", list(peer_mcp.ENV_KEYS)),
            ):
                cmd += [
                    "-c",
                    "mcp_servers.jarvis_peer." + key + "=" + json.dumps(value),
                ]
        elif name == "claude":
            spec = {"command": sys.executable, "args": args}
            cmd += [
                "--strict-mcp-config",
                "--mcp-config",
                json.dumps({"mcpServers": {"jarvis_peer": spec}}),
            ]
    return cmd, env


def launch_child(config):
    cwd = config["cwd"]
    if config["kind"] == "agent":
        cmd, env = agent_command(config["agent"], config.get("peer"), config.get("model"), config.get("effort"))
        proc = subprocess.Popen(
            cmd,
            cwd=cwd,
            env=env,
            start_new_session=True,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            bufsize=0,
        )
        return proc, proc.stdout.fileno(), proc.stdin.fileno()
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, size(config))
        env = environment()
        env["TERM"] = "xterm-256color"
        # Acquire the controlling tty after setsid, without preexec_fn in the HTTP server.
        shell = env.get("SHELL") or "/bin/sh"
        wrapper = "import os,sys,fcntl,termios;fcntl.ioctl(0,termios.TIOCSCTTY,0);os.execv(sys.argv[1],[sys.argv[1],'-i'])"
        proc = subprocess.Popen(
            [sys.executable, "-I", "-B", "-c", wrapper, shell],
            cwd=cwd,
            env=env,
            start_new_session=True,
            stdin=slave,
            stdout=slave,
            stderr=slave,
        )
    except BaseException:
        os.close(master)
        raise
    finally:
        os.close(slave)
    return proc, master, master


def owner(state, sid):
    try:
        run_owner(state, sid)
    finally:
        if re.fullmatch(r"[A-Za-z0-9_-]{1,160}", sid):
            try:
                with upload_directory(UPLOAD_ROOT, create=False):
                    shutil.rmtree(UPLOAD_ROOT / sid, ignore_errors=True)
            except (OSError, ValueError):
                pass


def run_owner(state, sid):
    config = json.load(sys.stdin)
    with db_open(state) as db:
        try:
            proc, readfd, writefd = launch_child(config)
        except (OSError, ValueError, subprocess.SubprocessError) as exc:
            with db:
                db.execute(
                    "UPDATE sessions SET failure=? WHERE session_id=?",
                    (type(exc).__name__, sid),
                )
            return
        with db:
            db.execute(
                "UPDATE sessions SET pid=?,heartbeat=? WHERE session_id=?",
                (proc.pid, time.time(), sid),
            )
        is_pty = config["kind"] == "pty"
        seq = 0
        pending = b""
        outgoing = b""
        heartbeat = 0
        stopping = None
        os.set_blocking(readfd, False)
        os.set_blocking(writefd, False)
        while True:
            now = time.monotonic()
            if now - heartbeat > 1:
                with db:
                    db.execute(
                        "UPDATE sessions SET heartbeat=? WHERE session_id=?",
                        (time.time(), sid),
                    )
                heartbeat = now
            cmd = db.execute(
                "SELECT * FROM inbox WHERE session_id=? ORDER BY id LIMIT 1", (sid,)
            ).fetchone()
            if cmd:
                with db:
                    db.execute("DELETE FROM inbox WHERE id=?", (cmd["id"],))
                try:
                    if cmd["action"] == "stop":
                        os.killpg(proc.pid, signal.SIGTERM)
                        stopping = now + 2
                    elif cmd["action"] == "resize":
                        fcntl.ioctl(readfd, termios.TIOCSWINSZ, cmd["payload"])
                    else:
                        raw = cmd["payload"]
                        if config.get("agent") == "agy":
                            packet = json.loads(raw)
                            if packet.get("method") in (
                                "session/new",
                                "session/load",
                                "session/resume",
                            ):
                                servers = []
                                if config.get("peer"):
                                    servers.append(
                                        {
                                            "name": "jarvis_peer",
                                            "command": sys.executable,
                                            "args": [
                                                "-I",
                                                "-B",
                                                str(HERE / "peer_mcp.py"),
                                            ],
                                            "env": [],
                                        }
                                    )
                                packet.setdefault("params", {})["mcpServers"] = servers
                                raw = json.dumps(packet).encode() + b"\n"
                        outgoing += raw
                except OSError:
                    pass
            if stopping and now >= stopping and proc.poll() is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                stopping = None
            readable, writable, _ = select.select(
                [readfd], [writefd] if outgoing else [], [], 0.05
            )
            if writable:
                try:
                    outgoing = outgoing[os.write(writefd, outgoing) :]
                except BlockingIOError:
                    pass
                except OSError:
                    outgoing = b""
            data = None
            if readable:
                try:
                    data = os.read(readfd, 65536)
                except BlockingIOError:
                    pass
                except OSError:
                    data = b""
            done = proc.poll() is not None and not data
            if data or (done and pending):
                with db:
                    if is_pty:
                        seq += len(data)
                        db.execute("INSERT INTO events VALUES(?,?,?)", (sid, seq, data))
                        db.execute(
                            "DELETE FROM events WHERE session_id=? AND seq<=?",
                            (sid, seq - RING),
                        )
                    else:
                        blocks = (pending + (data or b"")).split(b"\n")
                        pending = b"" if done else blocks.pop()
                        for block in blocks:
                            if block.strip():
                                seq += 1
                                db.execute(
                                    "INSERT INTO events VALUES(?,?,?)",
                                    (sid, seq, block),
                                )
            if done:
                break
            if data == b"":
                time.sleep(0.05)
        with db:
            db.execute(
                "UPDATE sessions SET exit_code=? WHERE session_id=?", (proc.wait(), sid)
            )
            db.execute("DELETE FROM inbox WHERE session_id=?", (sid,))


def status(row):
    if not row:
        return {"verdict": "unverifiable"}
    result = {
        k: row[k]
        for k in (
            "session_id",
            "operation_id",
            "kind",
            "agent",
            "cwd",
            "pid",
            "started_at",
        )
    }
    if row["exit_code"] is not None:
        result.update(verdict="exited", exit_code=row["exit_code"])
    elif row["pid"] and 0 <= time.time() - row["heartbeat"] < 4:
        result["verdict"] = "live"
    else:
        result["verdict"] = "unverifiable"
        if row["failure"]:
            result["failure"] = row["failure"]
    return result


def get_session(db, kind, sid):
    return status(
        db.execute(
            "SELECT * FROM sessions WHERE kind=? AND session_id=?", (kind, sid)
        ).fetchone()
    )


def launch(db, state, kind, data):
    allowed = {"operation_id", "cwd"} | (
        {"agent", "peer", "model", "effort"} if kind == "agent" else {"rows", "cols"}
    )
    if set(data) - allowed:
        raise ValueError("unknown_launch_field")
    op = data.get("operation_id") or (uuid.uuid4().hex if kind == "pty" else None)
    if not isinstance(op, str) or not re.fullmatch("[A-Za-z0-9_.:-]{1,160}", op):
        raise ValueError("operation_id_required")
    with db:
        db.execute("BEGIN IMMEDIATE")
        old = db.execute(
            "SELECT * FROM sessions WHERE operation_id=?", (op,)
        ).fetchone()
        if old:
            if old["kind"] != kind:
                raise ValueError("operation_conflict")
            return status(old)
        config = dict(data, kind=kind, cwd=str(directory(data.get("cwd", "~"))))
        if kind == "agent":
            config.setdefault("agent", "codex")
            agent_command(config["agent"], config.get("peer"), config.get("model"), config.get("effort"))
        else:
            size(config)
        sid = uuid.uuid4().hex
        db.execute(
            "INSERT INTO sessions(session_id,operation_id,kind,agent,cwd,started_at) VALUES(?,?,?,?,?,?)",
            (sid, op, kind, config.get("agent"), config["cwd"], time.time()),
        )
    child = subprocess.Popen(
        [
            sys.executable,
            "-I",
            "-B",
            str(Path(__file__).resolve()),
            "--state",
            str(state),
            "--owner",
            sid,
        ],
        stdin=subprocess.PIPE,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    child.stdin.write(json.dumps(config).encode())
    child.stdin.close()
    threading.Thread(target=child.wait, daemon=True).start()
    for _ in range(150):
        result = get_session(db, kind, sid)
        if result["verdict"] != "unverifiable" or result.get("failure"):
            break
        time.sleep(0.02)
    return result


def server_status(db, identity):
    counts = {"agent": 0, "pty": 0}
    for row in db.execute("SELECT * FROM sessions WHERE exit_code IS NULL"):
        if row["kind"] in counts and status(row)["verdict"] == "live":
            counts[row["kind"]] += 1
    result = {
        k: identity[k]
        for k in ("server_instance_id", "host_id", "version", "pid", "capabilities")
    }
    return dict(
        result,
        verdict="ok",
        live_agents=counts["agent"],
        live_ptys=counts["pty"],
        live_sessions=sum(counts.values()),
    )


def parse_event(raw):
    try:
        return json.loads(raw)
    except (ValueError, RecursionError):
        return {"text": raw.decode(errors="replace")}


def event_by_seq(db, sid, seq):
    if not sid or not 1 <= seq <= sys.maxsize:
        raise ValueError("invalid_event")
    row = db.execute(
        """SELECT length(CAST(payload AS BLOB)),
                  CASE WHEN length(CAST(payload AS BLOB)) <= ? THEN CAST(payload AS BLOB) END
           FROM events WHERE session_id=? AND seq=?""",
        (MAX_EVENT, sid, seq),
    ).fetchone()
    if row is None:
        return None
    length, raw = row
    if length > MAX_EVENT:
        raise ValueError("event_too_large")
    return {
        "session_id": sid,
        "seq": seq,
        "full_bytes": length,
        "event": parse_event(raw),
    }


def turn_marker(event):
    """Return a stable turn id when present, or True for an anonymous start."""
    if not isinstance(event, dict):
        return False
    params = event.get("params")
    params = params if isinstance(params, dict) else {}
    turn = params.get("turn")
    turn_id = params.get("turnId") or event.get("turn_id") or event.get("turnId")
    if isinstance(turn, dict):
        turn_id = turn_id or turn.get("id")
    marker = str(turn_id) if turn_id else True
    method = event.get("method")
    if method in (
        "turn/started",
        "turn/start",
        "session/prompt",
        "codex/event/task_started",
    ):
        return marker
    if method in ("item/started", "item/completed") or "item" in event:
        item = params.get("item", event.get("item"))
        if isinstance(item, dict) and item.get("type") in (
            "userMessage",
            "user_message",
            "turn",
        ):
            return marker
    update = params.get("update")
    if isinstance(update, dict) and update.get("sessionUpdate") in (
        "user_message_chunk",
        "turn_started",
    ):
        return marker
    if event.get("type") in ("event_msg", "response_item", "stream_event"):
        payload = event.get("payload", event.get("event"))
        return turn_marker(payload)
    if event.get("type") in (
        "turn",
        "turn/started",
        "turn.started",
        "turn_start",
        "turn_started",
        "task_started",
        "user_message",
        "userMessage",
    ):
        return marker
    message = event.get("message")
    message = message if isinstance(message, dict) else event
    if event.get("type") == "user" or message.get("role") == "user":
        content = message.get("content")
        if (
            isinstance(content, list)
            and content
            and all(
                isinstance(part, dict) and part.get("type") == "tool_result"
                for part in content
            )
        ):
            return False
        return marker
    return False


def event_page(db, sid, data, result):
    direction = data.get("direction", "after")
    if not sid or direction not in ("after", "older", "hydrate"):
        raise ValueError("invalid_history_request")
    after = int(data.get("after_seq", 0))
    before = int(data["before_seq"]) if "before_seq" in data else None
    if not 0 <= after <= sys.maxsize or (
        before is not None and not 1 <= before <= sys.maxsize
    ):
        raise ValueError("invalid_sequence")
    if direction == "older" and before is None:
        raise ValueError("before_seq_required")
    default = 200 if direction == "after" else 75
    limit = max(
        1, min(500 if direction == "hydrate" else 200, int(data.get("limit", default)))
    )
    budget = max(16384, min(MAX_EVENT, int(data.get("budget_bytes", 1048576))))
    clause, args = {
        "after": ("AND seq>? ORDER BY seq", (after,)),
        "older": ("AND seq<? ORDER BY seq DESC", (before,)),
        "hydrate": ("ORDER BY seq DESC", ()),
    }[direction]
    events = []
    turns = set()
    # Use a single read snapshot and two indexed seeks, even for long journals.
    with db:
        db.execute("BEGIN")
        oldest, latest = db.execute(
            """SELECT coalesce((SELECT min(seq) FROM events WHERE session_id=?),0),
                      coalesce((SELECT max(seq) FROM events WHERE session_id=?),0)""",
            (sid, sid),
        ).fetchone()
        rows = db.execute(
            f"""SELECT seq, length(CAST(payload AS BLOB)),
                       CASE WHEN length(CAST(payload AS BLOB)) > ?
                         THEN substr(CAST(payload AS BLOB),1,?) ELSE CAST(payload AS BLOB) END
                FROM events WHERE session_id=? {clause} LIMIT ?""",
            (
                INLINE_EVENT,
                EVENT_HEAD,
                sid,
                *args,
                500 if direction == "hydrate" else limit,
            ),
        )
        for n, length, raw in rows:
            if length > INLINE_EVENT:
                short = {"truncated": True, "full_bytes": length}
                event = dict(short, head=raw.decode("utf-8", errors="replace"))
                events.append(dict(short, seq=n, event=event))
            else:
                event = parse_event(raw)
                events.append({"seq": n, "event": event})
            if direction == "hydrate":
                marker = turn_marker(event)
                if marker:
                    turns.add(n if marker is True else marker)
                if len(events) >= limit and len(turns) >= 10:
                    break
        if direction == "hydrate" and not turns:
            events = events[:limit]
    if direction != "after":
        events.reverse()
    # With json.dumps' default ", " separator the list brackets plus all
    # separators cost exactly two bytes per row. Avoid a second full-page blob.
    sizes = [len(json.dumps(row).encode()) + 2 for row in events]
    while len(events) > 1 and sum(sizes) > budget:
        half = len(events) // 2
        keep = slice(None, half) if direction == "after" else slice(half, None)
        events, sizes = events[keep], sizes[keep]
    gap = (
        direction == "after"
        and after > 0
        and (
            oldest > after + 1
            or 0 < latest < after
            or bool(events and events[0]["seq"] > after + 1)
        )
    )
    gap = gap or any(
        events[i]["seq"] != events[i - 1]["seq"] + 1 for i in range(1, len(events))
    )
    return dict(
        result,
        events=events,
        oldest_seq=oldest,
        latest_seq=latest,
        has_older=events[0]["seq"] > oldest
        if events
        else direction == "older" and oldest > 0,
        has_more=bool(events and events[-1]["seq"] < latest),
        journal_gap=gap,
    )


def session_request(db, state, kind, action, data):
    if action == "list":
        return {
            "sessions": [
                status(r)
                for r in db.execute(
                    "SELECT * FROM sessions WHERE kind=? ORDER BY started_at", (kind,)
                )
            ]
        }
    if (kind, action) in (("agent", "launch"), ("pty", "start")):
        return launch(db, state, kind, data)
    sid = data["session_id"]
    result = get_session(db, kind, sid)
    if action == "events":
        return event_page(db, sid, data, result)
    if action == "output":
        requested = max(0, int(data.get("offset", 0)))
        end = (
            db.execute(
                "SELECT max(seq) FROM events WHERE session_id=?", (sid,)
            ).fetchone()[0]
            or 0
        )
        start = max(0, end - RING, min(requested, end))
        buf = b"".join(
            raw[max(0, start - (n - len(raw))) :]
            for n, raw in db.execute(
                "SELECT seq,payload FROM events WHERE session_id=? AND seq>? AND seq<=? ORDER BY seq",
                (sid, start, end),
            )
        )
        return dict(
            result,
            offset=start,
            next_offset=end,
            truncated=start != requested,
            data=base64.b64encode(buf).decode(),
        )
    if result["verdict"] != "live":
        return result
    if action == "resize":
        raw = size(data)
    elif action == "input":
        raw = (
            base64.b64decode(data["data"], validate=True)
            if "data" in data
            else data["text"].encode()
        )
    elif action == "send":
        packet = data["message"]
        if not isinstance(packet, dict) or not isinstance(
            packet.get("params", {}), dict
        ):
            raise ValueError("expected_json_packet")
        if set(data) - {"session_id", "message"}:
            raise ValueError("unknown_send_field")
        if result["agent"] == "codex" and packet.get("method") not in (
            None,
            "initialize",
            "initialized",
            "thread/start",
            "thread/resume",
            "thread/read",
            "turn/start",
            "turn/interrupt",
            "turn/steer",
            "model/list",
            "account/read",
        ):
            raise ValueError("unsupported_method")
        raw = json.dumps(packet).encode() + b"\n"
    elif action == "stop":
        raw = b""
    else:
        raise ValueError("invalid_action")
    with db:
        db.execute(
            "INSERT INTO inbox(session_id,action,payload) VALUES(?,?,?)",
            (sid, action, raw),
        )
    return dict(result, queued=True)


GET = {
    "/v1/identity",
    "/v1/status",
    "/v1/doctor",
    "/v1/agent/list",
    "/v1/agent/events",
    "/v1/agent/event",
    "/v1/pty/list",
    "/v1/pty/output",
}
POST = {
    "/v1/fs/list",
    "/v1/fs/stat",
    "/v1/fs/read_chunk",
    "/v1/fs/upload_chunk",
    "/v1/agent/install",
    "/v1/agent/models",
    "/v1/agent/launch",
    "/v1/agent/send",
    "/v1/agent/stop",
    "/v1/pty/start",
    "/v1/pty/input",
    "/v1/pty/resize",
    "/v1/pty/stop",
    "/v1/codex/scan",
    "/v1/codex/messages",
}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def sse(self):
        self.close_connection = True
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Accel-Buffering", "no")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.flush()

    def emit(self, data):
        self.wfile.write(b"data: " + json.dumps(data).encode() + b"\n\n")
        self.wfile.flush()

    def install(self, data):
        name = data["agent"]
        if (
            data.get("confirmed") is not True
            or data.get("plan") != PLANS[name]
            or set(data) != {"confirmed", "plan", "agent"}
        ):
            raise ValueError("plan_confirmation_required")
        with subprocess.Popen(
            PLANS[name],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            start_new_session=True,
            env=environment(),
            text=True,
            errors="replace",
        ) as proc:
            self.sse()
            for line in proc.stdout:
                self.emit({"progress": line.rstrip()})
            self.emit({"exit_code": proc.wait()})

    def stream(self, db, kind, action, data):
        row = session_request(db, self.server.state, kind, action, data)
        self.sse()
        previous = None
        interval = 0.05
        last_write = time.monotonic()
        while True:
            if (
                row.get("events")
                or row.get("data")
                or row.get("journal_gap")
                or row["verdict"] != previous
            ):
                self.emit(row)
                last_write = time.monotonic()
                interval = 0.05
            elif time.monotonic() - last_write >= 10:
                self.wfile.write(b": keepalive\n\n")
                self.wfile.flush()
                last_write = time.monotonic()
            if row.get("journal_gap"):
                break
            if row.get("events"):
                data["after_seq"] = row["events"][-1]["seq"]
            if action == "events":
                data["direction"] = "after"
            if "next_offset" in row:
                data["offset"] = row["next_offset"]
            if row["verdict"] != "live" and not row.get("has_more"):
                break
            previous = row["verdict"]
            if not row.get("has_more"):
                # A read-ready socket here normally means the client disconnected.
                if select.select([self.connection], [], [], interval)[0]:
                    break
                interval = min(0.2, interval * 1.25)
            row = session_request(db, self.server.state, kind, action, data)

    def handle_request(self):
        self.connection.settimeout(30)
        auth = self.headers.get_all("Authorization", [])
        if (
            len(auth) != 1
            or not hmac.compare_digest(
                auth[0].encode(), b"Bearer " + self.server.token.encode()
            )
            or "Origin" in self.headers
        ):
            return self.reply({"error": "unauthorized"}, 401)
        url = urlsplit(self.path)
        path = url.path
        if self.command not in ("GET", "POST") or path not in (
            GET if self.command == "GET" else POST
        ):
            return self.reply({"error": "not_found"}, 404)
        if self.command == "POST":
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 <= length <= 4 * 1024 * 1024:
                raise ValueError("invalid_length")
            data = json.loads(self.rfile.read(length) or b"{}")
        else:
            data = dict(parse_qsl(url.query, keep_blank_values=True))
        if not isinstance(data, dict):
            raise TypeError("invalid_request")
        if path == "/v1/fs/upload_chunk":
            check_input({k: v for k, v in data.items() if k != "data_b64"})
        else:
            check_input(data)
        if path == "/v1/identity":
            return self.reply(self.server.identity)
        if path == "/v1/status":
            with db_open(self.server.state) as db:
                return self.reply(server_status(db, self.server.identity))
        if path == "/v1/doctor":
            return self.reply(doctor())
        if path == "/v1/fs/list":
            return self.reply(browse(data.get("path", "~")))
        if path in ("/v1/fs/stat", "/v1/fs/read_chunk"):
            return self.reply(read_file(path.rsplit("/", 1)[1], data))
        if path == "/v1/agent/install":
            return self.install(data)
        if path == "/v1/agent/models":
            return self.reply(agent_models(data))
        _, _, kind, action = path.split("/")
        if kind == "codex":
            return self.reply(codex_reader.run(dict(data, action=action)))
        with db_open(self.server.state) as db:
            if path == "/v1/fs/upload_chunk":
                return self.reply(upload_chunk(db, data))
            if path == "/v1/agent/event":
                event = event_by_seq(db, data["session_id"], int(data["seq"]))
                if event is None:
                    return self.reply({"error": "not_found"}, 404)
                return self.reply(event)
            if action in ("events", "output") and (
                "text/event-stream" in self.headers.get("Accept", "")
                or data.get("stream") == "1"
            ):
                return self.stream(db, kind, action, data)
            return self.reply(
                session_request(db, self.server.state, kind, action, data)
            )

    def do_GET(self):
        try:
            self.handle_request()
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as exc:  # noqa: BLE001 - prevent private tracebacks in responses
            error = str(exc)
            self.reply(
                {
                    "error": error
                    if re.fullmatch("[a-z_]+", error)
                    else "request_failed"
                },
                400,
            )

    do_POST = do_GET
    do_HEAD = do_PUT = do_DELETE = do_OPTIONS = do_PATCH = do_TRACE = do_CONNECT = (
        do_GET
    )


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("--preflight", action="store_true")
    parser.add_argument(
        "--state", type=Path, default=Path.home() / ".jarvis-remote/state"
    )
    parser.add_argument("--owner")
    parser.add_argument("--ready", type=Path)
    parser.add_argument("--version", default="1.02")
    parser.add_argument("--host-id")
    args = parser.parse_args()
    if args.preflight:
        with closing(sqlite3.connect(":memory:")) as db:
            db.executescript(SCHEMA)
        for fd in pty.openpty():
            os.close(fd)
        return
    state = args.state
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    if args.owner:
        return owner(state, args.owner)
    with db_open(state) as db:
        db.executescript(SCHEMA)
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.state = state
        server.token = secrets.token_urlsafe(32)
        server.identity = {
            "server_instance_id": uuid.uuid4().hex,
            "host_id": args.host_id or uuid.uuid4().hex,
            "version": args.version,
            "user": getpass.getuser(),
            "hostname": platform.node(),
            "os": platform.system(),
            "arch": platform.machine(),
            "pid": os.getpid(),
            "capabilities": [
                "agent",
                "pty",
                "codex",
                "peer",
                "fs",
                "sse",
                "fs.chunk",
                "fs.upload",
                "media.range",
                "agent.history.v1",
                "agent.models.v1",
                "events.sse",
            ],
        }
        ready = args.ready or state / "daemon.json"
        temp = state / ("." + uuid.uuid4().hex)
        temp.write_text(
            json.dumps(
                dict(
                    server.identity,
                    auth_token=server.token,
                    port=server.server_port,
                    started_at=time.time(),
                )
            )
        )
        os.replace(temp, ready)
        server.serve_forever()


if __name__ == "__main__":
    main()
