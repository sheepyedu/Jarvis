"""Typed setup bridge. Read one bounded JSON request on stdin. No shell or raw provider output."""

import contextlib
import fcntl
import hashlib
import io
import json
import sqlite3
import sys
from pathlib import Path

from .. import accounts, auth
from ..core import Store, digest
from . import JOBS, LOCAL_PROVIDERS, ROOT, service

RANGES = {
    "messages",
    "whatsapp",
    "browser",
    "github",
    "feishu",
    "calendar",
    "jarvis",
    "x",
}
CLOUD = {"notion", "gmail", "zoom", "imap"}


def check(ok, code="invalid_selection"):
    if not ok:
        raise RuntimeError(code)


def row(key, label=None, detail=""):
    return {"id": key, "title": label or key, "detail": detail}


def fingerprint(obj):
    return hashlib.sha256(json.dumps(obj, sort_keys=True).encode()).hexdigest()


def settings(source):
    if source == "jarvis":
        return {"include": service.scheduled()}
    if source == "calendar":
        return Store().options("calendar:default")
    p = ROOT / source / "settings.json"
    return json.loads(p.read_bytes()) if p.exists() else {}


def social(source, token, appid):
    if source == "github":
        from ..github import GitHubConnector
        from ..github.api import UserTokenHTTP

        identity = GitHubConnector(transport=UserTokenHTTP(lambda: token)).probe()
        check(
            settings(source).get("uid", identity["id"]) == identity["id"],
            "account_changed",
        )
    else:
        from ..feishu.transport import UserTokenHTTP

        check(appid.startswith("cli_"), "invalid_app")
        app, uid, _ = UserTokenHTTP(appid, lambda: token).identity()
        cfg = settings(source)
        check(
            cfg.get("user", uid) == uid and cfg.get("app", app) == app,
            "account_changed",
        )
    folder = ROOT / source
    folder.mkdir(parents=True, mode=0o700, exist_ok=True)
    auth.save(source, "default", {"token": token, "app": appid})
    (folder / "use-token").touch(mode=0o600)


def local_inventory(source, client):
    """Normalize only errors from the explicitly selected local reader."""
    from ..messages import Problem

    try:
        identity = client.identity()
        return identity, client.discover()
    except PermissionError:
        raise RuntimeError("local_permission") from None
    except FileNotFoundError:
        raise RuntimeError(source + "_missing") from None
    except sqlite3.Error as exc:
        code = getattr(exc, "sqlite_errorcode", 0) & 255
        if code in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
            raise RuntimeError("sync_busy") from None
        if code in (sqlite3.SQLITE_AUTH, sqlite3.SQLITE_PERM):
            raise RuntimeError("local_permission") from None
        if code in (sqlite3.SQLITE_CORRUPT, sqlite3.SQLITE_NOTADB):
            raise RuntimeError("unsupported_store") from None
        raise RuntimeError(source + "_unavailable") from None
    except Problem as exc:
        if str(exc) != source + "_unavailable":
            raise
        # The existing readers deliberately hide low-level path errors. Check
        # metadata on their fixed source only, without opening another store.
        path = getattr(client, "source", None)
        if isinstance(path, Path):
            try:
                path.stat()
            except PermissionError:
                raise RuntimeError("local_permission") from None
            except FileNotFoundError:
                raise RuntimeError(source + "_missing") from None
            except OSError:
                pass
        raise


