import argparse
import getpass
import json
import os
import sys
from pathlib import Path

from ..auth import key
from ..core import Store, linked_source_enabled, reason
from . import KINDS, Local, Problem
from .report import Reports


def parser():
    p = argparse.ArgumentParser(prog="jarvis-connect tencent-meeting")
    sub = p.add_subparsers(dest="cmd", required=True)
    for op in ("probe", "sync", "status", "search", "get", "purge"):
        a = sub.add_parser(op)
        a.add_argument("--profile", default="default")
        if op in ("probe", "sync"):
            a.add_argument("--folder", type=Path)
            a.add_argument("--calendar", action="store_true")
            a.add_argument("--usage", action="store_true")
            a.add_argument("--report", type=Path, action="append")
            if op == "sync":
                a.add_argument(
                    "--replace",
                    action="store_true",
                    help="allow a changed selection or empty snapshot",
                )
        elif op != "status":
            a.add_argument("--reports", action="store_true")
        if op == "search":
            a.add_argument("--keyword", default="")
            a.add_argument("--kind", choices=KINDS)
            a.add_argument("--limit", type=int, default=20)
        if op == "get":
            a.add_argument("id")
        if op == "purge":
            a.add_argument("--confirm", required=True, action="store_true")
    return p


class CheckedSnapshot:
    def __init__(self, reader, replace):
        self.reader = reader
        self.replace = replace

    def identity(self):
        return self.reader.identity()

    def items(self, limit, previous):
        missing = set(previous)
        for item in self.reader.items(limit, previous):
            missing.discard(item.id)
            yield item
        # Only discard derived rows of a revoked source. Keep the normal
        # confirmation for recordings removed from the folder.
        if isinstance(self.reader, Local) and not self.reader.calendar:
            missing = {key for key in missing if not key.startswith("invite-")}
        if isinstance(self.reader, Local) and not self.reader.usage:
            missing = {key for key in missing if not key.startswith("usage-")}
        if missing and not self.replace:
            raise Problem("confirm_snapshot_removal")


def run(a, db=None):
    db = db or Store()
    local = key("tencent-meeting", a.profile)
    reports = key("tencent-report", a.profile)
    is_report = bool(getattr(a, "report", None) or getattr(a, "reports", False))
    name = reports if is_report else local
    if a.cmd == "status":
        return {
            "scheduled": False,
            "cloud": False,
            "cache": [
                {**row, "details": db.options(row["source"])}
                for row in db.status()
                if row["source"] in (local, reports)
            ],
        }
    if a.cmd == "purge":
        db.purge(name)
        return {"removed": name}
    if a.cmd == "get":
        return next(db.search(name, record_id=a.id), None)
    if a.cmd == "search":
        if not 1 <= a.limit <= 1000:
            raise Problem("limit")
        out = []
        for r in db.search(name, a.keyword, limit=10000):
            if not a.kind or r["meta"]["kind"] == a.kind:
                out.append(r)
                if len(out) >= a.limit:
                    break
        return out
    if is_report:
        if a.folder or a.calendar or a.usage:
            raise Problem("incompatible_sources")
        reader = Reports(
            a.report, getpass.getpass("本人在报表中的准确显示名（不回显） ")
        )
        selection = {"reports": True}
    else:
        reader = Local(
            a.folder,
            calendar=a.calendar and linked_source_enabled(db, "calendar"),
            usage=a.usage and linked_source_enabled(db, "usage"),
            store=db,
        )
        selection = {"calendar": a.calendar, "usage": a.usage}
    db.check_account(name, reader.identity())
    options = {"selection": selection, "counts": reader.counts, "as_of": reader.as_of}
    if a.cmd == "probe":
        total = sum(1 for _ in reader.items(10000, {}))
        return {"source": name, "records": total, **options}
    old = db.options(name)
    if old and not a.replace and old.get("selection") != selection:
        raise Problem("confirm_scope_change")
    return {
        **db.sync(
            name, CheckedSnapshot(reader, a.replace), limit=10000, options=options
        ),
        **options,
    }


def main(argv=None):
    os.umask(0o077)
    args = parser().parse_args(argv)
    try:
        print(json.dumps(run(args), ensure_ascii=False))
        return 0
    except Exception as e:  # noqa: BLE001 - avoid file names and attendee data
        print(
            json.dumps({"error": str(e) if isinstance(e, Problem) else reason(e)}),
            file=sys.stderr,
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
