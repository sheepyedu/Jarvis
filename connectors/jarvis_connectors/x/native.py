"""Length-framed Chrome Native Messaging receiver. No socket or web server."""

import base64
import hashlib
import json
import os
import shlex
import shutil
import struct
import sys
import tempfile
from pathlib import Path

from .engine import HOME, Engine, Problem, atomic

HOST = "local.jarvis.x"
MANIFEST = (
    Path.home()
    / "Library/Application Support/Google/Chrome/NativeMessagingHosts"
    / f"{HOST}.json"
)
EXT = Path(__file__).resolve().parent / "extension"


def origin():
    # Upgraded installations may still have an explicitly registered legacy host.
    marker = EXT.parent / "legacy_origin.txt"
    if marker.is_file():
        return marker.read_text(encoding="ascii").strip()
    pub = base64.b64decode(
        json.loads((EXT / "manifest.json").read_text())["key"], validate=True
    )
    ident = "".join(chr(97 + int(c, 16)) for c in hashlib.sha256(pub).hexdigest()[:32])
    return "chrome-extension://" + ident + "/"


def install():
    Engine().settings()
    if MANIFEST.exists():
        old = json.loads(MANIFEST.read_text())
        if old.get("path") != str(HOME / "receive"):
            raise Problem("host_conflict")
    folder = HOME / "runtime/x"
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    for f in Path(__file__).parent.glob("*.py"):
        shutil.copyfile(f, folder / f.name)
    shutil.copytree(EXT, folder / "extension", dirs_exist_ok=True)
    exe = HOME / "receive"
    script = (
        "#!/bin/sh\nset -eu\numask 077\ncd "
        + shlex.quote(str(folder.parent))
        + "\nexec "
        + shlex.quote(sys._base_executable)
        + ' -E -s -S -m x.native "$@"\n'
    )
    bundle = next(
        (
            x
            for x in Path(__file__).resolve().parents
            if x.suffix == ".app" and (x / "Contents/MacOS/MemoraX Work").exists()
        ),
        None,
    )
    if bundle:
        binary = bundle / "Contents/MacOS/MemoraX Work"
        script = (
            "#!/bin/sh\nset -eu\numask 077\nexec "
            + shlex.quote(str(binary))
            + ' --connector --x-receiver "$@"\n'
        )
    with tempfile.NamedTemporaryFile("w", dir=HOME, delete=False) as f:
        f.write(script)
        os.fchmod(f.fileno(), 0o700)
    os.replace(f.name, exe)
    MANIFEST.parent.mkdir(parents=True, exist_ok=True)
    atomic(
        MANIFEST,
        {
            "name": HOST,
            "description": "MemoraX Work X local receiver",
            "path": str(exe),
            "type": "stdio",
            "allowed_origins": [origin()],
        },
    )
    return {
        "registered": True,
        "extension": str(folder / "extension"),
        "origin": origin(),
    }


def frame(data):
    raw = json.dumps(data).encode()
    return struct.pack("=I", len(raw)) + raw


def main():
    os.umask(0o077)
    if len(sys.argv) < 2 or sys.argv[1] != origin():
        return 1
    try:
        n = struct.unpack("=I", sys.stdin.buffer.read(4))[0]
        if n > 512000:
            return 1
        result = Engine().receive(json.loads(sys.stdin.buffer.read(n)))
    except Exception as exc:  # noqa: BLE001 - never echo user data
        result = {
            "ok": False,
            "error": str(exc) if isinstance(exc, Problem) else "invalid_request",
        }
    sys.stdout.buffer.write(frame(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())


def check():
    import subprocess

    if not MANIFEST.exists():
        raise Problem("not_installed")
    data = json.loads(MANIFEST.read_text())
    if data.get("allowed_origins") != [origin()] or data.get("path") != str(
        HOME / "receive"
    ):
        raise Problem("host_conflict")
    raw = subprocess.check_output(
        [str(HOME / "receive"), origin()], input=frame({"op": "probe"}), timeout=10
    )
    status = json.loads(raw[4:])
    if not status.get("ok"):
        raise Problem("unbound_host")
    return {
        "receiver": True,
        "account": status["account"],
        "paused": status["paused"],
        "kinds": status["kinds"],
    }
