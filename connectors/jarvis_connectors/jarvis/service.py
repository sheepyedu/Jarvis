"""One macOS permission identity and one opt-in schedule. Never change TCC."""

import json
import os
import plistlib
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

from .. import accounts
from . import AGENT, APP, BUNDLE, JOBS, LABEL, LOCAL_PROVIDERS, ROOT, parser

HERE = Path(__file__).resolve().parent
DOMAIN = f"gui/{os.getuid()}"
DEVELOPER = Path("/Applications/Xcode.app/Contents/Developer")
LEGACY_OPEN = ["/usr/bin/open", "-ngjW"]


def archive(path):
    members = (
        "__init__.py",
        "accounts.py",
        "core.py",
        "hooks.py",
        "filter_gate.py",
        "mac/__init__.py",
        "mac/native.py",
        "mac/commands.py",
        "messages/__init__.py",
        "messages/engine.py",
        "whatsapp/__init__.py",
        "browser/__init__.py",
        "browser/engine.py",
        "jarvis/__init__.py",
        "jarvis/reader.py",
        "jarvis/timing.py",
        "jarvis/silent.py",
    )
    with zipfile.ZipFile(path, "x", zipfile.ZIP_DEFLATED) as z:
        for module in members:
            z.write(HERE.parent / module, "jarvis_connectors/" + module)
        z.writestr(
            "__main__.py", "from jarvis_connectors.jarvis.reader import main\nmain()\n"
        )


def verify(path):
    subprocess.run(
        [
            "/usr/bin/codesign",
            "--verify",
            "--strict",
            "-R",
            f'=identifier "{BUNDLE}"',
            path,
        ],
        check=True,
        capture_output=True,
    )


def build(path=APP):
    verify(path)
    return invoke(["self-check"], path)


def invoke(argv, path=APP):
    if not path.is_dir():
        raise RuntimeError("build_first")
    verify(path)
    # Run in the caller's responsibility chain. No LaunchServices app launch.
    child = subprocess.run(
        [str(path / "Contents/MacOS/MemoraX Work"), "--connector", *argv],
        timeout=900 if argv[0] == "batch" else 320,
        capture_output=True,
        check=False,
    )
    try:
        result = json.loads(child.stdout)
    except (ValueError, TypeError):
        raise RuntimeError("no_reader_receipt") from None
    if not isinstance(result, dict) or (child.returncode and result.get("ok")):
        raise RuntimeError("bad_reader_receipt")
    if argv[0] == "batch":
        return result
    if not result.get("ok"):
        raise RuntimeError(result.get("error", "reader_failed"))
    return result["result"]


def launch(*args):
    return (
        sys.platform == "darwin"
        and subprocess.run(
            ["/bin/launchctl", *args], capture_output=True, check=False
        ).returncode
        == 0
    )


def legacy(source):
    if source in ("usage", "calendar"):
        return False
    label = f"local.jarvis.{source}.sync"
    return (AGENT.parent / (label + ".plist")).exists() or launch(
        "print", DOMAIN + "/" + label
    )


def plan(sources):
    if (
        not sources
        or any(s not in JOBS and not accounts.batch_provider(s) for s in sources)
        or ("local_agents" in sources and set(LOCAL_PROVIDERS).intersection(sources))
    ):
        raise RuntimeError("invalid_selection")
    return {
        "Label": LABEL,
        "ProgramArguments": [
            str(APP / "Contents/MacOS/MemoraX Work"),
            "--connector",
            "timed",
            *dict.fromkeys(sources),
        ],
        "StartInterval": 60,
        "RunAtLoad": True,
        "ProcessType": "Background",
    }


def scheduled():
    if not AGENT.exists():
        return []
    spec = plistlib.loads(AGENT.read_bytes())
    args = spec["ProgramArguments"]
    # Match the predecessor only in this exact installation directory.
    # Normalize in memory for comparison. upgrade_schedule retains the original
    # plist for rollback and never launches the old executable.
    previous = APP.with_name("Jarvis.app")
    if args[:1] == [str(previous / "Contents/MacOS/Jarvis")]:
        args[0] = str(APP / "Contents/MacOS/MemoraX Work")
    elif args[:3] == [*LEGACY_OPEN, str(previous)]:
        args[2] = str(APP)
    old = [*LEGACY_OPEN, str(APP), "--args", "--connector", "batch"]
    legacy = args[:6] == old
    if args[:2] == LEGACY_OPEN and not legacy:
        raise RuntimeError("unknown_job")
    members = args[6:] if legacy else args[3:]
    expected = plan(members)
    if legacy or args[2:3] == ["batch"]:
        expected["StartInterval"] = 1200
        expected["ProgramArguments"] = (
            old
            if legacy
            else [str(APP / "Contents/MacOS/MemoraX Work"), "--connector", "batch"]
        ) + expected["ProgramArguments"][3:]
    if spec != expected:
        raise RuntimeError("unknown_job")
    return members


