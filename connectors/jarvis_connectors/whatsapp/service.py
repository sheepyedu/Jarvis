"""Build a signed, fixed-purpose reader. No TCC modification."""

import json
import os
import plistlib
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path

from . import HOME, Problem, WhatsAppConnector

LABEL = "local.jarvis.whatsapp.sync"
APP = Path.home() / "Applications/Jarvis WhatsApp.app"
AGENT = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
DOMAIN = f"gui/{os.getuid()}"
JOB = DOMAIN + "/" + LABEL
BUNDLE = "local.jarvis.whatsapp.reader"
HERE = Path(__file__).parent


def archive(path):
    with zipfile.ZipFile(path, "x", zipfile.ZIP_DEFLATED) as z:
        for name in (
            "__init__.py",
            "messages/__init__.py",
            "messages/engine.py",
            "whatsapp/__init__.py",
        ):
            z.write(HERE.parent / name, "jarvis_connectors/" + name)
        z.writestr(
            "__main__.py",
            "from jarvis_connectors.whatsapp import WhatsAppConnector\nWhatsAppConnector().background()\n",
        )


def build():
    if APP.exists():
        raise Problem("helper_already_exists")
    APP.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=APP.parent) as td:
        app = Path(td) / APP.name
        contents = app / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        archive(contents / "Resources/reader.pyz")
        info = {
            "CFBundleExecutable": "JarvisWhatsApp",
            "CFBundleIdentifier": BUNDLE,
            "CFBundleName": "MemoraX Work WhatsApp",
            "CFBundleVersion": "1",
            "CFBundlePackageType": "APPL",
            "LSUIElement": True,
            "CFBundleShortVersionString": "0.1.0",
            "JarvisPython": sys._base_executable,
        }
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(
            [
                "/usr/bin/swiftc",
                "-O",
                HERE / "Helper.swift",
                "-o",
                contents / "MacOS/JarvisWhatsApp",
            ],
            check=True,
        )
        subprocess.run(
            [
                "/usr/bin/codesign",
                "--force",
                "--sign",
                "-",
                "--identifier",
                BUNDLE,
                app,
            ],
            check=True,
        )
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", app], check=True)
        app.rename(APP)
    return {"app": str(APP)}


def launch(*args):
    return (
        subprocess.run(
            ["/bin/launchctl", *args], capture_output=True, check=False
        ).returncode
        == 0
    )


def loaded():
    return sys.platform == "darwin" and launch("print", JOB)


def pause():
    HOME.mkdir(mode=0o700, parents=True, exist_ok=True)
    (HOME / "paused").touch(mode=0o600)
    if loaded() and not launch("bootout", JOB):
        raise Problem("unload_failed")
    AGENT.unlink(missing_ok=True)
    return {"paused": True}


def deploy():
    if not (HOME / "settings.json").is_file():
        raise Problem("not_bound")
    if not APP.exists():
        raise Problem("build_first")
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", APP], check=True)
    if not loaded():
        data = {
            "Label": LABEL,
            "ProgramArguments": ["/usr/bin/open", "-gjW", str(APP)],
            "StartInterval": 1200,
            "RunAtLoad": True,
            "ProcessType": "Background",
        }
        AGENT.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=AGENT.parent, delete=False) as f:
            plistlib.dump(data, f)
        os.replace(f.name, AGENT)
        (HOME / "paused").unlink(missing_ok=True)
        (HOME / "background.json").unlink(missing_ok=True)
        if not launch("bootstrap", DOMAIN, str(AGENT)):
            pause()
            raise Problem("bootstrap_failed")
    return {"loaded": loaded(), "interval": 1200}


def check_background():
    if not loaded() or (HOME / "paused").exists():
        raise Problem("background_inactive")
    start = time.time_ns()
    path = HOME / "background.json"
    if not launch("kickstart", JOB):
        raise Problem("kickstart_failed")
    for _ in range(120):
        time.sleep(0.25)
        if path.is_file():
            info = json.loads(path.read_text())
            if info["start"] >= start:
                return info
    raise Problem("background_timeout")


def disconnect(purge=False):
    pause()
    c = WhatsAppConnector()
    with c.locked():
        c.settings.unlink(missing_ok=True)
        (HOME / "background.json").unlink(missing_ok=True)
        if purge:
            c.state.unlink(missing_ok=True)
            for suffix in ("", "-wal", "-shm", "-journal"):
                Path(str(c.db) + suffix).unlink(missing_ok=True)
    return {"disconnected": True, "cache_present": c.db.exists()}
