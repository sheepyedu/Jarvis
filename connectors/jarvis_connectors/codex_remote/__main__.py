import argparse
import json
import re
import sys

from . import RemoteCodexConnector


def parser():
    p = argparse.ArgumentParser(prog="jarvis-connect codex-remote")
    sub = p.add_subparsers(dest="op", required=True)
    for name in (
        "add",
        "list-servers",
        "remove",
        "probe",
        "sync",
        "sync-all",
        "status",
        "search",
        "threads",
        "messages",
        "files",
        "fetch-file",
        "forget",
    ):
        q = sub.add_parser(name)
        if name not in ("list-servers", "sync-all"):
            q.add_argument("--server-id", required=True)
        if name == "add":
            for arg in ("label", "ssh-host", "ssh-user", "identity-file", "proxy-jump"):
                q.add_argument("--" + arg)
            q.add_argument("--ssh-port", type=int)
            q.add_argument("--codex-dir", default="~/.codex")
        if name in ("probe", "sync"):
            q.add_argument(
                "--app-server",
                action="store_true",
                help="authorize starting a remote Codex App Server",
            )
        if name in ("remove", "forget"):
            q.add_argument("--confirm", required=True, action="store_true")
        if name in ("search", "threads", "messages", "files"):
            q.add_argument("--limit", type=int, default=100)
            q.add_argument("--offset", type=int, default=0)
        if name in ("messages", "files"):
            q.add_argument("--thread-id", required=name == "messages")
        if name == "search":
            q.add_argument("--query", required=True)
        if name == "fetch-file":
            q.add_argument("--ref-id", required=True)
            q.add_argument("--dest-path", required=True)
    return p


def run(op, **kwargs):
    kwargs.pop("confirm", None)
    return getattr(RemoteCodexConnector(), op.replace("-", "_"))(**kwargs)


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        print(json.dumps(run(**vars(args)), ensure_ascii=False))
    except Exception as exc:  # noqa: BLE001 - never print SSH stderr, private paths or content
        code = str(exc)
        print(
            json.dumps(
                {"error": code if re.fullmatch("[a-z_]+", code) else "connector_failed"}
            ),
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
