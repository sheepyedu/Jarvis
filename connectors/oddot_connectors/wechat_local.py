"""Bridge the user's installed read-only WeChat reader over local CLI and MCP stdio."""

import fcntl
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def _default_reader() -> Path:
    env_bin = os.environ.get("ODDOT_WECHAT_READER")
    if env_bin:
        return Path(env_bin).expanduser()
    home = Path.home()
    for cand in (
        home / ".local/share/oddot-wechat-bridge/venv/bin/local-wx-core",
        home / ".local/bin/local-wx-core",
        home / ".local/bin/wechat-mcp",
    ):
        if cand.exists():
            return cand
    return home / ".local/bin/local-wx-core"


STATE = Path.home() / "Library/Application Support/Oddot/wechat"
READER = _default_reader()
ACTIONS = ("status", "sync", "search", "resolve", "recent")
TOOLS = {"health", "stats", "search_all", "resolve_session", "messages"}


class ReaderError(Exception):
    """Only constants defined here may reach the UI."""


def _check_reader():
    try:
        info = READER.stat()
    except FileNotFoundError:
        raise ReaderError("not_installed") from None
    if (
        not stat.S_ISREG(info.st_mode)
        or info.st_uid not in (0, os.getuid())
        or info.st_mode & 0o022
        or not os.access(READER, os.X_OK)
    ):
        raise ReaderError("unsafe_reader")


def _failure(output: bytes, fallback="unavailable"):
    lower = output.lower()
    if b"operation not permitted" in lower or b"permission denied" in lower:
        return ReaderError("permission_denied")
    if any(k in lower for k in (b"hmac mismatch", b"missing key", b"no key for")):
        return ReaderError("stale_credentials")
    return ReaderError(fallback)


