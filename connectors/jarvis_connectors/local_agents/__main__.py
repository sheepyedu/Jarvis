"""Local-only command line. Error output excludes filenames and transcripts."""

import argparse
import json
import os
import sys
from pathlib import Path

from . import LocalAgents, service, sources


def parser(kind):
    p = argparse.ArgumentParser(prog="jarvis-connect " + kind)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    sub.add_parser(
        "sync", help="Refresh only the named source, or all three for local-agents"
    )
    if kind == "local-agents":
        for command in (
            "deploy",
            "check-background",
            "pause",
            "resume",
            "local-refresh",
            "forget",
        ):
            q = sub.add_parser(command)
            if command == "forget":
                q.add_argument("--confirm", action="store_true", required=True)
    else:
        sub.add_parser("probe")
        q = sub.add_parser("list")
        q.add_argument("--all", action="store_true", dest="all_records")
        q.add_argument("--project", default="")
        q.add_argument("--limit", type=int, default=20)
        q.add_argument("--offset", type=int, default=0)
        q = sub.add_parser("read")
        q.add_argument("uid")
        q.add_argument("--via", choices=["auto", "native", "orca"], default="auto")
        q.add_argument("--limit", type=int, default=10)
        q.add_argument("--after", type=int, default=-1)
        q.add_argument("--chars", type=int, default=1000)
        q.add_argument("--skip-chars", type=int, default=0, dest="skip")
    return p


def run(kind, cmd, **kwargs):
    c = LocalAgents()
    if cmd == "sync":
        return c.sync(None if kind == "local-agents" else kind)
    if cmd == "status":
        return {
            "scheduled": sys.platform == "darwin" and service.loaded(),
            "providers": [
                c.status(k)
                for k in (sources.PROVIDERS if kind == "local-agents" else (kind,))
            ],
            "last_background": json.loads(service.SIGNAL.read_bytes())
            if service.SIGNAL.exists()
            else None,
        }
    if cmd == "probe":
        rows, links = sources.scan(Path.home(), kind)
        return {
            "source": kind,
            "registered": sum(r["kind"] == kind for r in rows),
            "native_candidates": sum(r["ready"] for r in rows if r["kind"] == kind),
            "orca_links": sum(
                k == kind and label == "orca" for label, _, k, _ in links
            ),
        }
    if cmd == "list":
        return c.search(kind, **kwargs)
    if cmd == "read":
        return c.read(kind, **kwargs)
    if cmd == "forget" and kwargs.get("confirm"):
        service.pause()
        if c.path.is_file():
            with c.open(True) as db, db:
                db.execute("pragma secure_delete=on")
                for name in ("refs", "links", "checked"):
                    db.execute(f"delete from {name}")
        return {"cleared": "local_agents", "source_files_unchanged": True}
    return {
        "deploy": service.deploy,
        "resume": service.deploy,
        "pause": service.pause,
        "check-background": service.verify,
        "local-refresh": service.local_run,
    }[cmd]()


def main(argv=None, kind="local-agents"):
    os.umask(0o077)
    args = parser(kind).parse_args(argv)
    try:
        print(json.dumps(run(kind, **vars(args)), ensure_ascii=False))
        return 0
    except Exception as exc:  # noqa: BLE001 - no source paths or transcript fragments
        error = (
            str(exc)
            if type(exc) in (ValueError, RuntimeError) and str(exc).isidentifier()
            else type(exc).__name__
        )
        print(json.dumps({"error": error}), file=sys.stderr)
        return 1


def orca():
    return main(kind="orca")


def antigravity():
    return main(kind="antigravity")


def claude():
    return main(kind="claude")


if __name__ == "__main__":
    sys.exit(main())
