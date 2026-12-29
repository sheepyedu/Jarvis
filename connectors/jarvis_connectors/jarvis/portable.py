"""Isolated entry point copied to Contents/Resources/run.py. No checkout imports."""

import contextlib
import io
import json
import os
import signal
import sys
from pathlib import Path

BASE = Path(__file__).resolve().parent


def unattended(argv):
    # Only fixed, already configured refresh operations can be started by DreamSync.
    if argv not in (
        ["sync", "gmail"],
        ["sync", "notion"],
        ["sync", "imap"],
        ["calendar", "sync"],
    ) and not (
        len(argv) in (4, 5)
        and argv[:3] == ["zoom", "sync", "--days"]
        and argv[3].isdigit()
        and 1 <= int(argv[3]) <= 30
        and argv[4:] in ([], ["--chat"])
    ):
        return 77
    from jarvis_connectors.jarvis.silent import disable_prompts

    try:
        disable_prompts()
    except RuntimeError:
        return 78
    from jarvis_connectors import cli

    stderr = io.StringIO()
    with contextlib.redirect_stderr(stderr), contextlib.redirect_stdout(io.StringIO()):
        status = cli.main()
    if not status:
        return 0
    try:
        error = json.loads(stderr.getvalue()).get("error")
    except (ValueError, AttributeError):
        return 70
    if error in (
        "not_connected",
        "imap_login_rejected",
        "http_401",
        "http_403",
        "KeyringLocked",
        "KeyringError",
        "account_changed",
        "scope_or_refresh_token",
        "RefreshError",
        "calendar_not_determined",
        "calendar_write_only",
        "calendar_denied",
        "calendar_restricted",
    ):
        return 79
    if error in (
        "ConnectionError",
        "SSLEOFError",
        "ConnectionResetError",
        "ConnectionAbortedError",
        "BrokenPipeError",
        "gaierror",
        "ConnectTimeout",
        "Timeout",
        "ReadTimeout",
        "TimeoutError",
        "TransportError",
        "http_429",
    ):
        return 69
    return 70


def main():
    os.umask(0o077)
    signal.signal(signal.SIGTERM, signal.SIG_DFL)
    if (
        not sys.flags.isolated
        or not sys.flags.no_site
        or Path(sys.prefix).resolve() != BASE / "python"
    ):
        return 77
    sys.path.insert(0, str(BASE / "modules"))
    sys.path.append(str(BASE / "dependencies"))
    import certifi

    os.environ["SSL_CERT_FILE"] = certifi.where()
    if sys.argv[1] == "--account":
        from jarvis_connectors import accounts

        if not accounts.select(sys.argv[2:]):
            return 64
        del sys.argv[1:3]
    mode = sys.argv[1]
    if mode == "dreaming":
        from jarvis_connectors.dreamhost.__main__ import main as dreaming

        return dreaming(sys.argv[2:])
    if mode in ("--setup", "--cli", "--imap-setup", "--sync", "batch", "timed"):
        from jarvis_connectors import auth

        # Explicit browser OAuth remains available. Keychain reads never start
        # an unlock or permission sheet from an interpreter, even in manual sync.
        try:
            auth.use_app_vault()
        except RuntimeError:
            return 78
    if mode == "--setup":
        from jarvis_connectors.jarvis.onboarding import main as setup

        return setup()
    if mode == "--x-receiver":
        del sys.argv[1]
        from jarvis_connectors.x.native import main as receive

        return receive()
    if mode == "self-check":
        import sqlite3
        import ssl

        import bs4
        import defusedxml
        import keyring
        import openpyxl
        from keyring.backends.macOS import Keyring

        from jarvis_connectors import (
            cli,
            codex,
            codex_remote,
            feishu,
            filter_gate,
            github,
            hooks,
            local_agents,
            tencent_meeting,
            zoom,
        )
        from jarvis_connectors.jarvis import JOBS

        assert (
            cli
            and sqlite3
            and ssl
            and Keyring
            and all(
                (
                    openpyxl,
                    bs4,
                    defusedxml,
                    keyring,
                    github,
                    feishu,
                    zoom,
                    codex,
                    codex_remote,
                    hooks,
                    filter_gate,
                    local_agents,
                    tencent_meeting,
                )
            )
        )
        print(
            json.dumps(
                {
                    "ok": True,
                    "result": {"version": "1.0.0", "jobs": JOBS, "portable": True},
                }
            )
        )
        return 0
    if mode == "--imap-setup":
        from jarvis_connectors import auth
        from jarvis_connectors.core import Store
        from jarvis_connectors.mail import Imap

        host, user, password = json.loads(sys.stdin.buffer.read(8192))
        imap = Imap(host, user, password)
        store = Store()
        store.check_account("imap:default", imap.identity())
        store.sync("imap:default", imap, 3)
        auth.save(
            "imap",
            "default",
            {
                "host": host,
                "user": user,
                "password": password,
                "port": 993,
                "folder": "INBOX",
            },
        )
        return 0
    if mode not in ("--cli", "--sync"):
        from jarvis_connectors.jarvis.reader import main as read

        return read()
    del sys.argv[1]
    args = sys.argv[1:]
    if mode == "--sync":
        return unattended(args)
    if args[:1] == ["x"] and args[1:2] in (["install"], ["check"], ["bind"], ["import-visible"]):
        print("Use Connectors → X to import your account ZIP.", file=sys.stderr)
        return 64
    if args[:1] == ["wechat"] and args[1:2] != ["probe"]:
        return 64
    if args[:2] in (["jarvis", "build"], ["calendar", "build"]):
        return 64
    if args[:1] in (["messages"], ["whatsapp"], ["browser"]):
        sys.argv.insert(1, "jarvis")
    if (
        len(args) >= 2
        and args[0]
        in {
            "feishu",
            "codex",
            "github",
            "local-agents",
            "claude",
            "antigravity",
            "orca",
        }
        and args[1] in {"deploy", "resume", "pause", "check-background"}
    ):
        print(
            "Use --cli jarvis deploy / pause / status to manage the shared schedule.",
            file=sys.stderr,
        )
        return 64
    from jarvis_connectors import cli

    return cli.main()


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # noqa: BLE001 - return only the error class
        print(json.dumps({"error": type(exc).__name__}), file=sys.stderr)
        sys.exit(70)
