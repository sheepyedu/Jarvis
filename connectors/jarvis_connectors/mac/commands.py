import argparse
import json
import sqlite3
import sys
import time
from datetime import datetime

from ..core import LOCAL_SYNC_ERRORS, Store, key, utc
from . import CalendarSource, UsageSource, bounds, local, summarize
from .native import build, calendar, foreground

DESCRIPTORS = {
    "calendar": {
        "auth": "macos_eventkit_full_access",
        "fields": [
            {"name": "include", "control": "calendar_multi_select_or_all"},
            {"name": "window", "control": "date_range"},
        ],
        "permissions": ["macOS_calendar_full_access", "reader_only"],
        "actions": ["authorize", "list", "sync", "agenda", "status", "purge"],
    },
    "usage": {
        "auth": "macos_local_usage",
        "fields": [
            {"name": "exclude", "control": "bundle_id_list"},
            {"name": "window", "control": "date_range"},
        ],
        "permissions": ["local_usage_history_if_available", "no_window_titles"],
        "actions": ["probe", "now", "sync", "summary", "search", "status", "purge"],
    },
}


def parser(kind):
    p = argparse.ArgumentParser(prog="jarvis-connect " + kind)
    commands = p.add_subparsers(dest="action", required=True)
    for action in (
        ["authorize", "list", "build", "agenda"]
        if kind == "calendar"
        else ["summary", "now"]
    ) + ["sync", "status", "probe", "get", "search", "purge"]:
        a = commands.add_parser(action)
        a.add_argument("--profile", default="default")
        if action in ("sync", "summary", "agenda", "search"):
            a.add_argument("--start")
            a.add_argument("--end")
        if action == "sync":
            if kind == "calendar":
                a.add_argument("--include", action="append")
            else:
                group = a.add_mutually_exclusive_group()
                group.add_argument("--exclude", action="append")
                group.add_argument("--clear-exclusions", action="store_true")
        if action in ("search", "agenda"):
            a.add_argument("--limit", default=25, type=int)
            a.add_argument("--keyword", default="")
        if action == "get":
            a.add_argument("id")
        if action == "purge":
            a.add_argument("--confirm", action="store_true", required=True)
    return p


def query(db, name, start, end, keyword=""):
    left = datetime.fromisoformat(start).timestamp() if start else float("-inf")
    right = datetime.fromisoformat(end).timestamp() if end else float("inf")
    if left >= right:
        raise RuntimeError("invalid_range")
    rows = []
    for row in db.search(name, keyword, 100000):
        m = row["meta"]
        x, y = (datetime.fromisoformat(m[k]).timestamp() for k in ("start", "end"))
        if x >= right or (y <= left and not x == y == left):
            continue
        if "seconds" in m:
            m["seconds"] = min(y, right) - max(x, left)
            m["start"] = utc(max(x, left))
            m["end"] = utc(min(y, right))
            m["start_local"] = local(max(x, left))
            m["end_local"] = local(min(y, right))
        rows.append(row)
    return rows


def run(kind, a, db=None):
    # UsageSource translates errors from the system history database itself.
    # Errors left here belong to Jarvis's writable snapshot, a separate remedy.
    for attempt in range(2):
        try:
            return _run(kind, a, db)
        except RuntimeError as exc:
            if str(exc) != "usage_busy" or attempt:
                raise
        except (OSError, sqlite3.Error) as exc:
            if a.action not in ("sync", "status", "search", "summary", "agenda", "get"):
                raise
            code = getattr(exc, "sqlite_errorcode", 0) & 255
            if code == sqlite3.SQLITE_FULL:
                raise RuntimeError("local_cache_full") from None
            if code not in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
                raise RuntimeError("local_cache_unavailable") from None
            if attempt or kind != "usage" or a.action != "sync":
                raise RuntimeError("local_cache_busy") from None
        time.sleep(0.15)


def _run(kind, a, db=None):
    action = a.action
    name = key(kind, a.profile)
    if action == "authorize":
        return calendar("authorize")
    if action == "list":
        return calendar("list")
    if action == "build":
        return build()
    if action == "probe":
        if kind == "calendar":
            result = calendar("list")
            return {
                "authorization": result["authorization"],
                "calendars": len(result.get("calendars", [])),
            }
        return UsageSource(*bounds(kind)).probe()
    if db is None:
        db = Store()
    settings = db.options(name)
    if action == "now":
        sample = foreground()
        if sample.get("bundle_id") in settings.get("exclude", []):
            return {"excluded": True, "sampled_at": sample["sampled_at"]}
        return sample
    if action == "status":
        state = next((v for v in db.status() if v["source"] == name), None)
        return {
            "source": name,
            "cache": state,
            "settings": settings,
            "scheduled": False,
        }
    if action == "purge":
        db.purge(name)
        return {"source": name, "removed": True}
    if action == "sync":
        s, e = bounds(kind, a.start, a.end)
        if kind == "calendar":
            include = a.include or settings.get("include", ["*"])
            if "*" in include and len(include) != 1:
                raise RuntimeError("ambiguous_selection")
            src = CalendarSource(s, e, include)
            prefs = {"include": include}
        else:
            exclude = (
                [] if a.clear_exclusions else a.exclude or settings.get("exclude", [])
            )
            src = UsageSource(s, e, exclude)
            prefs = {"exclude": exclude}
        prefs.update(start=local(s), end=local(e))
        result = db.sync(
            name, src, 100000 if kind == "usage" else 10000, full=True, options=prefs
        )
        return {**result, "start": prefs["start"], "end": prefs["end"]}
    if action == "get":
        return next(db.search(name, record_id=a.id), None)
    rows = query(db, name, a.start, a.end, getattr(a, "keyword", ""))
    if action == "summary":
        return {
            **summarize(rows),
            "segments": len(rows),
            "coverage": {k: settings.get(k) for k in ("start", "end")},
        }
    if not 1 <= a.limit <= 10000:
        raise RuntimeError("invalid_limit")
    if action == "agenda":
        rows.reverse()
    return rows[: a.limit]


def main(kind, argv):
    a = parser(kind).parse_args(argv)
    try:
        output = run(kind, a)
        print(json.dumps(output, ensure_ascii=False))
        if (
            a.action in ("authorize", "probe", "list")
            and kind == "calendar"
            and output.get("authorization") != "full"
        ):
            return 1
        return 0
    except Exception as ex:  # noqa: BLE001
        error = type(ex).__name__
        if isinstance(ex, sqlite3.OperationalError):
            error = "local_db_unavailable"
        if isinstance(ex, RuntimeError) and str(ex) in LOCAL_SYNC_ERRORS.union(
            (
                "invalid_range",
                "account_changed",
                "already_installed",
                "invalid_limit",
                "ambiguous_selection",
            )
        ):
            error = str(ex)
        print(json.dumps({"error": error}), file=sys.stderr)
        return 1
