"""Migrate existing user jobs. Keep the original app bundles and all source data."""

import json
import os
import plistlib
import tempfile
from pathlib import Path

from . import AGENT, JOBS, ROOT
from . import service as s

APPS = {"messages": "Messages", "whatsapp": "WhatsApp", "browser": "Browser"}


def inspect(source):
    label = f"local.jarvis.{source}.sync"
    path = AGENT.parent / (label + ".plist")
    if path.is_symlink() or not path.is_file() or path.stat().st_uid != os.getuid():
        raise RuntimeError("unmanaged_job")
    body = path.read_bytes()
    spec = plistlib.loads(body)
    argv = spec.get("ProgramArguments", [])
    if source in APPS:
        expected = Path.home() / "Applications" / f"Jarvis {APPS[source]}.app"
        valid = argv == ["/usr/bin/open", "-gjW", str(expected)]
    else:
        suffix = {
            "github": ["sync", "--background"],
            "feishu": ["sync"],
            "codex": ["local-refresh"],
            "local_agents": ["local-refresh"],
        }[source]
        tail = ["-m", source, *suffix]
        valid = (
            argv[-len(tail) :] == tail
            and Path(argv[0]).name.startswith("python")
            and spec.get("WorkingDirectory") == str(ROOT / source / "runner")
        )
    if not valid or spec.get("Label") != label or spec.get("StartInterval") != 1200:
        raise RuntimeError("unmanaged_job")
    if (ROOT / source / "paused").exists() or not s.launch(
        "print", s.DOMAIN + "/" + label
    ):
        raise RuntimeError("inactive_job")
    return path, body, s.DOMAIN + "/" + label


def migrate():
    # Never install a new scope or silently resume a disabled one.
    old = [k for k in JOBS if s.legacy(k)]
    if not old:
        return {"migrated": [], "scheduled": s.scheduled()}
    current = s.scheduled()
    if current or s.launch("print", s.DOMAIN + "/" + s.LABEL):
        raise RuntimeError("review_existing_unified_schedule")
    files = [inspect(k) for k in old]
    result = s.invoke(["batch", *old])
    if not result.get("ok") or any(
        result["sources"].get(k, {}).get("ok") is not True for k in old
    ):
        raise RuntimeError("preflight_failed")
    folder = ROOT / "jarvis"
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    backup = Path(tempfile.mkdtemp(prefix="previous-jobs-", dir=folder))
    for path, body, _ in files:
        target = backup / path.name
        target.write_bytes(body)
        target.chmod(0o600)
        if target.read_bytes() != body or path.read_bytes() != body:
            raise RuntimeError("job_changed")
    changed = []
    try:
        for path, body, label in files:
            if path.read_bytes() != body or not s.launch("bootout", label):
                raise RuntimeError("unload_failed")
            changed.append((path, body, label))
            path.unlink()
        s.deploy(old)
        if not s.launch("print", s.DOMAIN + "/" + s.LABEL) or s.scheduled() != old:
            raise RuntimeError("unified_not_loaded")
    except Exception:
        if s.scheduled() == old:
            s.pause()
        errors = []
        for path, body, label in reversed(changed):
            if not path.exists():
                with path.open("xb") as f:
                    f.write(body)
            if path.read_bytes() != body or not (
                s.launch("print", label) or s.launch("bootstrap", s.DOMAIN, str(path))
            ):
                errors.append(label)
        if errors:
            raise RuntimeError("restore_required") from None
        raise
    (backup / "completed.json").write_text(
        json.dumps({"members": old, "interval": 1200})
    )
    return {"migrated": old, "scheduled": old, "backup": str(backup)}
