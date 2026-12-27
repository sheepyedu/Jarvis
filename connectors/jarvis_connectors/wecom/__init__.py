"""Jarvis WeCom reader. Only read methods are exposed by this module.

The signed WeCom CLI owns authorization, token refresh and service discovery.
Neither the connector nor its caller reads a secret, browser profile or cookie.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import sqlite3
import subprocess
import tempfile
import time
from contextlib import closing
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from ..filter_gate import FilterUnavailableError, filter_tuples

METHODS = {
    "calendar": ("calendar", "schedules", "list"),
    "todo": ("todo", "list"),
    "meeting": ("meeting", "list"),
    "sessions": ("message", "aibot", "sessions", "list"),
    "docs": ("doc", "search"),
}
COLUMNS = {
    "calendar": ("schedule_list",),
    "todo": ("items",),
    "meeting": ("created_meetings", "attended_meetings"),
    "sessions": ("sessions",),
    "docs": ("docs",),
}
AUTH = ("auth", "show")
ME = ("identity", "whoami")
LIMIT = 20
WALL_TIME = 125
MAX_REPLY = 8 * 1024 * 1024


class Problem(Exception):
    """Only fixed error identifiers can be shown outside this process."""


def digest(*fields):
    return hashlib.sha256(json.dumps(fields, ensure_ascii=False).encode()).hexdigest()


def scope_keys(scope):
    keys = scope.split(",") if isinstance(scope, str) else []
    if not keys or len(keys) != len(set(keys)) or not set(keys) <= METHODS.keys():
        raise Problem("scope")
    return keys


def _failure(obj):
    err = obj.get("error", obj) if isinstance(obj, dict) else {}
    kind = err.get("type") if isinstance(err, dict) else None
    code = err.get("code", err.get("errcode")) if isinstance(err, dict) else None
    if kind == "NetworkError":
        return "network"
    if code in (429, 45009):
        return "rate"
    if kind == "AuthError" or code in (401, 40001, 853004):
        return "wecom_auth"
    return "wecom_scope"


class Client:
    """No command or path is supplied by a record, account or downloaded package."""

    def __init__(self, cli, config):
        self.cli, self.config = Path(cli), Path(config)
        self.deadline = time.monotonic() + WALL_TIME

    def call(self, method, payload=None):
        if method not in (AUTH, ME, *METHODS.values()):
            raise Problem("scope")
        if (
            self.cli.is_symlink()
            or not self.cli.is_file()
            or not os.access(self.cli, os.X_OK)
        ):
            raise Problem("wecom_missing")
        if self.config.is_symlink() or not self.config.is_dir():
            raise Problem("wecom_auth")
        args = [self.cli, *method]
        if payload:
            args += ["--json", json.dumps(payload, ensure_ascii=False)]
        remaining = self.deadline - time.monotonic()
        if remaining < 1:
            raise Problem("network")
        try:
            # Keep the working directory away from CLI secrets and user files.
            with tempfile.TemporaryDirectory(prefix="jarvis-wecom-") as cwd:
                run = subprocess.run(
                    args,
                    cwd=cwd,
                    env={
                        "HOME": str(Path.home()),
                        "PATH": "/usr/bin:/bin",
                        "LC_ALL": "en_US.UTF-8",
                        "WECOM_CLI_CONFIG_DIR": str(self.config),
                    },
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    timeout=min(remaining, 35),
                    check=False,
                )
        except subprocess.TimeoutExpired:
            raise Problem("network") from None
        except OSError:
            raise Problem("wecom_missing") from None
        if len(run.stdout) > MAX_REPLY:
            raise Problem("size")
        if method == AUTH:
            out = run.stdout.decode("utf-8", "replace")
            bot = re.search(r"(?m)^Bot ID:\s*([^\s]{1,256})\s*$", out)
            if run.returncode or "Status: authorized" not in out or not bot:
                raise Problem("wecom_auth")
            return digest(bot[1])
        try:
            obj = json.loads(run.stdout)
        except (ValueError, UnicodeError):
            raise Problem("wecom_scope" if run.returncode else "format") from None
        if not isinstance(obj, dict):
            raise Problem("format")
        if run.returncode or obj.get("error") or obj.get("errcode"):
            raise Problem(_failure(obj))
        for key in ("tool_result", "result", "data"):
            if isinstance(obj.get(key), dict):
                obj = obj[key]
        if obj.get("error") or obj.get("errcode"):
            raise Problem(_failure(obj))
        return obj


def _string(value):
    if not isinstance(value, str):
        return ""
    return value.replace("\x00", "").strip()


def _stamp(value, zone):
    try:
        when = datetime.fromisoformat(_string(value))
        if when.tzinfo is None:
            tz = zone if isinstance(zone, dict) else {}
            if tz.get("timezone_id"):
                when = when.replace(tzinfo=ZoneInfo(tz["timezone_id"]))
            elif type(tz.get("timezone_offset")) is int:
                when = when.replace(
                    tzinfo=timezone(timedelta(seconds=tz["timezone_offset"]))
                )
        return int(when.timestamp() * 1000)
    except (ValueError, TypeError, OSError, OverflowError, ZoneInfoNotFoundError):
        raise Problem("format") from None


def _doc_link(value):
    try:
        p = urlsplit(_string(value))
        if (
            p.scheme == "https"
            and not p.username
            and not p.password
            and p.hostname
            in ("doc.weixin.qq.com", "doc.work.weixin.qq.com", "docs.qq.com")
            and p.port in (None, 443)
        ):
            return "https://" + p.hostname + p.path
    except ValueError:
        pass
    return ""


def _user(data):
    for row in (
        data,
        data.get("authorizer"),
        data.get("auth_user"),
        data.get("user"),
        data.get("operator"),
    ):
        if isinstance(row, dict):
            for key in ("userid", "user_id", "auth_userid", "authorizer_userid"):
                v = _string(row.get(key))
                if v and len(v) <= 256:
                    return v
    raise Problem("wecom_identity")


def _row(account, group, record):
    if not isinstance(record, dict):
        raise Problem("format")
    get = lambda k: _string(record.get(k))
    ref = get(
        {
            "calendar": "schedule_id",
            "meeting": "meeting_id",
            "todo": "todo_id",
            "docs": "docid",
            "sessions": "chat_id",
        }[group]
    )
    if not ref:
        raise Problem("format")
    extra = ""
    if group in ("calendar", "meeting"):
        stamp = get("begin_time")
        # Calendar instances can share a schedule_id. Keep the old stable
        # key for single events, including when their start time changes.
        rule = record.get("repeat_rule")
        recurring = record.get("is_repeat") or (
            group == "calendar" and isinstance(rule, dict) and rule.get("is_repeat") is True
        )
        extra = get("sub_meeting_id") or (stamp if recurring else "")
        label = "日程" if group == "calendar" else "会议"
        name = get("subject") or label
        # An invitation alone never proves that the user attended.
        parts = [
            "计划时间 " + stamp + " – " + get("end_time"),
            get("location"),
            get("creator_name"),
            get("description"),
        ]
    elif group == "todo":
        stamp = get("update_time") or get("create_time")
        label = "待办"
        name = get("title") or label
        due = record.get("deadline")
        due = _string(due.get("value")) if isinstance(due, dict) else ""
        status = {"finished": "已完成", "proceed": "进行中"}.get(get("status"), "")
        parts = [status, "截止 " + due if due else "", get("description")]
    elif group == "docs":
        stamp = get("modify_time") or get("create_time")
        label = "文档"
        name = get("doc_name") or label
        parts = [get("doc_type"), _doc_link(record.get("url"))]
    else:
        stamp = get("last_msg_time")
        label = "机器人会话"
        name = get("chat_name") or label
        parts = ["最近活动时间，仅会话信息，无消息正文"]
    ts = _stamp(stamp, record.get("timezone"))
    return (
        digest(account, group, ref, extra),
        ts,
        None,
        f"{label} · {name}"[:500],
        "\n".join(part for part in parts if part)[:12000] or name[:500],
    )


def collect(client, scope, previous=None, now=None):
    keys = scope_keys(scope)
    account = client.call(AUTH)
    if previous and account != previous:
        raise Problem("wecom_account")
    end = (now or datetime.now()).replace(microsecond=0)
    today = end.replace(hour=0, minute=0, second=0)
    date = lambda v: v.strftime("%Y-%m-%d %H:%M:%S")
    recent = date(today - timedelta(days=29))
    calendar = {
        "begin_time": date(today - timedelta(days=21)),
        "end_time": date(today + timedelta(days=8) - timedelta(seconds=1)),
    }
    params = {
        "todo": {
            "create_begin_time": recent,
            "create_end_time": date(end),
            "status_filter": ["proceed", "finished"],
            "limit": 20,
        },
        "sessions": {},
        "meeting": dict(calendar, limit=20),
        "calendar": calendar,
    }
    if "docs" in keys:
        params["docs"] = {
            "keywords": [],
            "visitor_userids": [_user(client.call(ME))],
            "sort_by": "best_match",
            "opened_after": recent,
            "limit": 50,
        }
    rows = {}
    for group in keys:
        seen = set()
        query = dict(params[group])
        for _ in range(LIMIT):
            page = client.call(METHODS[group], query)
            fields = COLUMNS[group]
            if not any(isinstance(page.get(k), list) for k in fields):
                raise Problem("format")
            for field in fields:
                records = page.get(field, [])
                if not isinstance(records, list):
                    raise Problem("format")
                for record in records:
                    row = _row(account, group, record)
                    if len(rows) >= 10000 and row[0] not in rows:
                        raise Problem("size")
                    rows[row[0]] = row
            more = page.get("has_more", False)
            if type(more) is not bool:
                raise Problem("format")
            if not more:
                break
            cursor = _string(page.get("next_cursor"))
            if not cursor or cursor in seen or len(cursor) > 4096:
                raise Problem("wecom_cursor")
            seen.add(cursor)
            query["cursor"] = cursor
        else:
            raise Problem("wecom_cursor")
    if client.call(AUTH) != account:
        raise Problem("wecom_account")
    return list(rows.values()), account


def snapshot(runtime, stage, scope):
    home = stage.parent
    if (
        home.name != "wecom"
        or home.is_symlink()
        or stage.is_symlink()
        or not stage.is_dir()
    ):
        raise Problem("destination")
    before = home / "snapshot.sqlite3"
    previous = None
    if before.exists():
        if before.is_symlink():
            raise Problem("destination")
        with closing(sqlite3.connect(before.as_uri() + "?mode=ro", uri=True)) as db:
            row = db.execute("SELECT account FROM binding").fetchone()
            if not row or not row[0]:
                raise Problem("wecom_account")
            previous = row[0]
    client = Client(runtime / "wecom/wecom-cli", home / "authorization")
    rows, account = collect(client, scope, previous)
    try:
        rows, _ = filter_tuples(
            home, "wecom", rows, "id ts mine title body", scope=scope, rev=1
        )
    except FilterUnavailableError:
        raise Problem("filter_unavailable") from None
    return rows, account
