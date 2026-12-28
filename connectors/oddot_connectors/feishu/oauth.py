"""Feishu user OAuth 2.0 with PKCE, loopback listener, and automatic refresh."""

import base64
import fcntl
import hashlib
import json
import secrets
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlencode, urlsplit

import requests

from .. import auth
from .transport import DEFAULT_HOME, SCOPES, Problem, UserTokenHTTP

PORT = 56330
CALLBACK = f"http://127.0.0.1:{PORT}/feishu/callback"
AUTHORIZE = "https://accounts.feishu.cn/open-apis/authen/v1/authorize"
TOKEN = "https://open.feishu.cn/open-apis/authen/v2/oauth/token"
OAUTH_SCOPES = (*SCOPES, "offline_access")


def challenge(verifier: str) -> str:
    return (
        base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
        .decode()
        .rstrip("=")
    )


def exchange(payload: dict) -> dict:
    try:
        r = requests.post(
            TOKEN,
            json=payload,
            headers={"Content-Type": "application/json; charset=utf-8"},
            timeout=(10, 30),
            allow_redirects=False,
        )
        data = r.json()
    except (requests.RequestException, ValueError):
        raise Problem("feishu_token_error") from None
    if r.status_code != 200 or not isinstance(data, dict):
        raise Problem("feishu_token_error")
    if data.get("code", 0) != 0:
        raise Problem("feishu_token_error")
    body = data.get("data") if isinstance(data.get("data"), dict) else data
    access = body.get("access_token")
    if not isinstance(access, str) or not access:
        raise Problem("feishu_token_error")
    expires_in = body.get("expires_in", 7200)
    try:
        ttl = int(expires_in)
    except (TypeError, ValueError):
        ttl = 7200
    return {
        "access_token": access,
        "refresh_token": body.get("refresh_token") or "",
        "expires": time.time() + max(60, ttl),
    }


def callback(path: str, expected_state: str):
    u = urlsplit(path)
    if u.path != "/feishu/callback":
        return None
    q = parse_qs(u.query)
    if not secrets.compare_digest(
        q.get("state", [""])[0].encode(), expected_state.encode()
    ):
        return None
    if q.get("error"):
        return ""
    return q.get("code", [""])[0]


def login(app_id: str, app_secret: str, home=DEFAULT_HOME, manual: bool = False):
    app_id = (app_id or "").strip()
    app_secret = (app_secret or "").strip()
    if not app_id.startswith("cli_"):
        raise Problem("invalid_app")
    if not app_secret or not app_secret.isascii() or any(c.isspace() for c in app_secret):
        raise Problem("invalid_token")
    state = secrets.token_urlsafe(32)
    verifier = secrets.token_urlsafe(56)
    start_path = "/feishu/start/" + secrets.token_urlsafe(20)
    auth_url = AUTHORIZE + "?" + urlencode(
        {
            "client_id": app_id,
            "response_type": "code",
            "redirect_uri": CALLBACK,
            "scope": " ".join(OAUTH_SCOPES),
            "code_challenge": challenge(verifier),
            "code_challenge_method": "S256",
            "state": state,
        }
    )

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
                self.send_header("Location", auth_url)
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
            title = "奇异点 · 飞书" if zh else "Oddot · Feishu"
            message = (
                "奇异点已收到飞书授权响应，请返回应用查看结果。"
                if zh
                else "Oddot received the Feishu authorization response. Return to the app to check the result."
            )
            self.wfile.write(
                f'<title>{title}</title><script>history.replaceState(null,"","/done")</script>{message}'.encode()
            )

    try:
        server = HTTPServer(("127.0.0.1", PORT), Handler)
    except OSError:
        raise Problem("port_busy") from None

    with server:
        server.timeout = 2
        deadline = time.monotonic() + 480
        start_url = f"http://127.0.0.1:{PORT}{start_path}"
        if manual:
            print(start_url, flush=True)
        elif not webbrowser.open(start_url, new=2):
            raise Problem("feishu_browser")
        while not hasattr(server, "code"):
            if time.monotonic() > deadline:
                raise TimeoutError()
            server.handle_request()
        code = server.code
    if not code:
        raise Problem("feishu_oauth_denied")

    tokens = exchange(
        {
            "grant_type": "authorization_code",
            "client_id": app_id,
            "client_secret": app_secret,
            "code": code,
            "redirect_uri": CALLBACK,
            "code_verifier": verifier,
        }
    )
    app, uid, name = UserTokenHTTP(app_id, lambda: tokens["access_token"]).identity()
    settings_path = home / "settings.json"
    if settings_path.is_file():
        cfg = json.loads(settings_path.read_text())
        if cfg.get("user", uid) != uid or cfg.get("app", app) != app:
            raise Problem("account_changed")
    home.mkdir(parents=True, mode=0o700, exist_ok=True)
    record = {
        "mode": "oauth",
        "app": app_id,
        "secret": app_secret,
        "token": tokens["access_token"],
        "refresh_token": tokens["refresh_token"],
        "expires": tokens["expires"],
    }
    auth.save("feishu", "default", record)
    (home / "use-token").touch(mode=0o600)
    return {"app": app, "user": uid, "name": name, "saved": True}


def get_token(home=DEFAULT_HOME, force_refresh: bool = False) -> str:
    home.mkdir(parents=True, mode=0o700, exist_ok=True)
    with (home / "oauth.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        creds = auth.load("feishu", "default")
        if creds.get("mode") != "oauth" or not creds.get("refresh_token"):
            return creds["token"]
        if force_refresh or float(creds.get("expires", 0)) < time.time() + 120:
            tokens = exchange(
                {
                    "grant_type": "refresh_token",
                    "client_id": creds["app"],
                    "client_secret": creds["secret"],
                    "refresh_token": creds["refresh_token"],
                }
            )
            creds["token"] = tokens["access_token"]
            if tokens.get("refresh_token"):
                creds["refresh_token"] = tokens["refresh_token"]
            creds["expires"] = tokens["expires"]
            auth.save("feishu", "default", creds)
        return creds["token"]
