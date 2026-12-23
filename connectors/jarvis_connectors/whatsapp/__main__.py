import argparse
import json
import os
import sys

from . import Problem, WhatsAppConnector, service


def main(argv=None):
    os.umask(0o077)
    p = argparse.ArgumentParser(prog="jarvis-whatsapp")
    commands = p.add_subparsers(dest="cmd", required=True)
    for name in (
        "probe",
        "discover",
        "sync",
        "status",
        "chats",
        "build",
        "deploy",
        "check-background",
        "pause",
        "resume",
        "resume-manual",
        "disconnect",
    ):
        commands.add_parser(name)
    commands.add_parser("purge").add_argument(
        "--confirm", required=True, action="store_true"
    )
    bind = commands.add_parser("bind")
    group = bind.add_mutually_exclusive_group(required=True)
    group.add_argument("--all", dest="all_chats", action="store_true")
    group.add_argument("--include", action="append", default=[])
    bind.add_argument("--exclude", action="append", default=[])
    search = commands.add_parser("search")
    for key in [
        "keyword",
        "chat",
        "sender",
        "service",
        "start",
        "end",
        "cursor",
        "message-id",
    ]:
        search.add_argument("--" + key, default="")
    search.add_argument("--limit", type=int, default=20)
    directions = search.add_mutually_exclusive_group()
    directions.add_argument("--mine", action="store_true", default=None)
    directions.add_argument("--received", dest="mine", action="store_false")
    args = vars(p.parse_args(argv))
    cmd = args.pop("cmd")
    c = WhatsAppConnector()
    try:
        if cmd == "status":
            data = c.status()
            data["scheduled"] = service.loaded() if sys.platform == "darwin" else False
            f = c.home / "background.json"
            if f.exists():
                data["last_background_check"] = json.loads(f.read_text())
        elif cmd in ("disconnect", "purge"):
            data = service.disconnect(purge=cmd == "purge")
        elif cmd == "resume-manual":
            if not c.settings.is_file():
                raise Problem("not_bound")
            service.pause()
            c.paused.unlink(missing_ok=True)
            data = {"paused": False, "scheduled": False}
        elif cmd in ("deploy", "resume"):
            data = service.deploy()
        elif cmd == "check-background":
            data = service.check_background()
        elif cmd in ("pause", "build"):
            data = getattr(service, cmd)()
        else:
            data = getattr(c, cmd)(**args)
        print(json.dumps(data, ensure_ascii=False, indent=2))
        return int(isinstance(data, dict) and data.get("verified") is False)
    except Exception as exc:  # noqa: BLE001 - do not print message content or paths
        print(
            json.dumps(
                {"error": str(exc) if isinstance(exc, Problem) else type(exc).__name__}
            ),
            file=sys.stderr,
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
