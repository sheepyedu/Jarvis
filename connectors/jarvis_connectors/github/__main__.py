import argparse
import json
import os
import subprocess
import sys

from . import GitHubConnector, service
from .api import gh_path
from .engine import code


def main(argv=None):
    os.umask(0o077)
    parser = argparse.ArgumentParser(prog="jarvis-github")
    ops = parser.add_subparsers(dest="cmd", required=True)
    for name in [
        "login",
        "probe",
        "discover",
        "status",
        "repos",
        "deploy",
        "check-background",
        "pause",
        "resume",
        "disconnect",
    ]:
        ops.add_parser(name)
    ops.add_parser("purge").add_argument(
        "--confirm", action="store_true", required=True
    )
    bind = ops.add_parser("bind")
    selection = bind.add_mutually_exclusive_group(required=True)
    selection.add_argument("--all", dest="all_repos", action="store_true")
    selection.add_argument("--include", action="append", default=[])
    bind.add_argument("--exclude", action="append", default=[])
    sync = ops.add_parser("sync")
    sync.add_argument("--full", action="store_true")
    sync.add_argument("--background", action="store_true", help=argparse.SUPPRESS)
    q = ops.add_parser("search")
    for name in (
        "keyword",
        "repo",
        "actor",
        "kind",
        "state",
        "start",
        "end",
        "cursor",
        "event-id",
    ):
        q.add_argument("--" + name, default="")
    q.add_argument("--mine", action="store_true")
    q.add_argument("--public-only", action="store_true")
    q.add_argument("--number", type=int)
    q.add_argument("--limit", type=int, default=20)
    args = vars(parser.parse_args(argv))
    cmd = args.pop("cmd")
    c = GitHubConnector()
    try:
        if cmd == "status":
            result = {
                **c.status(),
                "scheduled": sys.platform == "darwin" and service.loaded(),
            }
        elif cmd == "login":
            subprocess.run(
                [gh_path(), "auth", "login", "--hostname", "github.com", "--web"],
                check=True,
            )
            result = c.probe()
        elif cmd in ("deploy", "resume"):
            result = service.deploy()
        elif cmd == "pause":
            result = service.pause()
        elif cmd in ("disconnect", "purge"):
            result = service.disconnect(purge=cmd == "purge")
        elif cmd == "check-background":
            result = service.verify()
        else:
            result = getattr(c, cmd)(**args)
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return int(
            isinstance(result, dict)
            and (bool(result.get("errors")) or result.get("verified") is False)
        )
    except Exception as e:  # noqa: BLE001 - do not log private contents or CLI errors
        print(json.dumps({"error": code(e)}), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