def inventory(s):
    cfg = settings(s)
    keys = cfg.get("include", [])
    rows = []
    who = ""
    identity = None
    if s == "jarvis":
        rows = [row(i) for i in JOBS if i != "local_agents"]
        folder = ROOT / "Accounts"
        if folder.is_dir() and not folder.is_symlink():
            rows.extend(row(p.name) for p in sorted(folder.iterdir()) if accounts.bound(ROOT, p.name))
        # A revoked profile can still be in the previous launchd job. Keep its
        # binding inactive and allow editing the remaining background sources.
        visible = {r["id"] for r in rows}
        keys = [k for k in keys if not accounts.batch_provider(k) or k in visible]
        # Legacy schedules are unchanged until the user saves a new selection.
        if "local_agents" in keys:
            keys = [k for k in keys if k != "local_agents"] + list(LOCAL_PROVIDERS)
    elif s == "calendar":
        from ..mac.native import calendar

        details = calendar("list")
        if "authorization" in details and details["authorization"] != "full":
            state = details["authorization"]
            if state not in ("not_determined", "denied", "write_only", "restricted"):
                state = "unavailable"
            raise RuntimeError("calendar_" + state)
        check(isinstance(details.get("calendars"), list), "calendar_unavailable")
        rows = [row(c["id"], c["name"]) for c in details["calendars"]]
    elif s == "x":
        rows = [row(i) for i in ("post", "reply", "like", "bookmark")]
        keys = [i for i in cfg.get("kinds", []) if i != "history"]
        who = cfg.get("account", "")
    elif s == "feishu":
        from ..feishu import FeishuConnector

        info = FeishuConnector().discover()
        check(
            cfg.get("user", info["user"]) == info["user"]
            and cfg.get("app", info["app"]) == info["app"],
            "account_changed",
        )
        identity = (info["app"], info["user"])
        who = info["name"]
        rows = [
            row(r["chat_id"], r["name"], r.get("chat_mode") or "")
            for r in info["chats"]
        ]
    elif s == "github":
        from ..github import GitHubConnector

        user, repos = GitHubConnector().api.discover()
        check(cfg.get("uid", user["id"]) == user["id"], "account_changed")
        identity = user["id"]
        who = user["login"]
        rows = [
            row(r["nameWithOwner"], detail="Private" if r["isPrivate"] else "Public")
            for r in repos.values()
        ]
        keys = [r["nameWithOwner"] for k, r in repos.items() if k in cfg.get("ids", [])]
        check(len(keys) == len(cfg.get("ids", [])), "missing_scope")
    else:
        from .reader import READERS

        client = READERS[s]()
        if s == "browser":
            result = client.discover()
            keys = cfg.get("profiles", [])
            rows = [row(i) for i in result]
        else:
            identity, result = local_inventory(s, client)
            rows = [
                row(i["chat_id"], i["chat"], i.get("services") or "") for i in result
            ]
    ids = {r["id"] for r in rows}
    # In the original Feishu format an explicit empty include list belonged to
    # an all-chats binding. Match FeishuConnector._sync without preselecting a
    # new connection or turning an incomplete configuration into a broad grant.
    legacy_feishu_all = (
        s == "feishu"
        and "scope" not in cfg
        and "all" not in cfg
        and cfg.get("include") == []
        and isinstance(cfg.get("exclude"), list)
        and bool(cfg.get("app"))
        and bool(cfg.get("user"))
    )
    dynamic = cfg.get("all", False) or cfg.get("scope") == "all" or keys == ["*"] or legacy_feishu_all
    if dynamic:
        keys = sorted(ids - set(cfg.get("exclude", [])))
    check(set(keys) <= ids, "missing_scope")
    return {
        "rows": rows,
        "selected": keys,
        "account": who,
        "revision": fingerprint([cfg, identity, accounts.active] if accounts.active else [cfg, identity]),
        "dynamic": dynamic,
    }


def schedule(old, chosen):
    # Keep any previous schedule recoverable if launchd rejects the replacement.
    if old == chosen and (
        not old or service.launch("print", service.DOMAIN + "/" + service.LABEL)
    ):
        return
    if chosen:
        service.preflight(chosen)
    if old:
        service.pause()
    if not chosen:
        return
    try:
        service.deploy(chosen)
    except Exception:
        if old:
            try:
                service.deploy(old)
            except Exception as exc:
                raise RuntimeError("restore_failed") from exc
        raise


def apply(s, d):
    cfg = settings(s)
    snapshot = inventory(s)
    check(settings(s) == cfg, "stale")
    check(d.get("revision") == snapshot["revision"], "stale")
    keys = d.get("selected", [])
    check(
        isinstance(keys, list) and all(type(i) == str and i and i != "*" for i in keys)
    )
    check(len(set(keys)) == len(keys) and (keys or s == "jarvis"))
    check(set(keys) <= {r["id"] for r in snapshot["rows"]}, "missing_scope")
    if s == "jarvis":
        schedule(cfg["include"], keys)
        return {}
    if s == "calendar":
        from ..mac.commands import parser, run

        run(s, parser(s).parse_args(["sync"] + ["--include=" + k for k in keys]))
        return {}
    if s == "x":
        from ..x import XConnector

        check(d.get("path"), "archive_required")
        return XConnector(ROOT / "x").bind_archive(d["account"].strip(), keys, Path(d["path"]))
    if s in {"feishu", "github"}:
        from ..feishu import FeishuConnector
        from ..github import GitHubConnector

        source = FeishuConnector() if s == "feishu" else GitHubConnector()
    else:
        from .reader import READERS

        source = READERS[s]()
    check(not (ROOT / s / "paused").exists(), "paused")
    # If the saved list is unchanged, avoid pruning the cache for a simple refresh.
    if set(keys) != set(snapshot["selected"]) or snapshot["dynamic"]:
        source.bind(
            include=keys, exclude=cfg.get("exclude", []) if s == "browser" else []
        )
    if s == "browser":
        from ..browser.engine import Problem, failure, profile_failure

        # The binding was already saved. Report the category of the failed read
        # so the user can retry this same selection without rebinding it.
        try:
            result = source.sync(background=True)
        except (Problem, sqlite3.Error, OSError, ValueError, OverflowError) as exc:
            code = failure(exc)
        else:
            check(not result.get("paused"), "paused")
            if not result.get("errors"):
                return {}
            code = profile_failure(result["errors"])
        if code == "history_permission":
            raise RuntimeError("browser_bound_permission")
        if code in (
            "sync_busy",
            "busy_journal",
            "history_changing",
            "snapshot_too_large",
            "deserialize_unavailable",
        ):
            raise RuntimeError("browser_bound_busy")
        if code in ("invalid_history", "invalid_snapshot", "unsupported_schema"):
            raise RuntimeError("browser_bound_format")
        raise RuntimeError("browser_bound_unavailable")
    try:
        result = source.sync()
        check(not result.get("errors") and not result.get("paused"), "partial")
    except Exception as exc:
        raise RuntimeError("bound_pending") from exc
    return {}


