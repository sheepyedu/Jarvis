"""Resolve a user-installed Lark CLI. Only an explicit binding enables global reads."""

import json
import os
import re
import stat
import subprocess
from pathlib import Path

from .transport import Problem

BINDING = "global-cli.json"
DISCONNECTED = "cli-disconnected"


def binding(home):
    path = home / BINDING
    if (home / DISCONNECTED).exists():
        raise Problem("login_required")
    if not path.exists():
        return None
    try:
        data = json.loads(path.read_bytes())
        if all(
            isinstance(data[k], str) and data[k] for k in ("profile", "app", "user")
        ):
            return data
    except (OSError, ValueError, KeyError, TypeError):
        pass
    raise Problem("account_changed")


def managed_directory():
    # Separate from feishu/lark-cli, which selects the legacy credential flow.
    return Path.home() / "Library/Application Support/Jarvis/feishu-tools"


def private_directory(directory):
    meta = directory.lstat()
    return (
        stat.S_ISDIR(meta.st_mode)
        and meta.st_uid == os.getuid()
        and not meta.st_mode & 0o077
        and not directory.parent.is_symlink()
    )


def candidates():
    # The GUI's PATH usually omits npm and version managers. Never run a shell
    # startup file, or search the current directory or the imported workspace.
    home = Path.home()
    managed = managed_directory()
    directories = [managed]
    for key in ("JARVIS_FEISHU_PATH", "PATH"):
        directories.extend(
            Path(p)
            for p in os.environ.get(key, "").split(os.pathsep)
            if p.startswith("/")
        )
    directories += [
        home / ".local/bin",
        home / ".npm-global/bin",
        home / "bin",
        Path("/opt/homebrew/bin"),
        Path("/usr/local/bin"),
    ]
    nvm = home / ".nvm/versions/node"
    versions = sorted(
        nvm.glob("v*/bin"),
        key=lambda p: tuple(map(int, re.findall(r"\d+", p.parent.name))),
        reverse=True,
    )
    directories.extend(versions)
    for directory in dict.fromkeys(directories):
        try:
            if directory == managed and (
                not private_directory(directory) or (directory / "lark-cli").is_symlink()
            ):
                continue
            path = (directory / "lark-cli").resolve(strict=True)
            # npm exposes a Node launcher. Prefer the native executable installed
            # next to it, even when Node isn't on the desktop's PATH.
            if path.parts[-4:] == ("@larksuite", "cli", "scripts", "run.js"):
                path = (path.parents[1] / "bin/lark-cli").resolve(strict=True)
            meta = path.stat()
            if not stat.S_ISREG(meta.st_mode) or not os.access(path, os.X_OK):
                continue
            if meta.st_uid not in (0, os.getuid()) or meta.st_mode & stat.S_IWOTH:
                continue
            yield path
        except (OSError, RuntimeError):
            continue


def environment():
    return dict(
        os.environ,
        LARKSUITE_CLI_NO_UPDATE_NOTIFIER="1",
        LARKSUITE_CLI_NO_SKILLS_NOTIFIER="1",
    )


def resolve():
    found = False
    for path in dict.fromkeys(candidates()):
        found = True
        try:

            def output(*args, path=path):
                return subprocess.check_output(
                    [str(path), *args],
                    cwd=Path.home(),
                    env=environment(),
                    stdin=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=5,
                ).decode()

            version = re.search(r"\b(\d+\.\d+\.\d+)\b", output("--version"))
            if not version:
                continue
            help_text = output("auth", "login", "--help")
            init_text = output("config", "init", "--help")
            if all(
                option in help_text
                for option in ("--no-wait", "--device-code", "--scope")
            ) and all(option in init_text for option in ("--new", "--name", "--lang")):
                return str(path), version[1]
        except (OSError, subprocess.SubprocessError, UnicodeError):
            continue
    raise Problem("cli_incompatible" if found else "install_cli_first")
