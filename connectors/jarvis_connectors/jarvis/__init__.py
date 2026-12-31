"""Local-only, explicitly selected macOS sources. No automatic grants."""

import argparse
from pathlib import Path

from .. import accounts

SOURCES = ("messages", "whatsapp", "browser", "usage", "calendar")
LOCAL_PROVIDERS = ("orca", "claude", "antigravity")
JOBS = (*SOURCES, "github", "codex", "codex-remote", "local_agents", "feishu", *LOCAL_PROVIDERS)
NAME = "MemoraX Work 连接器"
APP = next(
    (
        p
        for p in Path(__file__).resolve().parents
        if p.suffix == ".app" and (p / "Contents/MacOS/MemoraX Work").is_file()
    ),
    Path.home() / "Applications/MemoraX Work.app",
)
BUNDLE = "local.jarvis.desktop"
LABEL = "local.jarvis.connector.sync"
AGENT = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
ROOT = accounts.root()
DESCRIPTOR = {
    "title": NAME,
    "members": [
        *SOURCES,
        "jarvis-pulse",
        "just-press-record",
        "gmail",
        "imap",
        "notion",
        "eml",
        "feishu",
        "github",
        "x",
        "codex",
        "codex-remote",
        "orca",
        "claude",
        "antigravity",
        "zoom",
        "tencent-meeting",
    ],
    "helper": BUNDLE,
    "permissions": [
        "macOS_full_disk_access_if_required",
        "macOS_calendar_full_access_if_selected",
    ],
    "command": ["jarvis-connect", "jarvis"],
    "reference": "docs/JARVIS.md",
}


def job(name):
    if name not in JOBS and not accounts.batch_provider(name):
        raise argparse.ArgumentTypeError("invalid_selection")
    return name


def parser(*, reader=False):
    p = argparse.ArgumentParser(prog="jarvis-connect jarvis", allow_abbrev=False)
    top = p.add_subparsers(dest="source", required=True)
    if not reader:
        for action in (
            "build",
            "status",
            "pause",
            "self-check",
            "migrate",
            "upgrade-schedule",
        ):
            top.add_parser(action)
        top.add_parser("deploy", allow_abbrev=False).add_argument(
            "--include", action="append", type=job, required=True
        )
    else:
        top.add_parser("self-check")
        for key in ("batch", "timed"):
            top.add_parser(key).add_argument("members", nargs="+", type=job)
    for source in SOURCES:
        sub = top.add_parser(source).add_subparsers(dest="action", required=True)
        probe = sub.add_parser("probe", allow_abbrev=False)
        sync = sub.add_parser("sync", allow_abbrev=False)
        if not reader:
            sub.add_parser("status")
        if source == "calendar":
            sub.add_parser("authorize")
            sub.add_parser("list")
            sync.add_argument("--start")
            sync.add_argument("--end")
            sync.add_argument("--include", action="append")
            continue
        if source == "usage":
            sync.add_argument("--start")
            sync.add_argument("--end")
            group = sync.add_mutually_exclusive_group()
            group.add_argument("--exclude", action="append")
            group.add_argument("--clear-exclusions", action="store_true")
            continue
        if not reader and source != "calendar":
            sub.add_parser("resume-manual")
        sub.add_parser("discover")
        bind = sub.add_parser("bind", allow_abbrev=False)
        if source == "browser":
            probe.add_argument("--profile", required=True)
            bind.add_argument("--include", action="append", required=True)
        else:
            group = bind.add_mutually_exclusive_group(required=True)
            group.add_argument("--all", dest="all_chats", action="store_true")
            group.add_argument("--include", action="append", default=[])
        bind.add_argument("--exclude", action="append", default=[])
    return p