def _run(args, deadline, data=b""):
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise ReaderError("timeout")
    try:
        return subprocess.run(
            [str(READER), *args],
            cwd=Path.home(),
            check=False,
            env={
                "HOME": str(Path.home()),
                "PATH": "/usr/bin:/bin",
                "LC_ALL": "en_US.UTF-8",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
            input=data,
            capture_output=True,
            timeout=remaining,
            umask=0o077,
        )
    except subprocess.TimeoutExpired:
        raise ReaderError("timeout") from None
    except OSError:
        raise ReaderError("unavailable") from None


def _rpc(name, deadline, **arguments):
    # Never pass a caller-provided tool name, executable, environment or transport.
    if name not in TOOLS:
        raise ReaderError("unsafe_reader")
    frames = [
        {
            "id": 1,
            "method": "initialize",
            "params": {
                "protocolVersion": "2025-06-18",
                "capabilities": {},
                "clientInfo": {"name": "oddot-wechat", "version": "1"},
            },
        },
        {"method": "notifications/initialized", "params": {}},
        {
            "id": 2,
            "method": "tools/call",
            "params": {"name": "wechat_core_" + name, "arguments": arguments},
        },
    ]
    data = "".join(json.dumps({"jsonrpc": "2.0", **msg}) + "\n" for msg in frames)
    proc = _run(["mcp", "--transport", "stdio", "--core-only"], deadline, data.encode())
    if proc.returncode:
        raise _failure(proc.stderr)
    for line in proc.stdout.splitlines():
        reply = json.loads(line)
        if reply.get("id") != 2:
            continue
        result = reply.get("result", {})
        if result.get("isError") or "error" in reply:
            raise _failure(line)
        payload = result.get("structuredContent")
        if payload is None:
            payload = json.loads(result["content"][0]["text"])
        if payload.get("error"):
            raise _failure(line)
        if payload.get("schema") == "wechat.core.v1":
            return payload
    raise ReaderError("invalid_response")


def _health(deadline):
    result = _rpc("health", deadline)
    if result.get("send_scope") != "disabled" or result.get("demo_mode"):
        raise ReaderError("unsafe_reader")
    if result.get("status") != "ok" or result.get("db_available") is not True:
        raise ReaderError("unavailable")


def _sync_failure(output):
    failure = _failure(output, "sync_failed")
    if str(failure) == "sync_failed" and __name__ == "__main__":
        # A denied directory scan can look like zero databases in 0.7.0.
        # Check the directory handle only. Never list accounts, files or contents.
        directory = (
            Path.home()
            / "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files"
        )
        try:
            fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            os.close(fd)
        except PermissionError:
            return ReaderError("permission_denied")
        except OSError:
            pass
    return failure


def _sync(deadline):
    # The generic history tool can report "synced" even after a refresh exception.
    # Use the reader's core-only CLI and require its aggregate success report.
    with tempfile.TemporaryDirectory(dir=STATE) as directory:
        report = Path(directory) / "counts"
        proc = _run(["sync", "--core-only", "--status-file", str(report)], deadline)
        if proc.returncode or not report.is_file():
            raise _sync_failure(proc.stderr + proc.stdout)
        text = report.read_text()
        counts = dict(
            re.findall(
                r"(?m)^  (Total|Synced|Up-to-date|Skipped|Failed): +(\d+)$", text
            )
        )
        if (
            " ok (CLI exit 0)" not in text
            or counts.get("Failed") != "0"
            or counts.get("Skipped") != "0"
            or int(counts["Total"]) == 0
            or int(counts["Synced"]) + int(counts["Up-to-date"]) != int(counts["Total"])
        ):
            raise _sync_failure(proc.stderr + proc.stdout + text.encode())
    stats = _rpc("stats", deadline, refresh=False)
    if any(
        type(stats.get(k)) is not int or stats[k] < 0 for k in ("chats", "messages")
    ):
        raise ReaderError("invalid_response")
    return {
        "ok": True,
        "last_ok": int(time.time()),
        "sessions": stats["chats"],
        "messages": stats["messages"],
    }


def _snapshot():
    try:
        saved = json.loads((STATE / "status.json").read_bytes())
    except (ValueError, FileNotFoundError):
        return {}
    return {
        k: saved[k]
        for k in ("last_ok", "sessions", "messages")
        if isinstance(saved, dict) and type(saved.get(k)) is int and saved[k] >= 0
    }


def _save(status):
    with tempfile.TemporaryDirectory(dir=STATE) as directory:
        path = Path(directory) / "status"
        path.write_text(json.dumps(status) + "\n")
        path.chmod(0o600)
        path.replace(STATE / "status.json")


def _clean(value, length):
    if not isinstance(value, str):
        return ""
    value = re.sub(
        r"(?i)[0-9a-f]{64,}|(?:wxid_|gh_)[a-z0-9_\-]+|[a-z0-9_\-]+@chatroom", "…", value
    )
    return " ".join(
        re.sub(r"[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]", " ", value).split()
    )[:length]


def _label(value, raw):
    if value == raw:
        return ""
    return _clean(value, 64)


def _rows(items, limit, chat=""):
    rows = []
    for msg in items[:limit]:
        # Text only. No inferred identity from a display name, status or group.
        ts = msg.get("create_time")
        if msg.get("type") != 1 or msg.get("recalled") or msg.get("is_recalled"):
            continue
        if type(ts) is not int or not 0 < ts < 10**10:
            raise ReaderError("invalid_response")
        body = _clean(msg.get("snippet") or msg.get("content"), 240)
        if body:
            rows.append(
                {
                    "time": ts,
                    "body": body,
                    "chat": chat or _label(msg.get("chat_name"), msg.get("session")),
                    "sender": _label(msg.get("sender"), msg.get("sender_wxid")),
                    "mine": msg.get("mine") if type(msg.get("mine")) is bool else None,
                }
            )
    return {"ok": True, "rows": rows}


def _import_scope():
    """Apply the desktop selection to CLI lookups as well as local searches."""
    path = STATE / "import-scope.json"
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(info.st_mode) or info.st_size > 4 * 1024 * 1024:
        raise ReaderError("storage_error")
    try:
        data = json.loads(path.read_bytes())
    except ValueError:
        raise ReaderError("storage_error") from None
    if (
        not isinstance(data, dict)
        or data.get("mode") not in ("all", "allow", "deny")
        or type(data.get("direct")) is not bool
        or type(data.get("group")) is not bool
        or not isinstance(data.get("peers"), list)
        or not all(isinstance(peer, str) and peer for peer in data["peers"])
    ):
        raise ReaderError("storage_error")
    if data["mode"] == "all" and data["direct"] and data["group"]:
        return None
    data["peers"] = set(data["peers"])
    return data


def _included(scope, session, group=False):
    if scope is None:
        return True
    if not isinstance(session, str) or not session:
        return False
    if not scope["group" if group or session.endswith("@chatroom") else "direct"]:
        return False
    return scope["mode"] == "all" or (session in scope["peers"]) == (
        scope["mode"] == "allow"
    )


def _query(action, query, limit, choice, deadline):
    scope = _import_scope()
    result = _scoped_query(action, query, limit, choice, deadline, scope)
    if _import_scope() != scope:
        raise ReaderError("unavailable")
    return result


def _scoped_query(action, query, limit, choice, deadline, scope):
    filters = {"refresh": False, "type_": 1, "compact": True, "limit": limit}
    if action == "search":
        result = _rpc(
            "search_all",
            deadline,
            query=query,
            include_index=False,
            semantic=False,
            **filters,
        )
        rows = [
            m for m in result["results"]
            if _included(scope, m.get("session"), m.get("is_group") is True)
        ]
        return _rows(rows, limit)
    result = _rpc("resolve_session", deadline, query=query, refresh=False, limit=10)
    candidates = []
    sessions = {}
    for person in result["candidates"][:10]:
        session = person.get("username") or person.get("session")
        if not isinstance(session, str) or not session:
            raise ReaderError("invalid_response")
        if not _included(scope, session, person.get("is_group") is True):
            continue
        token = hashlib.sha256((query + "\0" + session).encode()).hexdigest()[:16]
        sessions[token] = session
        ts = person.get("last_timestamp")
        candidates.append(
            {
                "choice": token,
                "name": _label(person.get("display_name"), session),
                "time": ts if type(ts) is int else None,
                "group": person.get("is_group") is True,
            }
        )
    ambiguous = result.get("ambiguous") is not False or len(candidates) > 1
    if (
        choice is None
        and not ambiguous
        and candidates
        and result.get("session") == next(iter(sessions.values()))
    ):
        choice = candidates[0]["choice"]
    matches = [c for c in candidates if c["choice"] == choice]
    if action == "resolve" or len(matches) != 1 or result.get("found") is not True:
        return {
            "ok": True,
            "found": bool(candidates),
            "ambiguous": ambiguous,
            "candidates": candidates,
        }
    result = _rpc(
        "messages",
        deadline,
        session=sessions[choice],
        latest=True,
        include_recalls=False,
        max_chars=240,
        **filters,
    )
    if result.get("session") != sessions[choice]:
        raise ReaderError("invalid_response")
    return _rows(result["messages"], limit, chat=matches[0]["name"])


def _perform(action, query, limit, choice, *, cached=False):
    deadline = time.monotonic() + 60
    if action not in ACTIONS:
        raise ReaderError("invalid_query")
    if action in ("search", "recent", "resolve") and (
        not 1 <= len(query) <= 120
        or re.search(r"[\x00-\x1f\x7f-\x9f\u2028\u2029]", query)
        or not 1 <= limit <= 20
    ):
        raise ReaderError("invalid_query")
    if cached:
        if action != "search" or not _snapshot().get("last_ok"):
            raise ReaderError("unavailable")
        _check_reader()
        _health(deadline)
        return _query("search", query, limit, None, deadline)
    if action == "status":
        _check_reader()
        _health(deadline)
        return {"ok": True, "send_scope": "disabled", **_snapshot()}
    STATE.mkdir(mode=0o700, parents=True, exist_ok=True)
    if STATE.is_symlink():
        raise ReaderError("storage_error")
    descriptor = os.open(
        STATE / ".sync.lock", os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600
    )
    with os.fdopen(descriptor, "wb") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ReaderError("busy") from None
        previous = _snapshot()
        try:
            _check_reader()
            _health(deadline)
            status = _sync(deadline)
        except ReaderError as exc:
            _save({"ok": False, "error": str(exc), **previous})
            raise
        except (ValueError, TypeError, KeyError, IndexError, AttributeError):
            _save({"ok": False, "error": "invalid_response", **previous})
            raise ReaderError("invalid_response") from None
        _save(status)
        if action == "sync":
            return status
        return _query(action, query, limit, choice, deadline)


def run(args):
    try:
        query = (
            sys.stdin.read(512)
            if getattr(args, "stdin", False)
            else getattr(args, "query", "")
        )
        if len(query) >= 512:
            raise ReaderError("invalid_query")
        result = _perform(
            args.action,
            query.strip(),
            getattr(args, "limit", 10),
            getattr(args, "choice", None),
            cached=getattr(args, "cached", False),
        )
    except ReaderError as exc:
        result = {"ok": False, "error": str(exc)}
    except OSError:
        result = {"ok": False, "error": "storage_error"}
    except (ValueError, TypeError, KeyError, IndexError, AttributeError):
        result = {"ok": False, "error": "invalid_response"}
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    # Signed app resource. A deliberately smaller interface than oddot-connect.
    import argparse

    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("action", choices=["sync", "search", "status"])
    parser.add_argument("--cached", action="store_true")
    options = parser.parse_args()
    options.stdin = options.action == "search"
    raise SystemExit(run(options))
