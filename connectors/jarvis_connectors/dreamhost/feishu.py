"""Opt-in text export of one Docx. Adapted from jarvis-finance-materials.

A downloaded copy is a local grant until explicitly removed. Never follow a
user-supplied host or assume that read permission also permits export.
"""

import json
import re
from urllib.parse import urlsplit

from .. import auth
from ..feishu import oauth
from ..feishu.transport import DEFAULT_HOME, OfficialCLI, Problem, UserTokenHTTP
from .sources import MAX_TEXT, Material, digest

TOKEN = r"[A-Za-z0-9_-]{1,256}"


def link(value):
    url = urlsplit(value.strip())
    match = re.fullmatch(rf"/(wiki|docx)/({TOKEN})/?", url.path)
    if (
        url.scheme != "https"
        or not match
        or not re.fullmatch(
            r"(?:[a-z0-9-]+\.)*(?:feishu\.cn|larksuite\.com)", url.netloc.lower()
        )
    ):
        raise Problem("invalid_link")
    return match.groups()


class Session:
    def __init__(self, home=DEFAULT_HOME):
        if (home / "use-token").exists():
            auth.use_app_vault()
            app = auth.load("feishu", "default")["app"]
            self.client = UserTokenHTTP(app, lambda: oauth.get_token(home))
        else:
            self.client = OfficialCLI(home)
        self.identity = self.client.identity()[:2]
        if (home / "settings.json").is_file():
            cfg = json.loads((home / "settings.json").read_bytes())
            if self.identity != (cfg.get("app"), cfg.get("user")):
                raise Problem("account_changed")

    def get(self, path, **params):
        endpoint = "/open-apis" + path
        if isinstance(self.client, OfficialCLI):
            reply = self.client.call(
                "api", "GET", endpoint, "--as", "user", "--params", json.dumps(params)
            )
            if reply.get("identity") != "user":
                raise Problem("login_required")
            return reply["data"]
        return self.client._read(endpoint, params)


def snapshot(target, session_factory=Session):
    kind, source = link(target)
    session = session_factory()

    def resolve():
        if kind == "docx":
            return source
        node = session.get("/wiki/v2/spaces/get_node", token=source)["node"]
        if node["obj_type"] != "docx" or not re.fullmatch(TOKEN, node["obj_token"]):
            raise Problem("unsupported")
        return node["obj_token"]

    token = resolve()
    endpoint = "/docx/v1/documents/" + token

    def metadata():
        doc = session.get(endpoint)["document"]
        if doc["document_id"] != token or not doc.get("revision_id"):
            raise Problem("changed")
        permission = session.get(
            f"/drive/v1/permissions/{token}/members/auth", type="docx", action="export"
        )
        if permission.get("auth_result") is not True:
            raise Problem("export_forbidden")
        return doc.get("title") or "Feishu", str(doc["revision_id"])

    title, revision = metadata()
    text = session.get(endpoint + "/raw_content")["content"]
    if not text.strip() or len(text) > MAX_TEXT or "\0" in text:
        raise Problem("unsupported")
    if (
        resolve() != token
        or metadata() != (title, revision)
        or session_factory().identity != session.identity
    ):
        raise Problem("changed")
    origin = digest(json.dumps([session.identity, kind, source]).encode())
    return origin, Material(title, text, ((0, "Feishu · UTF-8"),), revision)
