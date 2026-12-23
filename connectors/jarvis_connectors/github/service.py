"""One macOS per-user job. Background uses a fixed installed copy of this package."""

import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from .api import Problem, gh_path
from .engine import HOME, Engine

LABEL = "local.jarvis.github.sync"
DOMAIN = f"gui/{os.getuid()}"
PLIST = Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"


def loaded():
    return not subprocess.run(
        ["launchctl", "print", DOMAIN + "/" + LABEL], capture_output=True, check=False
    ).returncode


def stop():
    if loaded():
        subprocess.run(["launchctl", "bootout", DOMAIN + "/" + LABEL], check=True)


def pause():
    HOME.mkdir(mode=0o700, parents=True, exist_ok=True)
    (HOME / "paused").touch(mode=0o600)
    stop()
    return {"paused": True}


def deploy():
    if not (HOME / "settings.json").exists():
        raise Problem("bind_first")
    if not Path(gh_path()).is_file():
        raise Problem("install_gh")
    runner = HOME / "runner"
    pkg = runner / "github"
    pkg.mkdir(parents=True, exist_ok=True, mode=0o700)
    with Engine().locked(), tempfile.TemporaryDirectory(dir=runner) as tmp:
        for f in Path(__file__).resolve().parent.glob("*.py"):
            shutil.copyfile(f, Path(tmp) / f.name)
        stop()
        for f in Path(tmp).glob("*.py"):
            os.replace(f, pkg / f.name)
        data = {
            "Label": LABEL,
            "ProgramArguments": [
                sys._base_executable,
                "-E",
                "-s",
                "-S",
                "-m",
                "github",
                "sync",
                "--background",
            ],
            "StartInterval": 1200,
            "RunAtLoad": True,
            "ProcessType": "Background",
            "WorkingDirectory": str(runner),
            "EnvironmentVariables": {
                "HOME": str(Path.home()),
                "PATH": str(Path(gh_path()).parent) + ":/usr/bin:/bin:/usr/sbin:/sbin",
            },
        }
        PLIST.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=PLIST.parent, delete=False) as f:
            plistlib.dump(data, f)
        os.replace(f.name, PLIST)
        (HOME / "paused").unlink(missing_ok=True)
    subprocess.run(["launchctl", "bootstrap", DOMAIN, str(PLIST)], check=True)
    return {"loaded": loaded(), "interval": 1200}


def verify():
    if not loaded() or (HOME / "paused").exists():
        raise Problem("background_inactive")
    path = HOME / "background.json"
    before = path.stat().st_mtime_ns if path.exists() else None
    subprocess.run(["launchctl", "kickstart", DOMAIN + "/" + LABEL], check=True)
    for _ in range(960):
        time.sleep(0.25)
        if path.exists() and path.stat().st_mtime_ns != before:
            d = json.loads(path.read_text())
            return {
                "verified": bool(d.get("selected"))
                and d.get("selected") == d.get("succeeded")
                and not d["errors"],
                **d,
            }
    raise Problem("background_timeout")


def disconnect(purge=False):
    pause()
    c = Engine()
    with c.locked():
        PLIST.unlink(missing_ok=True)
        c.settings.unlink(missing_ok=True)
        for name in ("background.json", "status.json"):
            (HOME / name).unlink(missing_ok=True)
        if purge:
            for suffix in ("", "-wal", "-shm", "-journal"):
                Path(str(c.db) + suffix).unlink(missing_ok=True)
    return {"disconnected": True, "cache_present": c.db.exists()}
