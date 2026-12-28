"""EventKit is only called through the installed unified application."""

import json
import subprocess

from ..oddot import APP


def build():
    from ..oddot.service import build as build_unified

    return build_unified()


def native(*args):
    from ..oddot.service import verify

    target = APP
    if not target.is_dir():
        raise RuntimeError("reader_missing")
    verify(target)
    result = subprocess.run(
        [str(target / "Contents/MacOS/Oddot"), "--connector", *map(str, args)],
        timeout=300 if "authorize" in args else 90,
        check=True,
        capture_output=True,
    )
    data = json.loads(result.stdout)
    if data.get("error"):
        raise RuntimeError(data["error"])
    return data


def calendar(*args):
    return native("eventkit", *args)


def foreground():
    return native("foreground")
