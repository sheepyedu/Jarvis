"""Zoom user OAuth with PKCE, fixed loopback listener, no client secret."""

import base64
import fcntl
import hashlib
import secrets
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlencode, urlsplit

import requests

from .. import auth
from ..core import ROOT, Store

PORT = 56329
CALLBACK = f"http://127.0.0.1:{PORT}/zoom/callback"
TOKEN = "https://zoom.us/oauth/token"
MEETINGS = "meeting:read:list_meetings"
CHAT = {"team_chat:read:list_user_sessions", "team_chat:read:list_user_messages"}
ALLOWED = {MEETINGS, "user:read:user", *CHAT}


def challenge(verifier):
    return (
        base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
        .decode()
        .rstrip("=")
    )


def exchange(client, fields):
    r = requests.post(
        TOKEN,
        data={"client_id": client, **fields},
        timeout=(10, 30),
        allow_redirects=False,
    )
    if r.status_code != 200:
        raise RuntimeError("zoom_token_" + str(r.status_code))
    data = r.json()
    permissions = set(data.get("scope", "").split())
    if (
        not permissions
        or permissions - ALLOWED
        or not {MEETINGS, "user:read:user"} <= permissions
    ):
        raise RuntimeError("zoom_scope_mismatch")
    return {
        "client": client,
        "access": data["access_token"],
        "refresh": data["refresh_token"],
        "expires": time.time() + int(data["expires_in"]),
        "scopes": sorted(permissions),
    }


def get_credentials(profile, *, force_refresh=False):
    name = auth.key("zoom", profile)
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (ROOT / (name.replace(":", "-") + ".lock")).open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        credentials = auth.load("zoom", profile)
        if force_refresh or credentials["expires"] < time.time() + 90:
            credentials = exchange(
                credentials["client"],
                {
                    "grant_type": "refresh_token",
                    "refresh_token": credentials["refresh"],
                },
            )
            auth.save("zoom", profile, credentials)
        return credentials


def callback(path, expected):
    u = urlsplit(path)
    if u.path != "/zoom/callback":
        return None
    q = parse_qs(u.query)
    if not secrets.compare_digest(q.get("state", [""])[0].encode(), expected.encode()):
        return None
    return q.get("code", [""])[0]


def login(profile, client, manual=False):
    from . import Zoom

    db = Store()
    name = auth.key("zoom", profile)
    state = secrets.token_urlsafe(32)
    verifier = secrets.token_urlsafe(56)
    start_path = "/zoom/start/" + secrets.token_urlsafe(20)

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def setup(self):
            self.request.settimeout(6)
            super().setup()

        def do_GET(self):
            if self.headers.get("Host") != f"127.0.0.1:{PORT}":
                return self.send_error(403)
            if self.path == start_path:
                self.send_response(302)
                self.send_header("Location", url)
                self.send_header("Cache-Control", "no-store")
                self.send_header("Referrer-Policy", "no-referrer")
                self.end_headers()
                return
            code = callback(self.path, state)
            if code is None:
                return self.send_error(403)
            self.server.code = code
            self.send_response(200)
            self.send_header("Content-Type", "text/html;charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            zh = self.headers.get("Accept-Language", "").lower().startswith("zh")
            title = "奇异点 · Zoom" if zh else "Oddot · Zoom"
            message = (
                "奇异点已收到 Zoom 授权响应，请查看应用中的验证结果。"
                if zh
                else "Oddot received the Zoom authorization response. Return to the app to check the result."
            )
            self.wfile.write(
                f'<title>{title}</title><script>history.replaceState(null,"","/done")</script>{message}'.encode()
            )

    with HTTPServer(("127.0.0.1", PORT), Handler) as server:
        server.timeout = 2
        end = time.monotonic() + 480
        url = "https://zoom.us/oauth/authorize?" + urlencode(
            {
                "response_type": "code",
                "client_id": client,
                "redirect_uri": CALLBACK,
                "code_challenge": challenge(verifier),
                "code_challenge_method": "S256",
                "state": state,
            }
        )
        start_url = f"http://127.0.0.1:{PORT}{start_path}"
        if manual:
            print(start_url, flush=True)
        elif not webbrowser.open(start_url, new=2):
            raise RuntimeError("zoom_browser")
        while not hasattr(server, "code"):
            if time.monotonic() > end:
                raise TimeoutError()
            server.handle_request()
        if not server.code:
            raise RuntimeError("zoom_denied")
        creds = exchange(
            client,
            {
                "grant_type": "authorization_code",
                "code": server.code,
                "redirect_uri": CALLBACK,
                "code_verifier": verifier,
            },
        )
    db.check_account(name, Zoom(creds).identity())
    auth.save("zoom", profile, creds)
    return {"source": name, "scope": creds["scopes"], "saved": True}
