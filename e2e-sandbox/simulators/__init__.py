"""Loopback-only Jarvis test fabric. No service starts at import time."""

import http.client
import json
import os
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
    if not path.resolve().is_relative_to(root):
        raise ValueError("path escapes sandbox world")
    return path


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
        if len(content) > limit:
            raise ValueError("response too large")
        return response.status, response.headers, content
    finally:
        conn.close()
