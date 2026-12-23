"""Jarvis standalone Feishu command line."""

import argparse
import json
import os
import sys

from . import FeishuConnector, Problem, service


def main(argv=None):
    os.umask(0o077)
    p = argparse.ArgumentParser(prog="jarvis-feishu")
    cmds = p.add_subparsers(required=True, dest="cmd")
    for kind in (
        "status",
        "chats",
        "init",
        "login",
        "logout",
        "discover",
        "deploy",
        "pause",
        "resume",
    ):
        cmds.add_parser(kind)
    cmds.add_parser("install-cli").add_argument("path")
    b = cmds.add_parser("bind")
    mode = b.add_mutually_exclusive_group(required=True)
    mode.add_argument("--all", dest="all_chats", action="store_true")
    mode.add_argument("--include", action="append", default=[])
    b.add_argument("--exclude", action="append", default=[])
    cmds.add_parser("sync").add_argument("--full", action="store_true")
    q = cmds.add_parser("search")
    for key in ("keyword", "chat", "sender", "start", "end"):
        q.add_argument("--" + key, default="")
    q.add_argument("--message-id", "--message_id", default="")
    q.add_argument("--mine", action="store_true", default=None)
    q.add_argument("--limit", type=int, default=20)
    args = vars(p.parse_args(argv))
    cmd = args.pop("cmd")
    c = FeishuConnector()
    try:
        if cmd == "install-cli":
            data = service.install_cli(args["path"])
        elif cmd in ("init", "login", "logout"):
            data = service.auth(cmd)
        elif cmd in ("deploy", "pause", "resume"):
            data = getattr(service, cmd)()
        else:
            data = getattr(c, cmd)(**args)
    except Exception as exc:  # noqa: BLE001 - redact provider errors at the process boundary
        msg = str(exc) if isinstance(exc, Problem) else type(exc).__name__
        print(json.dumps({"errors": [msg]}), file=sys.stderr)
        return 1
    print(json.dumps(data, ensure_ascii=False, indent=2))
    return int(isinstance(data, dict) and bool(data.get("errors")) and cmd == "sync")


if __name__ == "__main__":
    sys.exit(main())
