import argparse
import json
import os
import sys

from . import BrowserConnector, service
from .engine import failure


def main(argv=None):
    os.umask(0o077)
    p = argparse.ArgumentParser(prog="jarvis-browser")
    cmds = p.add_subparsers(dest="cmd", required=True)
    for name in (
        "discover",
        "status",
        "sync",
        "build",
        "deploy",
        "check-background",
        "pause",
        "resume",
        "disconnect",
    ):
        cmds.add_parser(name)
    cmds.add_parser("probe").add_argument("--profile", required=True)
    b = cmds.add_parser("bind")
    b.add_argument("--include", action="append", required=True)
    b.add_argument("--exclude", action="append", default=[])
    cmds.add_parser("purge").add_argument(
        "--confirm", required=True, action="store_true"
    )
    for view in ["search", "pages", "domains", "reading"]:
        q = cmds.add_parser(view)
        for key in ("keyword", "profile", "domain", "kind", "start", "end"):
            q.add_argument("--" + key, default="")
        q.add_argument("--limit", type=int, default=20)
        q.add_argument("--min-seconds", type=int, default=0)
        q.add_argument("--local-only", action="store_true")
        if view == "search":
            q.add_argument("--cursor", default="")
    args = vars(p.parse_args(argv))
    cmd = args.pop("cmd")
    client = BrowserConnector()
    try:
        if cmd == "status":
            data = {
                **client.status(),
                "scheduled": service.loaded() if sys.platform == "darwin" else False,
            }
        elif cmd in ("build", "pause"):
            data = getattr(service, cmd)()
        elif cmd in ("deploy", "resume"):
            data = service.deploy()
        elif cmd in ("disconnect", "purge"):
            data = service.disconnect(purge=cmd == "purge")
        elif cmd == "check-background":
            data = service.check_background()
        elif cmd in ("search", "pages", "domains", "reading"):
            data = client.search(view="visits" if cmd == "search" else cmd, **args)
        else:
            data = getattr(client, cmd)(**args)
        print(json.dumps(data, ensure_ascii=False, indent=2))
        return int(
            isinstance(data, dict)
            and (data.get("verified") is False or bool(data.get("errors")))
        )
    except Exception as exc:  # noqa: BLE001 - never put browser history into errors
        print(json.dumps({"error": failure(exc)}), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
