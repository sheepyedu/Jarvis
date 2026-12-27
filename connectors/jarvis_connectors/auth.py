"""One account per profile, no tokens in SQLite, argv or logs."""

import getpass
import json
import re
import secrets
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs

import keyring
from google.auth.transport.requests import Request
from google.oauth2.credentials import Credentials
from google_auth_oauthlib.flow import InstalledAppFlow

from . import accounts
from .core import key

SCOPE = "https://www.googleapis.com/auth/gmail.readonly"
SERVICE = "local.jarvis.connectors.v1"
_vault = None


def use_app_vault():
    global _vault
    from keyring.backends.macOS import Keyring

    from .core import ROOT
    from .jarvis.silent import disable_prompts
    from .jarvis.vault import AppVault

    disable_prompts()
    _vault = AppVault(ROOT, Keyring())


def save(kind, profile, data):
    if _vault is not None:
        return _vault.save(kind, profile, data)
    keyring.set_password(SERVICE, key(kind, profile), json.dumps(data))


def load(kind, profile):
    if _vault is not None:
        return _vault.load(kind, profile)
    raw = keyring.get_password(SERVICE, key(kind, profile))
    if not raw:
        raise RuntimeError("not_connected")
    return json.loads(raw)


def disconnect(kind, profile):
    if _vault is not None:
        return _vault.disconnect(kind, profile)
    keyring.delete_password(SERVICE, key(kind, profile))


def gmail_login(path, profile):
    cfg = json.loads(Path(path).read_text())["installed"]
    cfg.update(
        auth_uri="https://accounts.google.com/o/oauth2/auth",
        token_uri="https://oauth2.googleapis.com/token",
    )
    flow = InstalledAppFlow.from_client_config(
        {"installed": cfg}, [SCOPE], autogenerate_code_verifier=True
    )
    creds = flow.run_local_server(
        host="127.0.0.1",
        port=0,
        timeout_seconds=480,
        prompt="select_account consent" if accounts.active else "consent",
        authorization_prompt_message=None,
        success_message="Oddot received the response. You can close this tab.",
    )
    if not creds.refresh_token or set(creds.granted_scopes or creds.scopes) != {SCOPE}:
        raise RuntimeError("scope_or_refresh_token")
    from .core import Store
    from .gmail import Gmail

    Store().check_account(key("gmail", profile), Gmail(creds.token).identity())
    save("gmail", profile, json.loads(creds.to_json()))


def gmail_app_password_login(email, password, profile="default"):
    from .core import Store
    from .gmail import GmailImap

    clean_email = (email or "").strip()
    clean_password = "".join((password or "").split())
    reader = GmailImap(clean_email, clean_password)
    Store().check_account(key("gmail", profile), reader.identity())
    list(reader.items(1, {}))
    save(
        "gmail",
        profile,
        {
            "mode": "imap",
            "host": reader.host,
            "user": reader.user,
            "password": reader.password,
            "port": reader.port,
            "folder": reader.folder,
        },
    )


def gmail_token(profile):
    c = Credentials.from_authorized_user_info(load("gmail", profile), [SCOPE])
    if not c.valid:
        c.refresh(Request())
        save("gmail", profile, json.loads(c.to_json()))
    return c.token


def save_notion(profile, token):
    from .core import Store
    from .notion import Notion

    Store().check_account(key("notion", profile), Notion(token).identity())
    save("notion", profile, {"token": token})


def notion_login(profile):
    save_notion(profile, getpass.getpass("Notion token: ").strip())


def notion_form(profile):
    """Single-use loopback form. Avoid passing secrets via shell or chat."""
    path = "/" + secrets.token_urlsafe(32)

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def reply(self, text):
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header(
                "Content-Security-Policy",
                "default-src 'none'; form-action 'self'; frame-ancestors 'none'",
            )
            self.end_headers()
            self.wfile.write(text.encode())

        def do_GET(self):
            if self.headers.get("Host") != host or self.path != path:
                return self.send_error(404)
            zh = self.headers.get("Accept-Language", "").lower().startswith("zh")
            title = "奇异点 · Notion" if zh else "Oddot · Notion"
            button = "保存到本机钥匙串" if zh else "Save to Keychain"
            self.reply(
                f"<h2>{title}</h2><form method=post autocomplete=off><label>Notion token <input type=password name=token autocomplete=off required></label><button>{button}</button></form>"
            )

        def do_POST(self):
            if (
                self.headers.get("Host") != host
                or self.headers.get("Origin") != "http://" + host
                or self.path != path
            ):
                return self.send_error(403)
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size < 4096:
                return self.send_error(400)
            token = (
                parse_qs(self.rfile.read(size).decode()).get("token", [""])[0].strip()
            )
            if not re.fullmatch(r"(?:ntn_|secret_)[\w.-]{20,}", token):
                return self.send_error(400)
            try:
                save_notion(profile, token)
            except Exception as exc:  # noqa: BLE001
                from .core import reason

                return self.send_error(400, reason(exc))
            self.reply(
                "已保存到本机钥匙串，可以关闭页面。"
                if self.headers.get("Accept-Language", "").lower().startswith("zh")
                else "Saved to Keychain. You can close this tab."
            )
            self.server.done = True

    with HTTPServer(("127.0.0.1", 0), Handler) as srv:
        host = "127.0.0.1:" + str(srv.server_port)
        srv.timeout = 2
        end = time.monotonic() + 480
        print("http://" + host + path, flush=True)
        while not getattr(srv, "done", False):
            if time.monotonic() > end:
                raise TimeoutError()
            srv.handle_request()
