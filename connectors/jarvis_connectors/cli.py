"""CLI boundary. Never write credentials, mail bodies or URLs to diagnostic logs."""

import argparse
import getpass
import json
import sys
from pathlib import Path

from . import auth
from .catalog import BROWSER, GITHUB, MESSAGES, SOURCES, WHATSAPP, X
from .core import ROOT, Store, reason
from .gmail import Gmail, GmailImap
from .mac.commands import DESCRIPTORS
from .mail import Eml, Imap
from .notion import Notion

KINDS = list(SOURCES)


def connect(kind, profile="default", path=None):
    if kind == "gmail":
        creds = auth.load("gmail", profile)
        if creds.get("mode") == "imap":
            return GmailImap(
                creds["user"],
                creds["password"],
                creds.get("folder", "INBOX"),
                creds.get("port", 993),
                creds.get("host", "imap.gmail.com"),
            )
        return Gmail(auth.gmail_token(profile))
    if kind == "notion":
        return Notion(**auth.load(kind, profile))
    if kind == "imap":
        return Imap(**auth.load(kind, profile))
    if kind == "eml" and path:
        return Eml(path)
    raise ValueError("path")


def args():
    parser = argparse.ArgumentParser(prog="jarvis-connect")
    ops = parser.add_subparsers(dest="op", required=True)
    ops.add_parser("status")
    ops.add_parser("jarvis", help="MemoraX Work 连接器 · unified macOS reader")
    for kind in ("orca", "antigravity", "claude", "local-agents"):
        ops.add_parser(
            kind, help=f"Local agent references. Run jarvis-connect {kind} --help"
        )
    ops.add_parser(
        "codex", help="Codex and Orca references. Run jarvis-connect codex --help"
    )
    ops.add_parser(
        "codex-remote",
        help="Remote SSH Codex transcripts and file references. Run jarvis-connect codex-remote --help",
    )
    ops.add_parser("tencent-meeting", help="Personal Tencent Meeting local sources")
    for kind in DESCRIPTORS:
        ops.add_parser(kind, help=f"Local Mac data. Run jarvis-connect {kind} --help")
    ops.add_parser("describe")
    ops.add_parser(
        "wechat",
        help="Query a local WeChat reader or export. Run jarvis-connect wechat --help",
    )
    ops.add_parser(
        "zoom", help="Zoom read-only sources. Run jarvis-connect zoom --help"
    )
    ops.add_parser(
        "whatsapp", help="WhatsApp for Mac. Run jarvis-connect whatsapp --help"
    )
    ops.add_parser("x", help="X local archive. Run jarvis-connect x --help")
    ops.add_parser("github", help="GitHub activity. Run jarvis-connect github --help")
    ops.add_parser(
        "browser", help="Local browser history. Run jarvis-connect browser --help"
    )
    ops.add_parser(
        "messages", help="Apple Messages. Run jarvis-connect messages --help"
    )
    ops.add_parser(
        "feishu",
        help="Feishu history and background service. Run jarvis-connect feishu --help",
    )
    for op in ("login", "sync", "probe", "search", "get", "disconnect", "purge"):
        p = ops.add_parser(op)
        p.add_argument(
            "kind",
            choices=[k for k in KINDS if k != "eml"]
            if op in ("login", "disconnect")
            else KINDS,
        )
        p.add_argument("--profile", default="default")
        if op == "login":
            p.add_argument("--client", type=Path, default=ROOT / "google.json")
            p.add_argument("--form", action="store_true")
            p.add_argument("--host")
            p.add_argument("--port", type=int, default=993)
            p.add_argument("--folder", default="INBOX")
            p.add_argument("--user")
        if op in ("sync", "probe"):
            p.add_argument("--path", type=Path)
        if op == "sync":
            p.add_argument("--full", action="store_true")
            p.add_argument("--limit", type=int)
        if op == "search":
            p.add_argument("--keyword", default="")
            p.add_argument("--limit", type=int, default=10)
        if op == "get":
            p.add_argument("id")
        if op == "purge":
            p.add_argument("--confirm", action="store_true", required=True)
    a = parser.parse_args()
    if getattr(a, "limit", None) is not None and not 1 <= a.limit <= 10000:
        parser.error("limit: 1..10000")
    if a.op == "login" and a.form and a.kind != "notion":
        parser.error("--form is only available for Notion")
    if a.op == "login" and a.kind == "imap" and not (a.host and a.user):
        parser.error("imap requires --host --user")
    if a.op in ("sync", "probe") and a.kind == "eml" and not a.path:
        parser.error("eml requires --path")
    return a


