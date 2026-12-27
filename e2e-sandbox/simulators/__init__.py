"""Loopback-only Jarvis test fabric. No service starts at import time."""

import http.client
import json
import os
import stat
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[2]
LOOPBACK = "127.0.0.1"


def now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")  # noqa: UP017 - system Python 3.9


def local_path(world, *parts):
    root = Path(world).resolve()
    path = root.joinpath(*parts)
    if not path.is_relative_to(root) or ".." in path.relative_to(root).parts:
        raise ValueError("path escapes sandbox world")
    current = root
    for part in path.relative_to(root).parts:
        current /= part
        if current.is_symlink():
            raise ValueError("sandbox paths may not traverse symlinks")
    return path


def bounded_read(path, limit, *, credential=False):
    """Read one private, locally owned control file without following its final link."""
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as f:
        info = os.fstat(f.fileno())
        if (
            not stat.S_ISREG(info.st_mode)
            or info.st_nlink != 1
            or info.st_uid != os.getuid()
            or info.st_size > limit
            or (credential and info.st_mode & 0o077)
        ):
            raise ValueError("invalid sandbox control file")
        data = f.read(limit + 1)
        if len(data) > limit:
            raise ValueError("sandbox control file too large")
        return data


def strict_json(raw):
    def unique(pairs):
        value = dict(pairs)
        if len(value) != len(pairs):
            raise ValueError("duplicate field")
        return value

    data = json.loads(raw, object_pairs_hook=unique)
    # Reject non-finite numbers and unpaired surrogate code points.
    json.dumps(data, ensure_ascii=False, allow_nan=False).encode("utf-8")
    return data


def private_write(path, data, mode=0o600):
    """Atomically replace manifests, executable shims and immutable fixtures."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data if isinstance(data, bytes) else data.encode())
            os.fchmod(fd, mode)
        os.replace(name, path)
    finally:
        Path(name).unlink(missing_ok=True)


def loopback_port(url):
    parsed = urlsplit(url)
    if (
        parsed.scheme != "http"
        or parsed.hostname != LOOPBACK
        or not parsed.port
        or parsed.netloc != f"{LOOPBACK}:{parsed.port}"
        or parsed.path not in ("", "/")
        or parsed.query
        or parsed.fragment
    ):
        raise ValueError("only http://127.0.0.1:<port> allowed")
    return parsed.port


def local_request(port, token, path, body=None, *, headers=None, timeout=2, limit=4194304):
    """No redirects, environment proxies, hostname resolution or external URLs."""
    conn = http.client.HTTPConnection(LOOPBACK, int(port), timeout=timeout)
    try:
        fields = {"Authorization": "Bearer " + token}
        if body is not None and not isinstance(body, bytes):
            body = json.dumps(body, ensure_ascii=False).encode()
            fields["Content-Type"] = "application/json"
        fields.update(headers or {})
        conn.request("GET" if body is None else "POST", path, body, headers=fields)
        response = conn.getresponse()
        content = response.read(limit + 1)
        if len(content) > limit or response.length:
            raise ValueError("response too large")
        return response.status, response.headers, content
    finally:
        conn.close()
