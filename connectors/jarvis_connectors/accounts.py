"""Select a single provider instance before importing stores in a connector subprocess."""

import re
import sys
from pathlib import Path

_ID = re.compile(r"account-(notion|gmail|feishu|github)-([2-9]|[1-9][0-9]{1,8})")
active = None
provider = None


def root():
    base = Path.home() / "Library/Application Support/Jarvis"
    return base / "Accounts" / active if active else base


def batch_provider(name):
    match = _ID.fullmatch(name)
    return match[1] if match and match[1] in ("github", "feishu") else None


def bound(base, name):
    kind = batch_provider(name)
    if not kind:
        return False
    folder = base / "Accounts" / name
    local = folder / kind
    if any(p.is_symlink() for p in (folder.parent, folder, local)):
        return False
    if not (local / "settings.json").is_file() or (local / "paused").exists():
        return False
    if not (local / "use-token").exists():
        return kind != "feishu" or not (local / "cli-disconnected").exists()
    ref = folder / "connectors/connections" / (kind + ":default.ref")
    if any(p.is_symlink() for p in (ref, ref.parent, ref.parent.parent)):
        return False
    return (
        ref.is_file()
        and ref.stat().st_size == 32
        and bool(re.fullmatch(rb"[a-f0-9]{32}", ref.read_bytes()))
    )


def select(args):
    global active, provider
    if len(args) < 2 or active or "jarvis_connectors.core" in sys.modules:
        return False
    match = _ID.fullmatch(args[0])
    if match is None:
        return False
    kind, mode, argv = match[1], args[1], args[2:]
    if mode == "--setup":
        if argv:
            return False
    elif mode == "--sync":
        if kind not in ("gmail", "notion") or argv != ["sync", kind]:
            return False
    elif mode == "--cli":
        # Each instance owns exactly the default profile inside its cache.
        if any(value.startswith("--prof") for value in argv):
            return False
        if kind in ("github", "feishu"):
            if (
                len(argv) < 2
                or argv[0] != kind
                or argv[1]
                not in {"probe", "discover", "bind", "sync", "status", "search"}
            ):
                return False
        elif argv != ["status"] and (
            len(argv) < 2
            or argv[1] != kind
            or argv[0] not in {"login", "probe", "sync", "search", "get", "disconnect"}
        ):
            return False
    else:
        return False
    # The selected directory is derived from a canonical ID, never a caller-supplied path.
    parent = root() / "Accounts"
    base = parent / args[0]
    paths = (
        parent,
        base,
        base / "connectors",
        base / kind,
        base / "connectors/connections",
    )
    if any(p.is_symlink() or (p.exists() and not p.is_dir()) for p in paths):
        return False
    if any(
        child.is_symlink()
        for folder in paths[2:]
        if folder.exists()
        for child in folder.iterdir()
    ):
        return False
    active, provider = args[0], kind
    return True
