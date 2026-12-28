"""PKCE sign-in for Windows providers. Only the Electron vault saves refresh tokens."""

from __future__ import annotations

import base64
import hashlib
import json
import secrets
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlencode, urlsplit

import requests

PROVIDERS = {
    "zoom": (56329, "https://zoom.us/oauth/authorize", "https://zoom.us/oauth/token"),
    "feishu": (
        56330,
        "https://accounts.feishu.cn/open-apis/authen/v1/authorize",
        "https://open.feishu.cn/open-apis/authen/v2/oauth/token",
    ),
}
MEETINGS = {"meeting:read:list_meetings", "user:read:user"}
CHAT = {"team_chat:read:list_user_sessions", "team_chat:read:list_user_messages"}


def challenge(value):
    return (
        base64.urlsafe_b64encode(hashlib.sha256(value.encode()).digest())
        .decode()
        .rstrip("=")
    )


def callback(raw, path, state):
    parsed = urlsplit(raw)
    if parsed.path != path:
        return None
    data = parse_qs(parsed.query)
    values = data.get("state", [])
    if len(values) != 1 or not secrets.compare_digest(
        values[0].encode(), state.encode()
    ):
        return None
    codes = data.get("code", [])
    return codes[0] if len(codes) == 1 and "error" not in data else ""


def authorize(kind, app, redirect, verifier, scopes, opener):
    port, url, _ = PROVIDERS[kind]
    label = f"127.0.0.1:{port}"
    state = secrets.token_urlsafe(32)
    start = "/start/" + secrets.token_urlsafe(20)
    params = {
        "client_id": app,
        "response_type": "code",
        "redirect_uri": redirect,
        "code_challenge_method": "S256",
        "code_challenge": challenge(verifier),
        "state": state,
    }
    if kind == "feishu":
        params["scope"] = " ".join([*scopes, "offline_access"])
    target = url + "?" + urlencode(params)

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def setup(self):
            self.request.settimeout(6)
            super().setup()

        def do_GET(self):
            if self.headers.get("Host") != label:
                return self.send_error(403)
            if self.path == start:
                self.send_response(302)
                self.send_header("Location", target)
            else:
                code = callback(self.path, urlsplit(redirect).path, state)
                if code is None:
                    return self.send_error(403)
                self.server.code = code
                self.send_response(200)
                self.send_header("Content-Type", "text/plain;charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            if self.path != start:
                self.wfile.write(b"Return to Jarvis to review the connection.")

    try:
        server = HTTPServer(("127.0.0.1", port), Handler)
    except OSError:
        raise RuntimeError("port_in_use") from None
    with server:
        server.timeout = 2
        if not opener("http://" + label + start):
            raise RuntimeError("auth")
        deadline = time.monotonic() + 480
        while not hasattr(server, "code"):
            if time.monotonic() > deadline:
                raise RuntimeError("auth_timeout")
            server.handle_request()
        if not server.code:
            raise RuntimeError("auth_denied")
        return server.code


def access(kind, cfg, vault, opener, scopes=()):
    if cfg.get("auth") != "oauth":
        return vault["token"]
    app = cfg["appId"]
    port, _, endpoint = PROVIDERS[kind]
    old = json.loads(vault["token"]) if vault.get("token") else {}
    if old.get("expires", 0) > time.time() + 120:
        return old["access"]
    fields = {"client_id": app}
    if kind == "feishu":
        fields["client_secret"] = vault["clientSecret"]
    if old:
        if not old.get("refresh"):
            raise RuntimeError("auth_expired")
        fields.update(grant_type="refresh_token", refresh_token=old["refresh"])
    else:
        verifier = secrets.token_urlsafe(56)
        redirect = f"http://127.0.0.1:{port}/{kind}/callback"
        code = authorize(kind, app, redirect, verifier, scopes, opener)
        fields.update(
            grant_type="authorization_code",
            code=code,
            redirect_uri=redirect,
            code_verifier=verifier,
        )
    kwargs = {"json": fields} if kind == "feishu" else {"data": fields}
    response = requests.post(
        endpoint, timeout=(10, 30), allow_redirects=False, **kwargs
    )
    if response.status_code != 200:
        raise RuntimeError("auth")
    data = response.json()
    if data.get("code", 0) != 0:
        raise RuntimeError("auth")
    body = data.get("data") or data
    if kind == "zoom":
        grants = set(body.get("scope", "").split())
        required = MEETINGS | (CHAT if cfg.get("scope") == "chat" else set())
        if not required <= grants or grants - (MEETINGS | CHAT):
            raise RuntimeError("zoom_scope")
    token = body.get("access_token")
    if not token:
        raise RuntimeError("auth")
    vault["token"] = json.dumps(
        {
            "access": token,
            "refresh": body.get("refresh_token") or old.get("refresh"),
            "expires": time.time() + int(body.get("expires_in", 3600)),
        }
    )
    return token