def run(a):
    if a.op == "describe":
        from .codex import DESCRIPTOR as CODEX
        from .codex_remote import DESCRIPTOR as CODEX_REMOTE
        from .feishu.transport import SCOPES as FEISHU_SCOPES
        from .jarvis import DESCRIPTOR as JARVIS
        from .local_agents import DESCRIPTORS as LOCAL_AGENTS
        from .tencent_meeting import DESCRIPTOR as TENCENT
        from .wechat import DESCRIPTOR as WECHAT

        return {
            "version": 1,
            "groups": {"jarvis": JARVIS},
            "optional_packages": {"wechat": {**WECHAT, "import": "Jarvis-WeChat.zip"}},
            "native_sources": {
                "wecom": {
                    "auth": "wecom_bot_qr",
                    "entry": "MemoraX Work > Connectors > WeCom",
                    "read_only": True,
                    "fields": [{"name":"scope","control":"multi_select","required":True,
                                "values":["todo","calendar","meeting","docs","sessions"]}],
                    "permissions": ["selected_bot_read_scopes"],
                    "message_bodies": False,
                    "reference": "jarvis_connectors/wecom/ONBOARDING.md",
                },
            },
            "sources": {
                **SOURCES,
                **DESCRIPTORS,
                "feishu": {
                    "auth": "browser_oauth",
                    "auth_options": ["browser_oauth", "user_access_token", "existing_official_cli"],
                    "oauth_fields": ["app_id", "app_secret"],
                    "oauth_refresh_scope": "offline_access",
                    "command": ["jarvis-connect", "feishu"],
                    "permissions": list(FEISHU_SCOPES),
                    "fields": [
                        {"name": "organization", "control": "select"},
                        {"name": "include", "control": "chat_multi_select_or_all"},
                        {"name": "exclude", "control": "chat_multi_select"},
                    ],
                    "reference": "jarvis_connectors/feishu/ONBOARDING.md",
                },
                "just-press-record": {
                    "auth": "icloud_codex_native_audio",
                    "permissions": ["recording_folder", "codex_audio_consent"],
                    "command": ["jarvis-connect", "just-press-record"],
                    "fields": [{"name": "folder", "control": "directory"}],
                    "reference": "jarvis_connectors/just_press_record/ONBOARDING.md",
                },
                "jarvis-pulse": {
                    "auth": "icloud_codex_native_audio",
                    "permissions": ["recording_folder", "codex_audio_consent"],
                    "command": ["jarvis-connect", "jarvis-pulse"],
                    "fields": [{"name": "folder", "control": "directory"}],
                    "reference": "jarvis_connectors/jarvis_pulse/ONBOARDING.md",
                },
                "messages": MESSAGES,
                "codex": CODEX,
                "codex-remote": CODEX_REMOTE,
                **LOCAL_AGENTS,
                "whatsapp": WHATSAPP,
                "tencent-meeting": TENCENT,
                "browser": BROWSER,
                "github": GITHUB,
                "zoom": {
                    "auth": "oauth_pkce_or_local",
                    "command": ["jarvis-connect", "zoom"],
                    "fields": [
                        {"name": "chat", "control": "toggle", "default": False},
                        {"name": "folder", "control": "directory"},
                        {"name": "usage", "control": "toggle", "default": False},
                        {"name": "calendar", "control": "toggle", "default": False},
                        {
                            "name": "days",
                            "control": "integer",
                            "default": 30,
                            "min": 1,
                            "max": 30,
                        },
                    ],
                    "permissions": ["user:read:user", "meeting:read:list_meetings"],
                    "optional_permissions": [
                        "team_chat:read:list_user_sessions",
                        "team_chat:read:list_user_messages",
                    ],
                },
                "x": X,
            },
        }
    db = Store()
    if a.op == "status":
        # Retired mailbox snapshots stay untouched until the owner opts into migration.
        return [row for row in db.status() if not row["source"].startswith("ncepu:")]
    k, p = a.kind, a.profile
    name = auth.key(k, p)
    if a.op == "login":
        if k == "gmail":
            auth.gmail_login(a.client, p)
        elif k == "notion":
            (auth.notion_form if a.form else auth.notion_login)(p)
        else:
            data = {
                "host": a.host,
                "user": a.user,
                "port": a.port,
                "folder": a.folder,
                "password": getpass.getpass("IMAP app password: "),
            }
            reader = Imap(**data)
            db.check_account(name, reader.identity())
            list(reader.items(1, {}))
            auth.save(k, p, data)
        return {"source": name, "credentials_saved": True}
    if a.op == "probe":
        source = connect(k, p, a.path)
        db.check_account(name, source.identity())
        sample = list(source.items(1, {}))
        return {
            "source": name,
            "accessible": True,
            "sample_count": len(sample),
            "has_text": any(i.body for i in sample),
            "partial": any(i.meta.get("partial") for i in sample),
        }
    if a.op == "sync":
        size = next(
            (row["window"] for row in db.status() if row["source"] == name), None
        )
        return db.sync(
            name,
            connect(k, p, a.path),
            a.limit or size or SOURCES[k].get("default_limit", 20),
            a.full,
        )
    if a.op == "search":
        result = []
        for row in db.search(name, a.keyword, a.limit):
            body = row.pop("body")
            at = max(0, body.lower().find(a.keyword.lower()) - 40)
            row["excerpt"] = body[at : at + 170]
            row["partial"] = row.pop("meta").get("partial", False)
            result.append(row)
        return result
    if a.op == "get":
        return next(db.search(name, record_id=a.id), None)
    if a.op == "disconnect":
        auth.disconnect(k, p)
        return {"source": name, "credentials_removed": True}
    db.purge(name)
    return {"source": name, "cache_removed": True}


