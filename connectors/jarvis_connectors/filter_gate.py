"""Local-only, pre-publication privacy decisions. Compatible with Apple Python 3.9."""

import hashlib
import http.client
import json
import math
import os
import sqlite3
import stat
from contextlib import closing
from datetime import datetime, timezone
from itertools import islice
from pathlib import Path

from .hooks import FilterPendingError, FilterUnavailableError, after_sync, registry

__all__ = [
    "FilterContractValidator",
    "FilterPendingError",
    "FilterUnavailableError",
    "after_sync",
    "apply_filter",
    "enabled",
    "filter_tuples",
    "root_for",
]

MAX_BYTES = 1 << 20
MAX_RECORDS = 256
BEFORE = "connector.before_store"


def unique_fields(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate field")
    return result


def encode(rows):
    return b"".join(
        (
            json.dumps(
                row,
                ensure_ascii=False,
                sort_keys=True,
                separators=(",", ":"),
                allow_nan=False,
            )
            + "\n"
        ).encode()
        for row in rows
    )


def _hash(data):
    return hashlib.sha256(data).hexdigest()


def _header(value):
    if (
        not isinstance(value, str)
        or not value
        or not value.isascii()
        or not value.isprintable()
    ):
        raise ValueError("invalid header")
    return value


class FilterContractValidator:
    """Use on either side of the boundary. Never trust returned payloads for storage."""

    @staticmethod
    def validate(rows, expected_policy, headers, body):
        batch = _header(headers["X-Batch"])
        keep = headers["X-Keep"]
        if headers["X-Policy"] != expected_policy:
            raise ValueError("wrong policy")
        if not isinstance(keep, str) or len(keep) != len(rows) or set(keep) - set("01"):
            raise ValueError("incomplete decisions")
        if body and not body.endswith(b"\n"):
            raise ValueError("truncated")
        decoded = [
            json.loads(line.decode("utf-8"), object_pairs_hook=unique_fields)
            for line in body.split(b"\n")[:-1]
        ]
        expected = [row for row, bit in zip(rows, keep) if bit == "1"]
        if encode(expected) != encode(decoded):
            raise ValueError("not exact subset")
        return batch, keep


def root_for(home):
    """Homes normally live in <root>/<connector>. Also support standalone test roots."""
    home = Path(home)
    if (home / "filter/config-v1.json").is_file() and not (
        _base(home.parent) / "filter/config-v1.json"
    ).is_file():
        return home
    return home.parent


def _base(root):
    # Secondary logins share the desktop gateway, never each other's decisions.
    if root.parent.name == "Accounts" and root.name.startswith("account-"):
        return root.parent.parent
    return root


def _config(root, source):
    path = _base(root) / "filter/config-v1.json"
    try:
        with os.fdopen(
            os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb"
        ) as f:
            info = os.fstat(f.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_size > 65536:
                raise ValueError
            data = json.loads(
                f.read(65537).decode("utf-8"), object_pairs_hook=unique_fields
            )
        if data["enabled"] is False:
            return None
        if (
            data["enabled"] is not True
            or not isinstance(data["enabled_sources"], list)
            or not all(isinstance(s, str) for s in data["enabled_sources"])
        ):
            raise ValueError
        if source not in data["enabled_sources"]:
            return None
        if data.get("host", "127.0.0.1") != "127.0.0.1":
            raise ValueError
        _header(data["policy_version"])
        return data
    except FileNotFoundError:
        return None
    except (OSError, KeyError, TypeError, ValueError, RecursionError):
        raise FilterUnavailableError() from None


def configured(root, source):
    return _config(Path(root), source) is not None


def enabled(root, source):
    return registry.active(BEFORE) or configured(root, source)


def _submit(folder, cfg, headers, body):
    with os.fdopen(
        os.open(folder / "internal.token", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK),
        "rb",
    ) as f:
        info = os.fstat(f.fileno())
        if (
            not stat.S_ISREG(info.st_mode)
            or info.st_mode & 0o077
            or info.st_uid != os.getuid()
            or info.st_nlink != 1
            or info.st_size > 4096
        ):
            raise FilterUnavailableError()
        token = _header(f.read(4096).decode("ascii").strip())
    timeout = float(cfg.get("timeout_seconds", 60))
    port = int(cfg.get("port", 47890))
    if not (0 < timeout and math.isfinite(timeout) and 0 < port < 65536):
        raise FilterUnavailableError()
    with closing(
        http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    ) as conn:
        conn.request(
            "POST",
            "/internal/filter/submit",
            body,
            {**headers, "Authorization": "Bearer " + token},
        )
        with conn.getresponse() as response:
            if response.status != 200:
                raise FilterUnavailableError(
                    "filter_rejected"
                    if response.status in (409, 422)
                    else "filter_unavailable"
                )
            # HTTPResponse.getheader joins duplicate fields. Reject them instead.
            result = {}
            for name in ("X-Batch", "X-Policy", "X-Keep"):
                values = response.headers.get_all(name, [])
                if len(values) != 1:
                    raise ValueError("ambiguous header")
                result[name] = values[0]
            content = response.read(MAX_BYTES * 4 + 1)
            if len(content) > MAX_BYTES * 4 or response.length:
                raise ValueError("invalid length")
            return result, content


def _open(folder):
    path = folder / "decisions-v1.sqlite3"
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if (
            not stat.S_ISREG(info.st_mode)
            or info.st_nlink != 1
            or info.st_uid != os.getuid()
        ):
            raise FilterUnavailableError()
        os.fchmod(fd, 0o600)
    finally:
        os.close(fd)
    return sqlite3.connect(path, timeout=10)


SCHEMA = """
PRAGMA secure_delete=ON;
CREATE TABLE IF NOT EXISTS decisions(
 scope TEXT, policy TEXT, record_id TEXT, content_hash TEXT, keep INTEGER, decided_at TEXT,
 PRIMARY KEY(scope, policy, record_id));
CREATE TABLE IF NOT EXISTS receipts(
 scope TEXT, policy TEXT, batch_id TEXT, signature TEXT, decided_at TEXT,
 PRIMARY KEY(scope, policy, batch_id));
"""


def _decide(db, folder, cfg, source, scope, batch, transport):
    policy = cfg["policy_version"]
    rows, lines, hashes = zip(*batch)
    request = b"".join(lines)
    headers = {
        "Content-Type": "application/x-ndjson; charset=utf-8",
        "X-Scope": scope,
        "X-Source": _header(source),
        "X-Policy": policy,
        "X-Count": str(len(batch)),
    }
    try:
        if transport is None:
            reply, body = _submit(folder, cfg, headers, request)
        else:
            reply, body = transport(headers, request)
    except (OSError, http.client.HTTPException, FilterUnavailableError) as exc:
        # An explicitly fail-open transport outage must not undo a decision
        # already received for another batch, or override an explicit refusal.
        if (
            cfg.get("fail_closed", True) is False
            and not isinstance(exc, FilterPendingError)
            and str(exc) != "filter_rejected"
        ):
            return set()
        raise
    ticket, mask = FilterContractValidator.validate(rows, policy, reply, body)
    if _config(folder.parent, source) != cfg:
        raise FilterUnavailableError()
    signature = _hash(encode([ticket, mask]) + request + body)
    now = datetime.now(timezone.utc).isoformat()  # noqa: UP017 - Apple Python 3.9
    with db:
        db.execute("BEGIN IMMEDIATE")
        previous = db.execute(
            "SELECT signature FROM receipts WHERE scope=? AND policy=? AND batch_id=?",
            (scope, policy, ticket),
        ).fetchone()
        if previous and previous[0] != signature:
            raise ValueError("replay mismatch")
        db.execute(
            "INSERT OR IGNORE INTO receipts VALUES(?,?,?,?,?)",
            (scope, policy, ticket, signature, now),
        )
        db.executemany(
            "INSERT OR REPLACE INTO decisions VALUES(?,?,?,?,?,?)",
            (
                (scope, policy, row["id"], digest, int(bit), now)
                for row, digest, bit in zip(rows, hashes, mask)
            ),
        )
    return {row["id"] for row, bit in zip(rows, mask) if bit == "0"}


def _filter(
    root, cfg, source, scope, rows, record_type, record_id, revision, payload, transport
):
    folder = _base(root) / "filter"
    limit = min(MAX_RECORDS, int(cfg.get("max_batch_records", MAX_RECORDS)))
    size = min(MAX_BYTES, int(cfg.get("max_batch_bytes", MAX_BYTES)))
    if limit < 1 or size < 1:
        raise ValueError("batch limits")
    scope = _hash(encode([str(root.absolute()), source, scope, record_type]))
    dropped = set()
    batch = []
    length = 0
    seen = set()
    with closing(_open(folder)) as db:
        db.executescript(SCHEMA)
        for row in rows:
            key = str(record_id(row))
            if not key or key in seen:
                raise ValueError("ambiguous id")
            seen.add(key)
            wire = {
                "id": key,
                "rev": str(revision(row)),
                "source": source,
                "record_type": record_type,
                "payload": payload(row),
            }
            line = encode([wire])
            if len(line) > size:
                raise ValueError("oversized record")
            digest = _hash(line)
            prior = db.execute(
                "SELECT keep FROM decisions WHERE scope=? AND policy=? AND record_id=? AND content_hash=?",
                (scope, cfg["policy_version"], key, digest),
            ).fetchone()
            if prior:
                if prior[0] != 1:
                    dropped.add(key)
                continue
            if batch and (len(batch) >= limit or length + len(line) > size):
                dropped.update(
                    _decide(db, folder, cfg, source, scope, batch, transport)
                )
                batch, length = [], 0
            batch.append((wire, line, digest))
            length += len(line)
        if batch:
            dropped.update(_decide(db, folder, cfg, source, scope, batch, transport))
    # Fence old replies if the user changed policy while a plugin was deciding.
    if _config(root, source) != cfg:
        raise FilterUnavailableError()
    return dropped


def apply_filter(
    root,
    source,
    rows,
    *,
    scope="",
    record_type="record",
    record_id=lambda row: row["id"],
    revision=lambda row: row.get("rev", row.get("updated", "")),
    payload=lambda row: row,
    transport=None,
):
    """Return (original kept rows, dropped string IDs), preserving the disabled fast path.

    root is the Jarvis data root. Optional transport(headers, ndjson_bytes) returns
    (response_headers, ndjson_bytes) without reading a token or opening a socket.
    """
    root = Path(root)
    cfg = _config(root, source)
    hooked = registry.active(BEFORE)
    if not hooked and cfg is None:
        return rows, set()
    if not isinstance(rows, (tuple, list)):
        rows = list(rows)
    dropped = set()
    if hooked:
        original = {str(record_id(row)) for row in rows}
        rows = list(
            registry.transform(
                BEFORE, rows, source=source, scope=scope, record_type=record_type
            )
        )
        remaining = {str(record_id(row)) for row in rows}
        if remaining - original or len(remaining) != len(rows):
            raise FilterUnavailableError("filter_rejected")
        dropped = original - remaining
    if cfg is not None and rows:
        try:
            dropped.update(
                _filter(
                    root,
                    cfg,
                    source,
                    scope,
                    rows,
                    record_type,
                    record_id,
                    revision,
                    payload,
                    transport,
                )
            )
        except FilterUnavailableError:
            raise
        except (OSError, http.client.HTTPException, sqlite3.Error):
            raise FilterUnavailableError() from None
        except Exception:  # noqa: BLE001 - do not forward plugin diagnostics or payloads
            raise FilterUnavailableError("filter_rejected") from None
    return [row for row in rows if str(record_id(row)) not in dropped], dropped


def filter_tuples(
    home,
    source,
    rows,
    fields,
    *,
    scope="",
    record_type="event",
    key=0,
    rev=None,
    omit=(),
):
    """Project a connector's native SQLite tuples onto named JSON fields."""
    names = fields.split()
    return apply_filter(
        root_for(home),
        source,
        rows,
        scope=scope,
        record_type=record_type,
        record_id=key if callable(key) else lambda r: r[key],
        revision=(lambda r: r[rev]) if rev is not None else (lambda r: ""),
        payload=lambda r: {k: v for k, v in zip(names, r) if k not in omit},
    )


def filter_stage(db, table, home, source, scope, key, rev, record_type):
    """Filter a temp_store=MEMORY snapshot before its atomic EXCEPT swap.

    The normal reconciliation deletes missing keys from the permanent table,
    including records revoked by a new decision. Keep Python memory bounded.
    """
    if not enabled(root_for(home), source):
        return 0
    fields = [r[1] for r in db.execute(f"PRAGMA temp.table_info({table})")]
    last = removed = 0
    while True:
        page = db.execute(
            f"SELECT rowid,* FROM temp.{table} WHERE rowid>? ORDER BY rowid LIMIT ?",
            (last, MAX_RECORDS),
        ).fetchall()
        if not page:
            return removed
        last = page[-1][0]
        index = {str(key(row[1:])): row for row in page}
        approved, dropped = filter_tuples(
            home,
            source,
            [r[1:] for r in page],
            " ".join(fields),
            scope=scope,
            key=key,
            rev=rev,
            record_type=record_type,
        )
        removed += len(dropped)
        db.executemany(
            f"DELETE FROM temp.{table} WHERE rowid=?", ((index[k][0],) for k in dropped)
        )
        if any(tuple(row) != index[str(key(row))][1:] for row in approved):
            assignments = ",".join(f"{name}=?" for name in fields)
            db.executemany(
                f"UPDATE temp.{table} SET {assignments} WHERE rowid=?",
                ((*r, index[str(key(r))][0]) for r in approved),
            )


def chunks(iterable, size=MAX_RECORDS):
    iterator = iter(iterable)
    while True:
        rows = list(islice(iterator, size))
        if not rows:
            break
        yield rows