class _RecordingFolderStore(Store):
    """Allow one confirmed local snapshot replacement, never a cloud rebind."""

    def __init__(self, source, folder):
        super().__init__(ROOT / "connectors")
        self.name, prefix = {
            "zoom": ("zoom-local:default", "zoom-local:"),
            "tencent-meeting": ("tencent-meeting:default", "tencent-local:"),
        }[source]
        self.target = prefix + str(folder.resolve())
        self.original = self._current_account()

    def _current_account(self):
        with self.open() as db:
            row = db.execute(
                "SELECT account FROM state WHERE source=?", (self.name,)
            ).fetchone()
        return row[0] if row else None

    def check_account(self, name, identity):
        # Store.sync checks again under BEGIN IMMEDIATE. A concurrent rebind,
        # a redirected path or a different provider must fail before any swap.
        if (
            name != self.name
            or identity != self.target
            or self.original != self._current_account()
        ):
            raise RuntimeError("account_changed")
        return digest(identity)


def handle(d):
    s = d["source"]
    check(not accounts.active or accounts.provider == s, "invalid_request")
    op = d["operation"]
    if op == "inventory" and s in RANGES:
        return inventory(s)
    if op == "apply" and s in RANGES:
        return apply(s, d)
    if op == "disconnect" and s in CLOUD | {"feishu", "github"}:
        auth.disconnect(s, "default")
        if s in {"feishu", "github"}:
            # Don't silently fall back to another CLI identity after token removal.
            (ROOT / s / "use-token").touch(mode=0o600)
        return {}
    if op == "cli" and s in {"feishu", "github"}:
        (ROOT / s / "use-token").unlink(missing_ok=True)
        return {}
    if op == "token" and s in {"feishu", "github", "notion"}:
        token = d["secret"].strip()
        check(
            token and token.isascii() and not any(c.isspace() for c in token),
            "invalid_token",
        )
        if s == "notion":
            auth.save_notion("default", token)
        else:
            social(s, token, d.get("account", ""))
        return {}
    if op == "gmail_app" and s == "gmail":
        auth.gmail_app_password_login(d.get("account", ""), d.get("secret", ""), "default")
        return {}
    if op == "materials" and s == "feishu":
        from ..feishu import materials

        return materials.handle(d)
    if op == "feishu_oauth" and s == "feishu":
        from ..feishu import oauth as feishu_oauth

        options = {"material_kind": d["materialKind"]} if "materialKind" in d else {}
        feishu_oauth.login(d.get("account", "").strip(), d.get("secret", "").strip(), **options)
        return {}
    if op == "google" and s == "gmail":
        path = Path(d["path"])
        check(path.is_file() and path.stat().st_size <= 65536, "invalid_client")
        obj = json.loads(path.read_bytes()).get("installed", {})
        check(
            obj.get("client_id", "").endswith(".apps.googleusercontent.com")
            and obj.get("client_secret"),
            "invalid_client",
        )
        auth.gmail_login(path, "default")
        return {}
    if op == "zoom" and s == "zoom":
        from ..zoom.oauth import login

        login("default", d["account"].strip())
        return {}
    if op == "folder" and s in {"zoom", "tencent-meeting"}:
        from ..tencent_meeting import __main__ as tencent
        from ..zoom import __main__ as zoom

        p = Path(d["path"])
        check(
            p.is_absolute()
            and p.is_dir()
            and not p.is_symlink()
            and p.resolve() not in (Path.home().resolve(), Path("/")),
            "folder",
        )
        db = _RecordingFolderStore(s, p)
        options = db.options(db.name)
        m = zoom if s == "zoom" else tencent
        args = ["sync", "--folder", str(p)]
        if s == "zoom":
            args.append("--local")
        else:
            options = options.get("selection", {})
            if db.original and db.original != digest(db.target):
                args.append("--replace")
        for flag in ("calendar", "usage"):
            if options.get(flag) is True:
                args.append("--" + flag)
        m.run(m.parser().parse_args(args), db=db)
        return {}
    if op == "check" and s in CLOUD:
        from .silent import disable_prompts

        disable_prompts()
        auth.load(s, "default")
        return {}
    if op == "sync" and s in CLOUD:
        if s == "zoom":
            from ..zoom import __main__ as zoom

            days = d["days"]
            check(type(days) == int and 1 <= days <= 30)
            zoom.run(
                zoom.parser().parse_args(
                    ["sync", "--days", str(days)]
                    + (["--chat"] if d.get("chat") is True else [])
                )
            )
        else:
            from ..cli import connect

            db = Store()
            key = s + ":default"
            n = next((r["window"] for r in db.status() if r["source"] == key), 0)
            db.sync(key, connect(s), n or (20 if s == "notion" else 3), False)
        return {}
    raise RuntimeError("invalid_request")


