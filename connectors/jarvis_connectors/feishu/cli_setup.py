"""Interactive setup for an external CLI. No passwords or device codes cross the UI bridge."""

import fcntl
import json
import re
import selectors
import signal
import subprocess
import time
from contextlib import contextmanager
from pathlib import Path
from urllib.parse import urlsplit

from .. import accounts
from . import global_cli
from .materials import fingerprint
from .sync import atomic
from .transport import SCOPES, Problem

DOC = ("docx:document:readonly",)
EXPORT = ("docs:document:export", "docs:permission.member:auth")
WIKI = ("wiki:node:retrieve",)
MEETING = ("vc:meeting.meetingevent:read", "vc:note:read", *DOC)
PURPOSES = {
    "account": (),
    "chat": SCOPES,
    "documents": ("search:docs:read",),
    "document": DOC,
    "wiki": (*DOC, *WIKI),
    "export": (*DOC, *EXPORT),
    "wikiExport": (*DOC, *WIKI, *EXPORT),
    "meetings": ("vc:meeting.search:read",),
    "meeting": (*MEETING, "vc:record:readonly", "minutes:minutes.artifacts:read"),
    "meetingExport": (*MEETING, *EXPORT),
    "summaryExport": (
        "vc:meeting.meetingevent:read",
        "vc:note:read",
        "vc:record:readonly",
        "minutes:minutes.artifacts:read",
        "docs:permission.member:auth",
    ),
}
EQUIVALENTS = {
    "vc:meeting.meetingevent:read": {"vc:meeting:readonly"},
    "wiki:node:retrieve": {"wiki:node:read", "wiki:wiki:readonly", "wiki:wiki"},
    "docs:permission.member:auth": {"drive:drive", "docs:doc", "wiki:wiki"},
}


def page(url, stage):
    hosts = (
        ("accounts.feishu.cn", "accounts.larksuite.com")
        if stage == "login"
        else ("feishu.cn", "larksuite.com")
    )
    if (
        not isinstance(url, str)
        or len(url) > 8192
        or re.search(r"[\s\\\x00-\x1f]", url)
    ):
        raise Problem("feishu_browser")
    try:
        parsed = urlsplit(url)
    except ValueError:
        raise Problem("feishu_browser") from None
    if parsed.scheme != "https" or not re.fullmatch(r"[a-zA-Z0-9.-]+", parsed.netloc):
        raise Problem("feishu_browser")
    if not any(
        parsed.hostname == h or parsed.hostname.endswith("." + h) for h in hosts
    ):
        raise Problem("feishu_browser")
    return {"phase": stage, "page": url}


