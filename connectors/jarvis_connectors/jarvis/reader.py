"""Allowlisted operations in the signed reader. No imports from the project at run time."""

import argparse
import fcntl
import json
import os
import re
import sys
import time

from ..browser import BrowserConnector
from ..browser.engine import Problem as BrowserProblem
from ..mac.commands import run as mac_run
from ..messages import MessagesConnector, Problem
from ..messages.engine import write_json
from ..whatsapp import WhatsAppConnector
from . import LOCAL_PROVIDERS, ROOT, SOURCES, parser

READERS = {
    "messages": MessagesConnector,
    "browser": BrowserConnector,
    "whatsapp": WhatsAppConnector,
}


def run(args):
    from .timing import preference

    setting = preference(ROOT, "orca")
    if args.source in ("orca", "local_agents") and (
        not setting.get("enabled", True) or setting.get("orcaLink") is not True
    ):
        if args.source == "orca":
            raise ValueError("orca_disconnected")
        from ..local_agents import LocalAgents

        return {
            name: LocalAgents().sync(name) for name in LOCAL_PROVIDERS if name != "orca"
        }

    if args.source == "feishu":
        from ..feishu import FeishuConnector

        return FeishuConnector().sync()
    if args.source == "github":
        from ..github import GitHubConnector

        return GitHubConnector().sync(background=True)
    if args.source == "codex":
        from ..codex.service import local_run

        return local_run()
    if args.source == "codex-remote":
        from ..codex_remote import RemoteCodexConnector

        return RemoteCodexConnector().sync_all()
    if args.source in LOCAL_PROVIDERS:
        from ..local_agents import LocalAgents

        return LocalAgents().sync(args.source)
    if args.source == "local_agents":
        from ..local_agents.service import local_run

        return local_run()
    if args.source in ("usage", "calendar"):
        args.profile = "default"
        return mac_run(args.source, args)
    client = READERS[args.source]()
    if args.action == "probe":
        return (
            client.probe(args.profile) if args.source == "browser" else client.probe()
        )
    if args.action == "discover":
        return client.discover()
    if args.action == "bind":
        opts = {"include": args.include, "exclude": args.exclude}
        if args.source != "browser":
            opts["all_chats"] = args.all_chats
        return client.bind(**opts)
    if args.action != "sync":
        raise ValueError("unsupported_action")
    return client.sync(background=True) if args.source == "browser" else client.sync()


def attempt(args):
    try:
        result = run(args)
        if isinstance(result, dict) and (result.get("paused") or result.get("errors")):
            error = "paused" if result.get("paused") else "profile_failure"
            if args.source == "browser" and isinstance(result.get("errors"), dict):
                from ..browser.engine import profile_failure

                error = profile_failure(result["errors"])
            return {"ok": False, "error": error, "result": result}
        return {"ok": True, "result": result}
    except Exception as exc:  # noqa: BLE001 - do not forward private contents
        safe = isinstance(
            exc, (Problem, BrowserProblem, RuntimeError)
        ) and re.fullmatch("[a-z_]{1,64}", str(exc))
        return {"ok": False, "error": str(exc) if safe else type(exc).__name__}


def batch(members, scheduled=False):
    from .silent import disable_prompts

    if sys.platform == "darwin":
        disable_prompts()
    folder = ROOT / "jarvis"
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (folder / "sync.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return {"ok": False, "error": "already_running"}
        if scheduled:
            from .timing import timed

            return timed(ROOT, members, one)
        return _batch(members)


def one(source):
    from .. import accounts

    if kind := accounts.batch_provider(source):
        import subprocess

        from . import APP

        if not accounts.bound(ROOT, source):
            return {"ok": False, "error": "not_connected"}
        # A fresh process selects this vault and cache before loading any providers.
        try:
            result = subprocess.run(
                [str(APP / "Contents/MacOS/MemoraX Work"), "--connector", "--account", source,
                 "--cli", kind, "sync", *(["--background"] if kind == "github" else [])],
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                timeout=900, check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            return {"ok": False, "error": "sync_failed"}
        return {"ok": True} if result.returncode == 0 else {"ok": False, "error": "sync_failed"}
    if (
        ROOT / ("local_agents" if source in LOCAL_PROVIDERS else source) / "paused"
    ).exists():
        item = {"ok": False, "error": "paused"}
    else:
        args = (
            parser(reader=True).parse_args([source, "sync"])
            if source in SOURCES
            else argparse.Namespace(source=source, action="sync")
        )
        item = attempt(args)
    return {k: v for k, v in item.items() if k in ("ok", "error")}


def _batch(members):
    results = {source: one(source) for source in dict.fromkeys(members)}
    folder = ROOT / "jarvis"
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    report = {
        "ok": all(v["ok"] for v in results.values()),
        "time": int(time.time()),
        "sources": results,
    }
    write_json(folder / "background.json", report)
    return report


def main():
    os.umask(0o077)
    args = parser(reader=True).parse_args()
    if args.source == "self-check":
        result = {"ok": True, "result": {"supported": list(SOURCES)}}
    elif args.source in ("batch", "timed"):
        result = batch(args.members, scheduled=args.source == "timed")
    else:
        result = attempt(args)
    print(json.dumps(result, ensure_ascii=False))
    sys.exit(0 if result["ok"] else 1)