def main():
    try:
        d = json.loads(sys.stdin.buffer.read(2097153))
        check(
            d.get("source") in RANGES | CLOUD | {"tencent-meeting"}, "invalid_request"
        )
        ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
        output = sys.stdout
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            if d["source"] == "feishu" and d["operation"].startswith("feishu_cli_"):
                from ..feishu import cli_setup

                check(not accounts.active or accounts.provider == "feishu", "invalid_request")
                data = cli_setup.stream(d, ROOT / "feishu", output)
            else:
                with (ROOT / "setup.lock").open("a") as f:
                    fcntl.flock(f, fcntl.LOCK_NB | fcntl.LOCK_EX)
                    data = handle(d)
        result = dict(ok=True, **data)
    except Exception as exc:  # noqa: BLE001 - never expose provider errors or tokens on this boundary
        allowed = {
            "invalid_request",
            "archive_required", "archive_empty", "archive_format", "archive_path",
            "missing_archive_account", "invalid_archive_account", "archive_too_large",
            "invalid_handle", "different_cache", "archive_no_category",
            "invalid_selection",
            "paused",
            "invalid_client",
            "invalid_token",
            "invalid_app",
            "imap_failed",
            "imap_login_rejected",
            "imap_address",
            "imap_password",
            "imap_host",
            "feishu_oauth_denied",
            "feishu_token_error",
            "feishu_browser",
            "export_forbidden",
            "permission_denied",
            "changed",
            "invalid_link",
            "no_notes",
            "too_large",
            "unsupported",
            "timeout",
            "request_failed",
            "port_busy",
            "folder",
            "missing_scope",
            "install_gh",
            "login_required",
            "install_cli_first",
            "cli_incompatible",
            "cli_install_failed",
            "cli_setup_failed",
            "not_connected",
            "invalid_scope",
            "not_configured",
            "scope_or_refresh_token",
            "restore_failed",
            "schedule_failed",
            "pause_legacy_first",
            "bind_first",
            "stale",
            "account_changed",
            "source_changed",
            "wrong_profile",
            "bound_pending",
            "confirm_scope_change",
            "http_401",
            "http_403",
            "http_429",
            "not_authorized",
            "unauthorized",
            "forbidden",
            "access_denied",
            "rate_limited",
            "resume_manual_first",
            "history_unavailable",
            "history_permission",
            "browser_bound_permission",
            "browser_bound_busy",
            "browser_bound_format",
            "browser_bound_unavailable",
            "messages_missing",
            "whatsapp_missing",
            "messages_unavailable",
            "whatsapp_unavailable",
            "local_permission",
            "unsupported_schema",
            "unsupported_store",
            "unknown_store",
            "calendar_not_determined",
            "calendar_denied",
            "calendar_write_only",
            "calendar_restricted",
            "calendar_unavailable",
            "sync_busy",
            "unknown_job",
        }
        code = str(exc) if str(exc) in allowed else type(exc).__name__
        result = {"ok": False, "error": code}
    print(json.dumps(result))
    return int(not result["ok"])