def main():
    if sys.argv[1:2] == ["just-press-record"]:
        from .just_press_record import main as recordings

        return recordings(sys.argv[2:])
    if sys.argv[1:2] == ["jarvis-pulse"]:
        from .jarvis_pulse import main as pulse_recordings

        return pulse_recordings(sys.argv[2:])
    if sys.argv[1:2] == ["jarvis"]:
        from .jarvis.service import main as jarvis_main

        return jarvis_main(sys.argv[2:])
    if len(sys.argv) > 1 and sys.argv[1] in (
        "orca",
        "antigravity",
        "claude",
        "local-agents",
    ):
        from .local_agents.__main__ import main as local_main

        return local_main(sys.argv[2:], sys.argv[1])
    if sys.argv[1:2] == ["codex"]:
        from .codex.__main__ import main as codex_main

        return codex_main(sys.argv[2:])
    if sys.argv[1:2] == ["codex-remote"]:
        from .codex_remote.__main__ import main as codex_remote_main

        return codex_remote_main(sys.argv[2:])
    if sys.argv[1:2] == ["tencent-meeting"]:
        from .tencent_meeting.__main__ import main as tencent_main

        return tencent_main(sys.argv[2:])
    if sys.argv[1:2] == ["wechat"]:
        from .wechat import main as wechat_main

        return wechat_main(sys.argv[2:])
    if sys.argv[1:2] == ["whatsapp"]:
        from .whatsapp.__main__ import main as whatsapp_main

        return whatsapp_main(sys.argv[2:])
    if sys.argv[1:2] == ["zoom"]:
        from .zoom.__main__ import main as zoom_main

        return zoom_main(sys.argv[2:])

    if sys.argv[1:2] == ["x"]:
        from .x.__main__ import main as x_main

        return x_main(sys.argv[2:])
    if sys.argv[1:2] == ["github"]:
        from .github.__main__ import main as github_main

        return github_main(sys.argv[2:])
    if len(sys.argv) > 1 and sys.argv[1] in DESCRIPTORS:
        from .mac.commands import main as mac_main

        return mac_main(sys.argv[1], sys.argv[2:])

    if sys.argv[1:2] == ["browser"]:
        from .browser.__main__ import main as browser_main

        return browser_main(sys.argv[2:])
    if sys.argv[1:2] == ["messages"]:
        from .messages.__main__ import main as messages_main

        return messages_main(sys.argv[2:])
    if sys.argv[1:2] == ["feishu"]:
        from .feishu.__main__ import main as feishu_main

        return feishu_main(sys.argv[2:])
    a = args()
    try:
        print(json.dumps(run(a), ensure_ascii=False))
    except Exception as e:  # noqa: BLE001 - keep provider secrets out of CLI errors
        print(json.dumps({"error": reason(e)}), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
