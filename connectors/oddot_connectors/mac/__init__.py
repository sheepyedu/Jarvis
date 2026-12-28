"""Local Apple Calendar and macOS application usage readers."""

import sqlite3
import stat
import time
from collections import Counter
from contextlib import closing, contextmanager
from datetime import datetime, timedelta
from pathlib import Path

from ..core import Item, digest, utc
from .native import calendar

KNOWLEDGE = Path.home() / "Library/Application Support/Knowledge/knowledgeC.db"
EPOCH = 978307200
DAY = 86400


def local(ts):
    return datetime.fromtimestamp(ts).astimezone().isoformat(timespec="seconds")


def bounds(kind, start=None, end=None, now=None):
    now = time.time() if now is None else now
    midnight = datetime.fromtimestamp(now).replace(
        hour=0, minute=0, second=0, microsecond=0
    )
    first = (
        datetime.fromisoformat(start).timestamp()
        if start
        else (midnight - timedelta(days=6 if kind == "usage" else 30)).timestamp()
    )
    last = (
        datetime.fromisoformat(end).timestamp()
        if end
        else (
            (midnight + timedelta(days=31)).timestamp() if kind == "calendar" else now
        )
    )
    if kind == "usage":
        last = min(last, now)
    if not 0 < last - first < 367 * DAY:
        raise RuntimeError("invalid_range")
    return first, last


def segments(start, end):
    while start < end:
        day = datetime.fromtimestamp(start).date()
        stop = min(
            end,
            datetime.combine(day + timedelta(days=1), datetime.min.time()).timestamp(),
        )
        if stop <= start:
            raise RuntimeError("invalid_range")
        yield day.isoformat(), start, stop
        start = stop


def require_access(data):
    if data["authorization"] != "full":
        raise RuntimeError("calendar_" + data["authorization"])
    return data


class CalendarSource:
    def __init__(self, start, end, include=("*",), fetch=calendar):
        self.start, self.end, self.include, self.fetch = start, end, include, fetch

    def identity(self):
        return "eventkit-local-v1"

    def items(self, limit, previous):
        data = require_access(self.fetch("read", self.start, self.end, *self.include))
        unique = {}
        for r in data["events"]:
            a, b = r["start"], r["end"]
            if (
                a >= self.end
                or b < a
                or (b <= self.start and not (a == b == self.start))
            ):
                continue
            key = digest(f"{r['calendar']}|{r['id']}|{r['instance']}")
            metadata = {
                k: r[k]
                for k in (
                    "calendar",
                    "name",
                    "all_day",
                    "timezone",
                    "status",
                    "recurring",
                )
            }
            metadata.update(
                start=utc(a),
                end=utc(b),
                start_local=local(a),
                end_local=local(b),
                modified=utc(r["modified"]),
                origin="eventkit",
                scheduled=True,
            )
            unique[key] = Item(key, utc(a), r["title"], r["location"], meta=metadata)
        if len(unique) > limit:
            raise RuntimeError("narrow_window")
        yield from sorted(unique.values(), key=lambda x: x.updated)


def normalize(rows, off, start, end, exclude):
    # Consume each second once. Exclusion follows clipping so hidden rows can't
    # extend a preceding app, and matching a source UID never implies attention.
    blocked = []
    for a, b in sorted(off):
        if a >= b:
            continue
        if blocked and a <= blocked[-1][1]:
            blocked[-1] = (blocked[-1][0], max(blocked[-1][1], b))
        else:
            blocked.append((a, b))
    prev = start
    j = 0
    for uid, app, a, b in rows:
        if not uid or not app or b <= a:
            continue
        a, b = max(prev, a), min(end, b)
        if b <= a:
            continue
        prev = b
        if app in exclude:
            continue
        while j < len(blocked) and blocked[j][1] <= a:
            j += 1
        pos = a
        i = j
        while i < len(blocked) and blocked[i][0] < b:
            x, y = blocked[i]
            if x > pos:
                yield uid, app, pos, x
            pos = max(pos, y)
            i += 1
        if pos < b:
            yield uid, app, pos, b


