"""The interactive CLI and unattended journeys must launch the same world."""

import contextlib
import json
import os
import plistlib
import time
import uuid
from datetime import datetime

from simulators import private_write
from worlds import builder

SYSTEM_PATH = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"


def environment(world, info, args):
    home, tmp = world / "home", world / "tmp"
    # Never inherit provider credentials, user startup files, proxy settings or CLI overrides.
    env = {key: os.environ[key] for key in ("USER", "LOGNAME", "LANG", "LC_ALL") if key in os.environ}
    env.update(
        PATH=SYSTEM_PATH,
        SHELL="/bin/zsh" if os.path.isfile("/bin/zsh") else "/bin/sh",
        HOME=str(home),
        CFFIXED_USER_HOME=str(home),
        CODEX_HOME=str(home / ".codex"),
        TMPDIR=str(tmp) + "/",
        TZ="Asia/Shanghai",
        PYTHON_KEYRING_BACKEND="keyring.backends.null.Keyring",
        PYTHONDONTWRITEBYTECODE="1",
        PYTHONNOUSERSITE="1",
        JARVIS_SANDBOX="1",
        JARVIS_SANDBOX_WORLD=world.name,
        JARVIS_SANDBOX_ROOT=str(world.parent),
        JARVIS_SANDBOX_CONTROL_PORT="0",
        JARVIS_SANDBOX_CONTROL_FILE=str(tmp / "app-control.json"),
        JARVIS_SANDBOX_SIM_URL="",
        JARVIS_SANDBOX_SIM_TOKEN="",
        JARVIS_SANDBOX_AGENT_MODE="real" if args.real_agent else "sim",
        JARVIS_SANDBOX_HEADLESS="1" if args.headless else "0",
        JARVIS_SANDBOX_PERMS_JSON=json.dumps(info["default_permissions"]),
        JARVIS_WECHAT_DECRYPTED_DIR=str(home / builder.SUPPORT / "wechat/snapshot"),
    )
    if info.get("default_clock_iso"):
        clock = datetime.fromisoformat(info["default_clock_iso"].replace("Z", "+00:00"))  # noqa: FURB162 - Python 3.9
        if clock.tzinfo is None:
            raise ValueError("World clock requires a timezone")
        env["JARVIS_SANDBOX_CLOCK_OFFSET_SEC"] = str(clock.timestamp() - time.time())
    return env


def _configure_filter(support):
    config = support / "filter/config-v1.json"
    if not config.is_file():
        return
    spec = json.loads(config.read_bytes())
    if not isinstance(spec, dict) or spec.get("host", "127.0.0.1") != "127.0.0.1":
        raise ValueError("The sandbox privacy filter must use loopback")
    # This is a placeholder, never an endpoint. The application binds port
    # zero and publishes its actual listener atomically before polls can begin.
    spec["port"] = 47890
    private_write(config, json.dumps(spec))
    mirror = support / "filter-config.json"
    if mirror.exists():
        private_write(mirror, json.dumps(spec))


@contextlib.contextmanager
def lease(world, args, *, expected_id=None):
    """Reserve a validated world through startup, both children and their cleanup."""
    tmp = world / "tmp"
    lease_path = tmp / "launcher.json"
    run_id = uuid.uuid4().hex
    with builder.locked():
        if world != builder.world_path(world.name):
            raise ValueError("Unexpected sandbox root")
        info = builder.metadata(world)
        if expected_id is not None and info.get("world_id") != expected_id:
            raise ValueError("World changed before launch")
        if builder.running(world):
            raise ValueError(f"World {world.name} is already running")
        builder.check_home(world / "home")
        builder.check_home(tmp, allow_sockets=True)
        env = environment(world, info, args)
        _configure_filter(world / "home" / builder.SUPPORT)
        for filename in ("app-control.json", "sandboxd.json"):
            (tmp / filename).unlink(missing_ok=True)
        private_write(
            lease_path,
            json.dumps(
                {"pid": os.getpid(), "run_id": run_id, "agent_mode": env["JARVIS_SANDBOX_AGENT_MODE"]}
            ),
        )
    try:
        yield env
    finally:
        with builder.locked():
            # Never clear a successor's lease if a world was externally replaced.
            if tmp.resolve() == tmp and not lease_path.is_symlink() and lease_path.is_file():
                owner = builder.read_json(lease_path)
                if isinstance(owner, dict) and owner.get("run_id") == run_id:
                    lease_path.unlink(missing_ok=True)


def app_command(world, executable):
    """The overlay mirrors the world plist. NSArgumentDomain would pin old values."""
    path = world / "home" / builder.PLIST
    if path.resolve() != path:
        raise ValueError("Unsafe preference path")
    if path.exists():
        try:
            prefs = plistlib.loads(path.read_bytes())
        except plistlib.InvalidFileException as exc:
            raise ValueError("Invalid sandbox preferences") from exc
        if not isinstance(prefs, dict):
            raise ValueError("Invalid sandbox preferences")
    return [str(executable)]
