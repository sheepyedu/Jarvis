"""macOS background runner. Only the standalone stdlib module is staged."""

import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from .transport import DEFAULT_HOME, SCOPES, OfficialCLI, Problem

LABEL = "local.jarvis.feishu.sync"
DOMAIN = f"gui/{os.getuid()}"
PLIST = Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"


def install_cli(binary):
    source = Path(binary).expanduser().resolve()
    if not source.is_file() or not os.access(source, os.X_OK):
        raise Problem("missing_binary")
    DEFAULT_HOME.mkdir(parents=True, mode=0o700, exist_ok=True)
    dest = DEFAULT_HOME / "lark-cli"
    if dest.exists():
        raise Problem("already_installed")
    with tempfile.TemporaryDirectory(dir=DEFAULT_HOME) as tmp:
        target = Path(tmp) / "lark-cli"
        shutil.copyfile(source, target)
        target.chmod(0o700)
        subprocess.run([str(target), "--version"], check=True)
        os.replace(target, dest)
    return {"installed": True}


def auth(action):
    cli = OfficialCLI()
    if cli.bound:
        # This legacy command may only mutate Jarvis-owned CLI credentials.
        raise Problem("use_connector_settings")
    if not Path(cli.cli[0]).is_file():
        raise Problem("install_cli_first")
    if action == "init":
        if (DEFAULT_HOME / "settings.json").exists():
            raise Problem("already_bound")
        cmd = [
            cli.cli[0],
            "config",
            "init",
            "--new",
            "--name",
            "jarvis",
            "--brand",
            "feishu",
            "--lang",
            "zh",
        ]
    elif action == "login":
        cmd = [*cli.cli, "auth", "login", "--scope", " ".join(SCOPES)]
    else:
        pause()
        cmd = [*cli.cli, "auth", "logout"]
    subprocess.run(cmd, cwd=DEFAULT_HOME, check=True)
    return {"action": action, "success": True}


def loaded():
    return (
        subprocess.run(
            ["launchctl", "print", DOMAIN + "/" + LABEL],
            capture_output=True,
            check=False,
        ).returncode
        == 0
    )


def stop():
    if loaded():
        subprocess.run(["launchctl", "bootout", DOMAIN + "/" + LABEL], check=True)


def pause():
    DEFAULT_HOME.mkdir(parents=True, exist_ok=True, mode=0o700)
    (DEFAULT_HOME / "paused").touch(mode=0o600)
    stop()
    return {"paused": True}


def resume():
    if not PLIST.exists():
        raise Problem("deploy_first")
    (DEFAULT_HOME / "paused").unlink(missing_ok=True)
    if not loaded():
        subprocess.run(["launchctl", "bootstrap", DOMAIN, str(PLIST)], check=True)
    return {"paused": False, "loaded": loaded()}


def deploy():
    if not (DEFAULT_HOME / "settings.json").is_file():
        raise Problem("bind_first")
    runner = DEFAULT_HOME / "runner"
    package = runner / "feishu"
    package.mkdir(parents=True, exist_ok=True, mode=0o700)
    source = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory(dir=runner) as folder:
        stage = Path(folder)
        for f in source.glob("*.py"):
            shutil.copyfile(f, stage / f.name)
        stop()
        for f in stage.glob("*.py"):
            os.replace(f, package / f.name)
    data = {
        "Label": LABEL,
        "ProgramArguments": [
            sys._base_executable,
            "-E",
            "-s",
            "-S",
            "-m",
            "feishu",
            "sync",
        ],
        "WorkingDirectory": str(runner),
        "StartInterval": 1200,
        "RunAtLoad": True,
        "ProcessType": "Background",
        "EnvironmentVariables": {
            "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": str(Path.home()),
        },
    }
    PLIST.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=PLIST.parent, delete=False) as f:
        plistlib.dump(data, f)
    os.replace(f.name, PLIST)
    if (DEFAULT_HOME / "paused").exists():
        return {"paused": True, "loaded": False}
    return resume()