def source_failure(error):
    if isinstance(error, PermissionError):
        return "usage_permission"
    if isinstance(error, FileNotFoundError):
        return "usage_missing"
    code = getattr(error, "sqlite_errorcode", 0) & 255
    if code in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
        return "usage_busy"
    if code in (sqlite3.SQLITE_AUTH, sqlite3.SQLITE_PERM):
        return "usage_permission"
    if code in (sqlite3.SQLITE_CORRUPT, sqlite3.SQLITE_NOTADB):
        return "usage_damaged"
    if code == sqlite3.SQLITE_ERROR and str(error).startswith(
        ("no such column:", "no such table:")
    ):
        return "usage_schema"
    # SQLITE_CANTOPEN may be a permission, lock, missing sidecar or I/O error.
    # Do not claim Full Disk Access was denied based on this result alone.
    return "usage_db_unavailable"


class UsageSource:
    def __init__(self, start, end, exclude=(), path=KNOWLEDGE):
        self.start, self.end, self.exclude, self.path = start, end, set(exclude), path

    def identity(self):
        return "mac-usage:" + str(self.path)

    @contextmanager
    def open(self):
        try:
            # Do not use is_file(): a failed stat can be a permissions error.
            if not stat.S_ISREG(self.path.stat().st_mode):
                raise RuntimeError("usage_missing")
            with closing(
                sqlite3.connect(self.path.as_uri() + "?mode=ro", uri=True, timeout=3)
            ) as conn:
                conn.execute("PRAGMA query_only=ON")
                conn.execute("BEGIN")
                # A count alone can succeed when the usage or backlight fields
                # needed by sync are missing. Check both without reading rows.
                conn.execute(
                    "SELECT ZUUID,ZVALUESTRING,ZVALUEINTEGER,ZSTARTDATE,ZENDDATE,"
                    "ZSTREAMNAME,ZSOURCE FROM ZOBJECT LIMIT 0"
                )
                yield conn
        except (OSError, sqlite3.Error) as error:
            raise RuntimeError(source_failure(error)) from None

    def probe(self):
        with self.open() as db:
            n, apps, first, last = (
                db.execute("""SELECT count(*),count(distinct ZVALUESTRING),min(ZSTARTDATE),max(ZENDDATE)
            FROM ZOBJECT WHERE ZSTREAMNAME='/app/usage' AND ZSOURCE IS NULL AND ZENDDATE>ZSTARTDATE""").fetchone()
            )
        return {
            "available": n,
            "bundles": apps,
            "earliest": local(first + EPOCH) if n else None,
            "latest": local(last + EPOCH) if n else None,
        }

    def items(self, limit, previous):
        with self.open() as db:
            args = (self.start - EPOCH, self.end - EPOCH)
            rows = db.execute(
                """SELECT ZUUID,ZVALUESTRING,ZSTARTDATE+978307200,ZENDDATE+978307200 FROM ZOBJECT
            WHERE ZSTREAMNAME='/app/usage' AND ZSOURCE IS NULL AND ZENDDATE>? AND ZSTARTDATE<? AND ZENDDATE>ZSTARTDATE
            ORDER BY ZSTARTDATE,ZENDDATE,ZUUID""",
                args,
            )
            off = db.execute(
                """SELECT ZSTARTDATE+978307200,ZENDDATE+978307200 FROM ZOBJECT
            WHERE ZSTREAMNAME='/display/isBacklit' AND ZSOURCE IS NULL AND ZVALUEINTEGER=0 AND ZENDDATE>? AND ZSTARTDATE<?""",
                args,
            )
            n = 0
            for uid, app, a, b in normalize(
                rows, off, self.start, self.end, self.exclude
            ):
                for day, x, y in segments(a, b):
                    n += 1
                    if n > limit:
                        raise RuntimeError("narrow_window")
                    key = digest(f"{uid}|{day}|{float(x):.6f}")
                    yield Item(
                        key,
                        utc(x),
                        app,
                        "",
                        meta={
                            "start": utc(x),
                            "end": utc(y),
                            "start_local": local(x),
                            "end_local": local(y),
                            "day": day,
                            "seconds": y - x,
                            "bundle_id": app,
                            "origin": "knowledgeC/app/usage",
                        },
                    )


def summarize(records):
    apps, days = Counter(), Counter()
    for record in records:
        info = record["meta"]
        apps[info["bundle_id"]] += info["seconds"]
        days[info["day"]] += info["seconds"]
    return {
        "total_seconds": sum(apps.values()),
        "apps": dict(apps.most_common()),
        "daily_seconds": dict(sorted(days.items())),
    }
