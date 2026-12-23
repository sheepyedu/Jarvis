import argparse
import json
import os
import sys

from . import CodexConnector, fetch, service


def parser():
    p = argparse.ArgumentParser(prog="jarvis-connect codex")
    sub = p.add_subparsers(dest="op", required=True)
    for name in ("deploy", "pause", "resume", "check-background", "local-refresh"):
        sub.add_parser(name)
    for name in ("probe", "sync", "status", "list", "files", "read", "forget"):
        q = sub.add_parser(name)
        q.add_argument(
            "--host", default="local", help="local or an explicit trusted SSH alias"
        )
        if name in ("list", "files"):
            q.add_argument("--limit", type=int, default=20)
            q.add_argument("--offset", type=int, default=0)
        if name == "list":
            q.add_argument("--orca", action="store_true")
            q.add_argument("--project", default="")
            q.add_argument(
                "--subagents", action="store_true", help="also include child threads"
            )
        if name == "read":
            q.add_argument("uid")
            q.add_argument("--via", choices=["auto", "codex", "orca"], default="auto")
            q.add_argument("--limit", type=int, default=10)
            q.add_argument("--after", type=int, default=-1)
            q.add_argument("--chars", type=int, default=1000)
            q.add_argument(
                "--skip-chars",
                dest="skip",
                type=int,
                default=0,
                help="continue one message with --limit 1",
            )
        if name == "forget":
            q.add_argument("--confirm", action="store_true", required=True)
    return p


def run(op, **kw):
    c = CodexConnector()
    if op == "local-refresh":
        return service.local_run()
    if op in ("deploy", "resume"):
        return service.deploy()
    if op == "pause":
        return service.pause()
    if op == "check-background":
        return service.verify()
    host = kw["host"]
    if op == "probe":
        sample = fetch(host)
        return {
            "host": host,
            "threads": len(sample["threads"]),
            "orca": len(sample["links"]),
            "attachments": len(sample["files"]),
            "empty_orca": sample["empty_orca"],
        }
    if op == "status":
        status = c.status(host)
        status["scheduled"] = (
            host == "local" and sys.platform == "darwin" and service.loaded()
        )
        if host == "local" and service.SIGNAL.is_file():
            status["background"] = json.loads(service.SIGNAL.read_bytes())
        return status
    if op == "forget":
        if host == "local":
            service.pause()
        return c.forget(host)
    return {"list": c.search, "sync": c.sync, "read": c.read, "files": c.files}[op](
        **kw
    )


def main(argv=None):
    os.umask(0o077)
    args = parser().parse_args(argv)
    try:
        print(json.dumps(run(**vars(args)), ensure_ascii=False))
        return 0
    except Exception as exc:  # noqa: BLE001 - never print SSH stderr, message data or paths
        reason = (
            str(exc)
            if type(exc) in (ValueError, RuntimeError) and str(exc).isidentifier()
            else type(exc).__name__
        )
        print(json.dumps({"error": reason}), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
