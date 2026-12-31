"""Read-only Feishu IM transport. No dependency on the desktop assistant."""

import json
import re
import subprocess
import time
from collections.abc import Callable
from pathlib import Path
from typing import Protocol
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, Request, build_opener

from .. import accounts

DEFAULT_HOME = accounts.root() / "feishu"
SCOPES = (
    "im:chat:read",
    "im:message:readonly",
    "im:message.p2p_msg:get_as_user",
    "im:message.group_msg:get_as_user",
    "contact:user.base:readonly",
    "im:chat.members:read",
)


class Problem(Exception):
    """Safe operational error. Never include credentials or response bodies."""


class Transport(Protocol):
    def identity(self) -> tuple[str, str, str]: ...
    def get(self, path: str, **params) -> dict: ...


def route(path):
    if not re.fullmatch(r"chats|chats/[\w-]+/members|messages|messages/[\w-]+", path):
        raise Problem("unsupported_route")
    return "/open-apis/im/v1/" + path


class OfficialCLI:
    def __init__(self, home=DEFAULT_HOME):
        from .global_cli import binding, resolve

        self.home = Path(home)
        self.bound = None if (self.home / "use-token").exists() else binding(self.home)
        if self.bound:
            binary, _ = resolve()
            self.cli = [binary, "--profile", self.bound["profile"]]
            return
        binary = self.home / "lark-cli"
        profile = "jarvis"
        if accounts.provider == "feishu":
            # Reuse the installed executable, never the original login.
            binary = Path.home() / "Library/Application Support/Jarvis/feishu/lark-cli"
            profile = "jarvis-" + accounts.active
        self.cli = [str(binary), "--profile", profile]

    def call(self, *args):
        from .global_cli import environment

        for attempt in range(3):
            try:
                p = subprocess.run(
                    [*self.cli, *args],
                    check=False,
                    capture_output=True,
                    stdin=subprocess.DEVNULL,
                    env=environment(),
                    timeout=65,
                    cwd=self.home,
                )
                x = json.loads(p.stdout or p.stderr)
                if not p.returncode and x.get("ok", True):
                    return x
                e = x.get("error", {})
                kind = str(e.get("subtype", "cli_error"))
                code = str(e.get("code", ""))
                if not re.fullmatch(r"[a-z_0-9]+", kind + code):
                    kind, code = "error", ""
                reason = kind + " " + code
                if kind == "invalid_argument" and self.bound:
                    raise Problem("login_required")
                if kind in ("missing_scope", "not_configured", "user_unauthorized") or code in (
                    "99991679",
                    "99991403",
                ):
                    break
            except FileNotFoundError:
                raise Problem("install_cli_first") from None
            except (subprocess.TimeoutExpired, ValueError, OSError):
                reason = "timeout_or_cli"
            time.sleep(2**attempt)
        raise Problem(reason.strip())

    def identity(self):
        data = self.call("whoami", "--as", "user")
        user = data.get("onBehalfOf") or {}
        if (
            data.get("brand") != "feishu"
            or data.get("identity") != "user"
            or not user.get("openId")
            or not data.get("appId")
        ):
            raise Problem("login_required")
        if self.bound and (data["appId"], user["openId"]) != (self.bound["app"], self.bound["user"]):
            raise Problem("account_changed")
        return data["appId"], user["openId"], user.get("userName") or "我"

    def get(self, path, **params):
        resp = self.call(
            "api", "GET", route(path), "--as", "user", "--params", json.dumps(params)
        )
        if resp.get("identity") != "user":
            raise Problem("invalid_identity")
        if self.bound:
            self.identity()  # Discard chat pages if another client changed the profile.
        return resp["data"]


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


class UserTokenHTTP:
    """Host owns OAuth and refresh. Bind a single user token to one sync run."""

    def __init__(self, app_id: str, token_provider: Callable[[], str]):
        self.app_id = app_id
        self.provider = token_provider
        self._token = None
        self._open = build_opener(NoRedirect()).open

    def _read(self, endpoint, params):
        if not self._token:
            raise Problem("login_required")
        url = "https://open.feishu.cn" + endpoint
        if params:
            url += "?" + urlencode(params)
        req = Request(url, headers={"Authorization": "Bearer " + self._token})
        try:
            with self._open(req, timeout=45) as response:
                x = json.load(response)
        except HTTPError as e:
            raise Problem("http_" + str(e.code)) from None
        except (URLError, OSError, ValueError):
            raise Problem("network_or_response") from None
        if x.get("code") != 0 or not isinstance(x.get("data"), dict):
            code = x.get("code")
            raise Problem(
                "feishu_" + (str(code) if isinstance(code, int) else "response")
            )
        return x["data"]

    def identity(self):
        self._token = self.provider()
        d = self._read("/open-apis/authen/v1/user_info", {})
        if not self.app_id or not d.get("open_id"):
            raise Problem("login_required")
        return self.app_id, d["open_id"], d.get("name") or "我"

    def get(self, path, **params):
        return self._read(route(path), params)
