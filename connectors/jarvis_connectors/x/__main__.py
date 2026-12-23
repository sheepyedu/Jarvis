import argparse
import json
import os
import sys

from . import ACTIONS, Problem, XConnector, native


def main(argv=None):
    os.umask(0o077)
    p = argparse.ArgumentParser(prog="jarvis-x")
    cmds = p.add_subparsers(dest="cmd", required=True)
    for name in ("status", "install", "check", "pause", "resume", "disconnect"):
        cmds.add_parser(name)
    cmds.add_parser("purge").add_argument(
        "--confirm", required=True, action="store_true"
    )
    b = cmds.add_parser("bind")
    b.add_argument("--account", required=True)
    b.add_argument(
        "--kind", dest="kinds", action="append", choices=sorted(ACTIONS), required=True
    )
    cmds.add_parser("import-visible")
    cmds.add_parser("import-archive").add_argument("path")
    q = cmds.add_parser("search")
    for key in ["kind", "author", "keyword", "start", "end", "cursor"]:
        q.add_argument("--" + key, default="")
    q.add_argument("--mine", action="store_true")
    q.add_argument("--limit", type=int, default=20)
    kw = vars(p.parse_args(argv))
    cmd = kw.pop("cmd")
    c = XConnector()
    try:
        if cmd == "install":
            result = native.install()
        elif cmd == "check":
            result = native.check()
        elif cmd == "import-visible":
            from .visible import import_visible

            result = import_visible(c, json.load(sys.stdin))
        elif cmd == "import-archive":
            result = c.import_archive(**kw)
        elif cmd == "resume":
            c.settings()
            c.paused.unlink(missing_ok=True)
            result = {"paused": False}
        elif cmd in ("pause", "disconnect", "purge"):
            c.home.mkdir(parents=True, exist_ok=True, mode=0o700)
            c.paused.touch(mode=0o600)
            if cmd != "pause":
                if native.MANIFEST.exists() and json.loads(
                    native.MANIFEST.read_text()
                ).get("path") == str(c.home / "receive"):
                    native.MANIFEST.unlink()
                c.cfg.unlink(missing_ok=True)
                if cmd == "purge":
                    c.db.unlink(missing_ok=True)
            result = {
                "paused": True,
                "cache_present": c.db.exists(),
                "bound": c.cfg.exists(),
            }
        else:
            result = getattr(c, cmd)(**kw)
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0
    except Exception as e:  # noqa: BLE001 - do not log content
        print(
            json.dumps(
                {"error": str(e) if isinstance(e, Problem) else type(e).__name__}
            ),
            file=sys.stderr,
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
