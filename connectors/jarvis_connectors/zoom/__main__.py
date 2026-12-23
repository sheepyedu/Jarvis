import argparse
import json
import os
import re
import sys
from pathlib import Path

from .. import auth
from ..core import Store, linked_source_enabled, reason
from . import Local, Zoom, oauth


def parser():
    p = argparse.ArgumentParser(prog="jarvis-connect zoom")
    ops = p.add_subparsers(dest="cmd", required=True)
    for op in [
        "login",
        "status",
        "probe",
        "sync",
        "get",
        "search",
        "disconnect",
        "purge",
    ]:
        a = ops.add_parser(op)
        a.add_argument("--profile", default="default")
        if op not in ("login", "disconnect", "status"):
            a.add_argument("--local", action="store_true")
        if op == "login":
            a.add_argument("--client-id", required=True)
            a.add_argument("--manual", action="store_true")
        if op in ("sync", "probe"):
            a.add_argument("--folder", type=Path)
            a.add_argument("--usage", action="store_true")
            a.add_argument("--calendar", action="store_true")
            a.add_argument("--chat", action="store_true")
            a.add_argument("--days", type=int, default=30)
        if op == "search":
            a.add_argument("--keyword", default="")
            a.add_argument("--limit", type=int, default=10)
            a.add_argument(
                "--kind",
                choices=[
                    "host_schedule",
                    "team_chat",
                    "captions",
                    "meeting_chat",
                    "recording",
                    "unconverted",
                    "app_usage",
                    "calendar_invite",
                ],
            )
        if op == "get":
            a.add_argument("id")
        if op == "purge":
            a.add_argument("--confirm", action="store_true", required=True)
    return p


def run(a, db=None):
    db = db or Store()
    cloud, local = auth.key("zoom", a.profile), auth.key("zoom-local", a.profile)
    islocal = getattr(a, "local", False)
    name = local if islocal else cloud
    if a.cmd == "login":
        return oauth.login(a.profile, a.client_id, a.manual)
    if a.cmd == "status":
        return {
            "cache": [
                dict(row, details=db.options(row["source"]))
                for row in db.status()
                if row["source"] in {local, cloud}
            ],
            "scheduled": False,
        }
    if a.cmd == "disconnect":
        auth.disconnect("zoom", a.profile)
        return {"credentials_removed": True}
    if a.cmd == "purge":
        db.purge(name)
        return {"removed": name}
    if a.cmd == "get":
        return next(db.search(name, record_id=a.id), None)
    if a.cmd == "search":
        if not 1 <= a.limit <= 1000:
            raise ValueError("limit")
        result = []
        for row in db.search(name, a.keyword, limit=10000):
            if a.kind and row["meta"]["kind"] != a.kind:
                continue
            row["excerpt"] = row.pop("body")[:180]
            result.append(row)
            if len(result) >= a.limit:
                break
        return result
    if islocal:
        if a.chat:
            raise ValueError("cloud only")
        obj = Local(
            a.folder,
            usage=a.usage and linked_source_enabled(db, "usage"),
            calendar=a.calendar and linked_source_enabled(db, "calendar"),
            store=db,
        )
        options = {"usage": a.usage, "calendar": a.calendar}
        if a.usage:
            options["usage_snapshot"] = obj.usage_snapshot
    else:
        if a.folder or a.usage or a.calendar:
            raise ValueError("local only")
        obj = Zoom(oauth.get_credentials(a.profile), days=a.days, chat=a.chat)
        options = {"chat": a.chat, "days": a.days}
    db.check_account(name, obj.identity())
    if a.cmd == "probe":
        count = sum(1 for _ in obj.items(10000, {}))
        return {
            "accessible": True,
            "source": name,
            "records": count,
            "counts": obj.counts,
            **({"usage_snapshot": obj.usage_snapshot} if islocal and a.usage else {}),
        }
    options["counts"] = obj.counts
    result = db.sync(name, obj, 10000, full=True, options=options)
    return {**result, **options}


def main(argv=None):
    os.umask(0o077)
    a = parser().parse_args(argv)
    try:
        print(json.dumps(run(a), ensure_ascii=False))
        return 0
    except Exception as ex:  # noqa: BLE001
        error = (
            str(ex)
            if isinstance(ex, RuntimeError)
            and re.fullmatch("zoom_[a-z_0-9]{1,36}", str(ex))
            else reason(ex)
        )
        print(json.dumps({"error": error}), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
