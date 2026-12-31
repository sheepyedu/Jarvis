"""macOS per-user scheduler and specific reader. Never grants its own permissions."""

import base64
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from .engine import HOME, Engine, Problem

APP = Path.home() / "Applications/Jarvis Browser.app"
LABEL = "local.jarvis.browser.sync"
AGENT = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
DOMAIN = "gui/" + str(os.getuid())
HERE = Path(__file__).parent


def build():
    if APP.exists():
        raise Problem("helper_already_exists")
    APP.parent.mkdir(exist_ok=True)
    engine = (
        (HERE / "engine.py").read_bytes()
        + b"\nresult=Engine().sync(background=True)\nraise SystemExit(int(bool(result.get('errors'))))\n"
    )
    program = (
        "import base64;exec(base64.b64decode('"
        + base64.b64encode(engine).decode()
        + "'))"
    )
    with tempfile.TemporaryDirectory(dir=APP.parent) as tmp:
        app = Path(tmp) / APP.name
        dst = app / "Contents/MacOS"
        dst.mkdir(parents=True)
        main = Path(tmp) / "main.swift"
        runtime = str(Path(sys._base_executable).resolve())
        main.write_text(
            (HERE / "Helper.swift")
            .read_text()
            .replace('"__RUNTIME__"', json.dumps(runtime, ensure_ascii=False))
            .replace("__PROGRAM__", program)
        )
        (app / "Contents/Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleExecutable": "JarvisBrowser",
                    "CFBundleIdentifier": "local.jarvis.browser.reader",
                    "CFBundleName": "MemoraX Work Browser",
                    "CFBundleDisplayName": "MemoraX Work Browser",
                    "CFBundleVersion": "1",
                    "CFBundlePackageType": "APPL",
                    "LSUIElement": True,
                    "CFBundleShortVersionString": "0.3.0",
                }
            )
        )
        subprocess.run(
            ["/usr/bin/swiftc", "-O", str(main), "-o", str(dst / "JarvisBrowser")],
            check=True,
        )
        subprocess.run(
            [
                "/usr/bin/codesign",
                "--force",
                "--sign",
                "-",
                "--identifier",
                "local.jarvis.browser.reader",
                str(app),
            ],
            check=True,
        )
        subprocess.run(
            ["/usr/bin/codesign", "--verify", "--strict", str(app)], check=True
        )
        app.rename(APP)
    return {"app": str(APP)}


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
    AGENT.unlink(missing_ok=True)
    return {"paused": True}


def deploy():
    if not APP.exists():
        raise Problem("build_first")
    if not (HOME / "settings.json").is_file():
        raise Problem("not_bound")
    stop()
    AGENT.parent.mkdir(exist_ok=True)
    plist = {
        "Label": LABEL,
        "ProgramArguments": ["/usr/bin/open", "-gjW", str(APP)],
        "StartInterval": 1200,
        "RunAtLoad": True,
        "ProcessType": "Background",
    }
    with tempfile.NamedTemporaryFile(dir=AGENT.parent, delete=False) as f:
        plistlib.dump(plist, f)
    os.replace(f.name, AGENT)
    (HOME / "paused").unlink(missing_ok=True)
    subprocess.run(["launchctl", "bootstrap", DOMAIN, str(AGENT)], check=True)
    return {"loaded": loaded(), "interval": 1200}


def disconnect(purge=False):
    c = Engine()
    pause()
    with c.locked():
        AGENT.unlink(missing_ok=True)
        c.settings.unlink(missing_ok=True)
        (HOME / "background.json").unlink(missing_ok=True)
        if purge:
            for suffix in ("", "-wal", "-shm", "-journal"):
                Path(str(c.db) + suffix).unlink(missing_ok=True)
    return {"disconnected": True, "cache_present": c.db.exists()}


def check_background():
    if not loaded() or (HOME / "paused").exists():
        raise Problem("background_inactive")
    path = HOME / "background.json"
    before = path.stat().st_mtime_ns if path.exists() else None
    subprocess.run(["launchctl", "kickstart", DOMAIN + "/" + LABEL], check=True)
    for _ in range(120):
        time.sleep(0.25)
        if path.exists() and path.stat().st_mtime_ns != before:
            data = json.loads(path.read_text())
            return {"verified": not data["errors"] and bool(data["results"]), **data}
    raise Problem("background_timeout")