def upgrade_schedule():
    """Only change the launcher of a running, exactly matched previous schedule."""
    if not AGENT.is_file() or AGENT.is_symlink():
        return {"changed": False}
    before = AGENT.read_bytes()
    members = scheduled()
    if not members or plistlib.loads(before) == plan(members):
        return {"changed": False}
    if not launch("print", DOMAIN + "/" + LABEL):
        return {"changed": False}
    verify(APP)
    import fcntl

    root = ROOT / "jarvis"
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (root / "sync.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("busy") from None
        with tempfile.TemporaryDirectory(dir=AGENT.parent) as temp:
            replacement = Path(temp) / AGENT.name
            replacement.write_bytes(plistlib.dumps(plan(members)))
            replacement.chmod(0o600)
            backup = Path(temp) / "previous"
            backup.write_bytes(before)
            backup.chmod(0o600)
            if AGENT.read_bytes() != before or not launch(
                "bootout", DOMAIN + "/" + LABEL
            ):
                raise RuntimeError("unload_failed")
            try:
                os.replace(replacement, AGENT)
                fcntl.flock(lock, fcntl.LOCK_UN)
                if not launch("bootstrap", DOMAIN, str(AGENT)):
                    raise RuntimeError("schedule_failed")
            except Exception:
                os.replace(backup, AGENT)
                fcntl.flock(lock, fcntl.LOCK_UN)
                if not launch("bootstrap", DOMAIN, str(AGENT)):
                    raise RuntimeError("restore_failed") from None
                raise
    return {"changed": True, "scheduled": members}


def pause():
    scheduled()
    if launch("print", DOMAIN + "/" + LABEL) and not launch(
        "bootout", DOMAIN + "/" + LABEL
    ):
        raise RuntimeError("unload_failed")
    AGENT.unlink(missing_ok=True)
    return {"scheduled": []}


def preflight(members):
    spec = plan(members)
    if not APP.is_dir():
        raise RuntimeError("build_first")
    verify(APP)
    for source in members:
        if accounts.batch_provider(source):
            if not accounts.bound(ROOT, source):
                raise RuntimeError("bind_first")
            continue
        if legacy("local_agents" if source in LOCAL_PROVIDERS else source):
            raise RuntimeError("pause_legacy_first")
        if source in ("messages", "browser", "whatsapp", "feishu", "github"):
            if not (ROOT / source / "settings.json").is_file():
                raise RuntimeError("bind_first")
            if (ROOT / source / "paused").exists():
                raise RuntimeError("resume_manual_first")
        if (ROOT / source / "paused").exists():
            raise RuntimeError("resume_manual_first")
        if source in LOCAL_PROVIDERS:
            import sqlite3

            if (ROOT / "local_agents/paused").exists():
                raise RuntimeError("resume_manual_first")
            path = ROOT / "local_agents/refs.sqlite3"
            if not path.is_file():
                raise RuntimeError("bind_first")
            with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
                if not db.execute(
                    "SELECT 1 FROM checked WHERE kind=?", (source,)
                ).fetchone():
                    raise RuntimeError("bind_first")
        if source == "calendar":
            import sqlite3

            path = ROOT / "connectors/records.sqlite3"
            if not path.is_file():
                raise RuntimeError("bind_first")
            with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
                if not db.execute(
                    "SELECT 1 FROM snapshot_options WHERE source='calendar:default' AND json_array_length(options,'$.include')>0"
                ).fetchone():
                    raise RuntimeError("bind_first")
    return spec


def deploy(members):
    spec = preflight(members)
    if scheduled() or launch("print", DOMAIN + "/" + LABEL):
        raise RuntimeError("pause_before_replacing_schedule")
    AGENT.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=AGENT.parent) as tmp:
        file = Path(tmp) / AGENT.name
        file.write_bytes(plistlib.dumps(spec))
        file.chmod(0o600)
        os.link(file, AGENT)
    if not launch("bootstrap", DOMAIN, str(AGENT)):
        AGENT.unlink(missing_ok=True)
        raise RuntimeError("schedule_failed")
    return {"scheduled": scheduled(), "interval": 1200}


def dispatch(a, argv):
    source = a.source
    if source == "migrate":
        from .migration import migrate

        return migrate()
    if source == "build":
        return build()
    if source == "upgrade-schedule":
        return upgrade_schedule()
    if source == "deploy":
        return deploy(a.include)
    if source == "pause":
        return pause()
    if source == "status":
        return {
            "installed": APP.is_dir(),
            "scheduled": scheduled(),
            "loaded": launch("print", DOMAIN + "/" + LABEL),
            "legacy": [k for k in JOBS if legacy(k)],
        }
    if source == "self-check":
        return invoke(argv)
    if a.action == "status":
        from .reader import READERS, run

        result = (
            run(a) if source in ("usage", "calendar") else READERS[source]().status()
        )
        result.update(scheduled=source in scheduled(), legacy=legacy(source))
        return result
    if a.action in ("bind", "resume-manual") and legacy(source):
        raise RuntimeError("pause_legacy_first")
    if a.action == "resume-manual":
        if not APP.is_dir():
            raise RuntimeError("build_first")
        if not (ROOT / source / "settings.json").is_file():
            raise RuntimeError("bind_first")
        if source in scheduled():
            raise RuntimeError("pause_before_replacing_schedule")
        (ROOT / source / "paused").unlink(missing_ok=True)
        return {"paused": False, "scheduled": False}
    if a.action == "bind" and source in scheduled():
        raise RuntimeError("pause_before_replacing_schedule")
    result = invoke(argv)
    if a.action == "bind":
        (ROOT / source / "paused").unlink(missing_ok=True)
    return result


def main(argv):
    os.umask(0o077)
    args = parser().parse_args(argv)
    try:
        print(json.dumps(dispatch(args, argv), ensure_ascii=False, indent=2))
        return 0
    except Exception as exc:  # noqa: BLE001 - do not forward private contents
        print(
            json.dumps(
                {
                    "error": str(exc)
                    if isinstance(exc, RuntimeError)
                    else type(exc).__name__
                }
            ),
            file=sys.stderr,
        )
        return 1