def run(binary, args, *, setup_progress=None, timeout=20):
    # Capture CLI output, including device prompts. Only a validated URL may
    # leave this process; the CLI owns token storage and refresh.
    with subprocess.Popen(
        [binary, *args],
        cwd=Path.home(),
        env=global_cli.environment(),
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    ) as child:
        try:
            output, diagnostics = bytearray(), bytearray()
            deadline = time.monotonic() + timeout
            with selectors.DefaultSelector() as reader:
                reader.register(child.stdout, selectors.EVENT_READ, output)
                reader.register(child.stderr, selectors.EVENT_READ, diagnostics)
                while reader.get_map():
                    remaining = deadline - time.monotonic()
                    if remaining <= 0 or not (events := reader.select(remaining)):
                        raise Problem("timeout")
                    for key, _ in events:
                        chunk = key.fileobj.read1(8192)
                        if not chunk:
                            reader.unregister(key.fileobj)
                            continue
                        key.data.extend(chunk)
                        if len(output) + len(diagnostics) > 2_097_152:
                            raise Problem("cli_incompatible")
                        if setup_progress:
                            for match in re.findall(
                                rb"https://[^\s\x1b]+(?=[\s\x1b])", key.data[-8192:]
                            ):
                                try:
                                    event = page(match.decode(), "setup")
                                except (ValueError, Problem):
                                    continue
                                setup_progress(event)
                                setup_progress = None
                                break
            child.wait(timeout=max(0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            raise Problem("timeout") from None
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
    if args[:2] == ["config", "init"]:
        if child.returncode:
            raise Problem("cli_setup_failed")
        return
    raw = (output.strip() or diagnostics).decode(errors="replace").strip()
    if "login" in args:
        raw = re.sub(r"^(?:\[lark-cli\][^\n]*\n)+", "", raw)
    try:
        result = json.loads(raw)
    except ValueError:
        if not child.returncode and "--device-code" in args:
            return  # Re-read auth status after polling, even for text-only clients.
        raise Problem(
            "cli_setup_failed" if child.returncode else "cli_incompatible"
        ) from None
    if not isinstance(result, dict):
        if (
            args == ["profile", "list"]
            and not child.returncode
            and isinstance(result, list)
        ):
            return result
        raise Problem("cli_incompatible")
    if child.returncode or result.get("ok") is False:
        error = result.get("error") or {}
        kind = error.get("subtype")
        if kind == "not_configured" and args == ["profile", "list"]:
            return []
        if (
            kind in {"app_scope_not_applied", "missing_scope", "invalid_scope"}
            or str(error.get("code")) == "99991679"
        ):
            raise Problem("missing_scope")
        raise Problem("cli_setup_failed")
    return result


def inspect(binary, home, request):
    required = PURPOSES[request["purpose"]]
    current = None
    if (
        not (home / "use-token").exists()
        and not (home / global_cli.DISCONNECTED).exists()
    ):
        current = global_cli.binding(home)
    all_profiles = run(binary, ["profile", "list"])
    if not isinstance(all_profiles, list):
        raise Problem("cli_incompatible")
    profiles = {
        p["name"]: p
        for p in all_profiles
        if p.get("brand") == "feishu" and p.get("name")
    }
    profile = request.get("profile") or (current or {}).get("profile")
    if not profile:
        profile = next(
            (key for key, p in profiles.items() if p.get("effective")),
            next(iter(profiles), ""),
        )
    info = {
        "profiles": list(profiles),
        "profile": profile,
        "bound": bool(current and current["profile"] == profile),
        "missing": list(required),
    }
    if not profiles and not current:
        # --name updates a profile if the name already exists (including Lark).
        base = "jarvis-" + accounts.active if accounts.active else "jarvis"
        occupied = {p.get("name") for p in all_profiles}
        candidate = base
        while candidate in occupied:
            candidate += "-feishu"
        if request["purpose"] == "account":
            info["missing"] = list(DOC)
        return dict(info, state="setup", profile=candidate), set()
    if profile not in profiles:
        return dict(info, state="changed"), set()
    config = run(binary, ["--profile", profile, "auth", "status", "--json"])
    app = config.get("appId")
    if not app or config.get("brand") != "feishu" or app != profiles[profile]["appId"]:
        raise Problem("account_changed")
    user = config.get("identities", {}).get("user") or {}
    uid = user.get("openId")
    info.update(appID=app, name=user.get("userName") or "", stamp=fingerprint(app, uid))
    path = home / "settings.json"
    settings = json.loads(path.read_bytes()) if path.is_file() else None
    for prior in (current, settings):
        if prior and (app != prior["app"] or uid and uid != prior["user"]):
            return dict(info, state="changed"), set()
    if uid and request.get("account") and request["account"] != info["stamp"]:
        return dict(info, state="changed"), set()
    grants = set(str(user.get("scope") or "").replace(",", " ").split())
    missing = [
        s
        for s in required
        if s not in grants and not grants.intersection(EQUIVALENTS.get(s, ()))
    ]
    ready = (
        uid
        and user.get("available")
        and user.get("tokenStatus") not in ("expired", "invalid")
    )
    if request["purpose"] == "account":
        # Binding an existing login is independent of chat access. Never call
        # auth login with an empty scope (the CLI default requests all domains).
        # Start a fresh login with Docx read only, or renew the existing grants.
        if not ready and not grants:
            missing = list(DOC)
        info["chatMissing"] = [scope for scope in SCOPES if scope not in grants]
    state = ("permission" if missing else "ready") if ready else "login"
    return dict(info, state=state, missing=missing), grants


def connect(binary, home, request, progress):
    info, granted = inspect(binary, home, request)
    if info["state"] == "changed" or request.get("stamp") != info.get("stamp"):
        raise Problem("account_changed")
    if info["state"] == "setup":
        profile = info["profile"]
        run(
            binary,
            [
                "config",
                "init",
                "--new",
                "--name",
                profile,
                "--brand",
                "feishu",
                "--lang",
                "zh",
            ],
            setup_progress=progress,
            timeout=610,
        )
        request = dict(request, profile=profile)
        info, granted = inspect(binary, home, request)
    if info["state"] in ("permission", "login"):
        # Device login replaces the stored grant. Preserve scopes used by other apps.
        scopes = sorted(granted.union(info["missing"]))
        if not scopes:
            raise Problem("invalid_scope")
        login = ["--profile", info["profile"], "auth", "login"]
        result = run(
            binary, [*login, "--scope", " ".join(scopes), "--no-wait", "--json"]
        )
        code = result.get("device_code")
        if not isinstance(code, str) or not code:
            raise Problem("cli_incompatible")
        progress(page(result.get("verification_url"), "login"))
        run(binary, [*login, "--device-code", code, "--json"], timeout=610)
        after, _ = inspect(binary, home, request)
        if after.get("appID") != info["appID"] or (
            info["state"] == "permission" and after.get("stamp") != info["stamp"]
        ):
            raise Problem("account_changed")
        info = after
    if info["state"] == "changed":
        raise Problem("account_changed")
    if info["state"] != "ready":
        raise Problem(
            "missing_scope" if info["state"] == "permission" else "login_required"
        )
    # A new login must show its actual identity before we replace an OAuth binding.
    if request.get("stamp") != info["stamp"]:
        return info
    identity = run(binary, ["--profile", info["profile"], "whoami", "--as", "user"])
    uid = (identity.get("onBehalfOf") or {}).get("openId")
    if (
        not uid
        or identity.get("brand") != "feishu"
        or identity.get("identity") != "user"
        or fingerprint(identity.get("appId"), uid) != info["stamp"]
    ):
        raise Problem("account_changed")
    with exclusive(home.parent / "setup.lock"), exclusive(home / "sync.lock"):
        # No other setup or sync may change the saved account while we commit.
        saved = home / "settings.json"
        if saved.is_file():
            settings = json.loads(saved.read_bytes())
            if (settings["app"], settings["user"]) != (info["appID"], uid):
                raise Problem("account_changed")
        atomic(
            home / global_cli.BINDING,
            {"profile": info["profile"], "app": info["appID"], "user": uid},
        )
        (home / global_cli.DISCONNECTED).unlink(missing_ok=True)
        (home / "use-token").unlink(missing_ok=True)
    return dict(info, bound=True, state="connected")


@contextmanager
def exclusive(path):
    with path.open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Problem("sync_busy") from None
        yield


def handle(request, home, progress):
    op = request["operation"]
    if request.get("purpose") not in PURPOSES:
        raise Problem("invalid_request")
    if op == "feishu_cli_status":
        binary, version = global_cli.resolve()
        info, _ = inspect(binary, home, request)
        return {"feishu": dict(info, version=version)}
    # All slots share the external CLI. Don't hold Jarvis's setup.lock across
    # a browser prompt or allow two device flows to replace each other's grant.
    lock_path = Path.home() / "Library/Application Support/Jarvis/feishu-device.lock"
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    with exclusive(lock_path):
        if op == "feishu_cli_disconnect":
            with exclusive(home.parent / "setup.lock"), exclusive(home / "sync.lock"):
                if (home / "use-token").exists() or not (
                    home / global_cli.BINDING
                ).exists():
                    raise Problem("account_changed")
                (home / global_cli.DISCONNECTED).touch(mode=0o600)
                (home / global_cli.BINDING).unlink()
            return {"feishu": {"state": "disconnected"}}
        if op == "feishu_cli_install":
            from . import installer

            installer.install()
            binary, version = global_cli.resolve()
            info, _ = inspect(binary, home, request)
            # Only a fresh setup may open the browser here. An existing profile
            # must be shown before any grant changes or account binding.
            if info["state"] == "setup":
                info = connect(binary, home, request, progress)
            return {"feishu": dict(info, version=version)}
        if op != "feishu_cli_connect":
            raise Problem("invalid_request")
        binary, version = global_cli.resolve()
        info = connect(binary, home, request, progress)
        return {"feishu": dict(info, version=version)}


def stream(request, home, output):
    def cancelled(*_):
        raise SystemExit(130)

    signal.signal(signal.SIGTERM, cancelled)

    def emit(event):
        print(json.dumps(event), file=output, flush=True)

    return handle(request, home, emit)
