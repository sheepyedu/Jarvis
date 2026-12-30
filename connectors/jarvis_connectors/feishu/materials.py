"""One-shot, user-authorized reads. No chat discovery, sync or local material store."""

import base64
import hashlib
import html
import json
import re
import tempfile
import time
from datetime import date, datetime, timedelta
from pathlib import Path
from urllib.parse import urlsplit

import requests

from .. import auth
from . import oauth
from .transport import DEFAULT_HOME, OfficialCLI, Problem, UserTokenHTTP

MAX_BYTES = 25 * 1024 * 1024
ID = r"[a-zA-Z0-9_][a-zA-Z0-9_-]{0,255}"
EXPORT = "/drive/v1/export_tasks"


def fingerprint(*values):
    return hashlib.sha256(json.dumps(values).encode()).hexdigest()


def identifier(value):
    if not isinstance(value, str) or not re.fullmatch(ID, value):
        raise Problem("request_failed")
    return value


def link(value):
    try:
        url = urlsplit(value.strip())
    except ValueError:
        raise Problem("invalid_link") from None
    if (
        len(value) > 4096
        or url.scheme != "https"
        or not re.fullmatch(
            r"(?:[a-z0-9-]+\.)*(?:feishu\.cn|larksuite\.com)", url.netloc.lower()
        )
    ):
        raise Problem("invalid_link")
    match = re.fullmatch(rf"/(wiki|docx)/({ID})/?", url.path)
    if not match:
        raise Problem("invalid_link")
    return match.groups()


def clean(value):
    return html.unescape(
        re.sub(r"</?(?:em|hb?)>", "", value or "", flags=re.IGNORECASE)
    ).strip()


def provider_error(reason):
    # Map only known codes. Never propagate response text, OAuth hints or URLs.
    parts = set(reason.removeprefix("feishu_").split())
    if parts & {
        "99991679",
        "99991672",
        "missing_scope",
        "token_scope_insufficient",
        "app_scope_not_applied",
    }:
        return "missing_scope"
    if parts & {
        "http_401",
        "99991663",
        "99991668",
        "99991677",
        "feishu_token_error",
        "token_error",
        "user_unauthorized",
        "not_configured",
        "install_cli_first",
        "cli_incompatible",
        "login_required",
        "not_connected",
        "token_expired",
        "invalid_token",
    }:
        return "login_required"
    if parts & {"1069902", "export_forbidden"}:
        return "export_forbidden"
    if parts & {
        "http_403",
        "permission_denied",
        "access_denied",
        "131006",
        "1770032",
        "2091005",
        "91403",
    }:
        return "permission_denied"
    if parts & {"http_429", "rate_limit", "99991400"}:
        return "rate_limited"
    if parts & {"timeout", "timeout_or_cli"}:
        return "timeout"
    if reason in {
        "account_changed",
        "changed",
        "no_notes",
        "invalid_link",
        "invalid_request",
        "too_large",
        "unsupported",
        "rate_limited",
        "request_failed",
    }:
        return reason
    return "request_failed"


class Session:
    """Pin one user token, or use the connector's own per-account CLI profile."""

    def __init__(self, home=DEFAULT_HOME):
        self.home = home
        self.cli = None
        if (home / "use-token").exists():
            creds = auth.load("feishu", "default")
            self.mode = creds.get("mode") or "token"
            self.token = oauth.get_token(home)
            self.client = UserTokenHTTP(creds["app"], lambda: self.token)
        else:
            self.mode = "cli"
            self.cli = self.client = OfficialCLI(home)
        app, self.user, self.name = self.client.identity()
        self.account = fingerprint(app, self.user)
        path = home / "settings.json"
        if path.is_file():
            cfg = json.loads(path.read_bytes())
            if (cfg.get("app"), cfg.get("user")) != (app, self.user):
                raise Problem("account_changed")

    def call(self, path, *, params=None, body=None, download=False):
        method = "GET" if body is None else "POST"
        endpoint = "/open-apis" + path
        if self.cli:
            args = ["api", method, endpoint, "--as", "user"]
            if params:
                args += ["--params", json.dumps(params)]
            if body is not None:
                args += ["--data", json.dumps(body)]
            if download:
                with tempfile.TemporaryDirectory(dir=self.home) as tmp:
                    dest = Path(tmp) / "material"
                    result = self.cli.call(
                        *args, "--output", str(dest.relative_to(self.home))
                    )
                    if result.get("identity", "user") != "user":
                        raise Problem("login_required")
                    if dest.stat().st_size > MAX_BYTES:
                        raise Problem("too_large")
                    return dest.read_bytes()
            result = self.cli.call(*args)
            if result.get("identity") != "user":
                raise Problem("login_required")
            return result["data"]

        with requests.request(
            method,
            "https://open.feishu.cn" + endpoint,
            headers={"Authorization": "Bearer " + self.token},
            params=params,
            json=body,
            timeout=(5, 25),
            allow_redirects=False,
            stream=True,
        ) as response:
            raw = bytearray()
            for block in response.iter_content(65536):
                raw.extend(block)
                if len(raw) > MAX_BYTES:
                    raise Problem("too_large")
            if (
                download
                and response.status_code == 200
                and raw.startswith((b"PK\x03\x04", b"%PDF-"))
            ):
                return raw
            try:
                result = json.loads(raw)
            except ValueError:
                raise Problem(f"http_{response.status_code}") from None
            if result.get("code") != 0 or response.status_code != 200:
                raise Problem(f"{result.get('code')} http_{response.status_code}")
            return result["data"]


def search(session, request):
    query = request.get("query", "").strip()
    cursor = request.get("cursor", "")
    if len(query) > 30 or len(cursor) > 4096:
        raise Problem("invalid_request")
    page = {"page_token": cursor} if cursor else {}
    rows = {}
    if request["action"] == "documents":
        filters = {"doc_types": ["DOCX", "WIKI"], "sort_type": "OPEN_TIME"}
        if query:
            filters["only_title"] = True
        data = session.call(
            "/search/v2/doc_wiki/search",
            body={
                "query": query,
                "doc_filter": filters,
                "wiki_filter": filters,
                "page_size": 20,
                **page,
            },
        )
        for item in data.get("res_units") or []:
            try:
                url = item.get("result_meta", {}).get("url") or ""
                kind, token = link(url)
            except Problem:
                continue
            title = clean(item.get("title_highlighted") or item.get("title"))
            rows[kind, token] = {
                "id": url.split("?")[0].split("#")[0],
                "title": title or "未命名文档",
                "detail": "Wiki" if kind == "wiki" else "Docx",
            }
    else:
        now = datetime.now().astimezone()
        start = datetime.combine(
            date.today() - timedelta(days=6), datetime.min.time()
        ).astimezone()
        filters = {
            "participant_ids": [session.user],
            "start_time": {
                "start_time": start.isoformat(),
                "end_time": now.isoformat(timespec="seconds"),
            },
        }
        body = {"meeting_filter": filters}
        if query:
            body["query"] = query
        data = session.call(
            "/vc/v1/meetings/search", params={"page_size": 30, **page}, body=body
        )
        for item in data.get("items") or []:
            key = str(item.get("id") or "")
            if not re.fullmatch(r"[0-9]{1,32}", key):
                continue
            title = clean(item.get("display_info")).partition("\n")[0]
            rows[key] = {
                "id": key,
                "title": title or "未命名会议",
                "detail": clean((item.get("meta_data") or {}).get("description")),
            }
    return {
        "rows": list(rows.values()),
        "cursor": (data.get("page_token") or "") if data.get("has_more") else "",
    }


def source(session, kind, target):
    if kind == "document":
        category, token = link(target)
        if category == "wiki":
            node = session.call("/wiki/v2/spaces/get_node", params={"token": token})[
                "node"
            ]
            if node.get("obj_type") != "docx":
                raise Problem("unsupported")
            token = identifier(node["obj_token"])
        return token, "docx", "", None

    if kind != "meeting" or not re.fullmatch(r"[0-9]{1,32}", target):
        raise Problem("invalid_request")
    endpoint = f"/vc/v1/meetings/{target}"
    meeting = session.call(
        endpoint, params={"with_participants": "false", "query_mode": "0"}
    )["meeting"]
    if str(meeting.get("id", target)) != target:
        raise Problem("changed")
    title = clean(meeting.get("topic")) or "未命名会议"
    if meeting.get("note_id"):
        note = session.call("/vc/v1/notes/" + identifier(meeting["note_id"]))["note"]
        for artifact in note.get("artifacts") or []:
            if str(artifact.get("artifact_type")) == "1" and artifact.get("doc_token"):
                return identifier(artifact["doc_token"]), "pdf", title, None
    # A summary is an independent source, only used when no note document exists.
    # Never substitute it for a document that failed a read or export check.
    recording = session.call(endpoint + "/recording").get("recording") or {}
    match = re.search(rf"/minutes/({ID})/?$", urlsplit(recording.get("url") or "").path)
    if not match:
        raise Problem("no_notes")
    token = match[1]
    summary = session.call(f"/minutes/v1/minutes/{token}/artifacts").get("summary")
    if not isinstance(summary, str) or not summary.strip():
        raise Problem("no_notes")
    return token, "md", title, summary


def preview(session, request):
    kind, target = request["kind"], request["target"]
    token, fmt, title, body = source(session, kind, target)
    revision = doc_title = ""
    if fmt != "md":
        path = f"/docx/v1/documents/{token}"
        doc = session.call(path)["document"]
        if doc.get("document_id") != token:
            raise Problem("changed")
        doc_title = doc.get("title") or "未命名文档"
        title = title or doc_title
        revision = doc.get("revision_id")
        body = session.call(path + "/raw_content").get("content")
        if not isinstance(body, str) or not body.strip():
            raise Problem("no_notes" if kind == "meeting" else "unsupported")
    if len(body.encode()) > MAX_BYTES:
        raise Problem("too_large")
    source_id = target if kind == "meeting" else token
    key = fingerprint(
        session.account, kind, source_id, token, fmt, title, doc_title, revision, body
    )
    return token, {
        "sourceID": source_id,
        "format": fmt,
        "title": title,
        "body": body,
        "revision": key,
    }


def download(session, token, fmt):
    task = session.call(
        EXPORT, body={"token": token, "type": "docx", "file_extension": fmt}
    )
    ticket = identifier(task["ticket"])
    for _ in range(30):
        status = session.call(f"{EXPORT}/{ticket}", params={"token": token})["result"]
        code = int(status["job_status"])
        if code in {109, 110, 122}:
            raise Problem("export_forbidden")
        if code in {107, 6000}:
            raise Problem("too_large")
        if code == 0 and status.get("file_token"):
            if (
                status.get("token", token) != token
                or status.get("file_extension", fmt) != fmt
            ):
                raise Problem("changed")
            if int(status.get("file_size") or 0) > MAX_BYTES:
                raise Problem("too_large")
            file_id = identifier(status["file_token"])
            raw = session.call(f"{EXPORT}/file/{file_id}/download", download=True)
            if not raw.startswith(b"%PDF-" if fmt == "pdf" else b"PK\x03\x04"):
                raise Problem("request_failed")
            return raw
        if code not in {0, 1, 2}:
            raise Problem("timeout" if code == 108 else "request_failed")
        time.sleep(1)
    raise Problem("timeout")


def export(session, request, token, snapshot):
    if request.get("account") != session.account:
        raise Problem("account_changed")
    if (
        request.get("revision") != snapshot["revision"]
        or request.get("sourceID") != snapshot["sourceID"]
    ):
        raise Problem("changed")
    fmt = request.get("format")
    summary = snapshot["format"] == "md"
    if fmt != snapshot["format"]:
        raise Problem("unsupported")
    permission = session.call(
        f"/drive/v1/permissions/{token}/members/auth",
        params={"type": "minutes" if summary else "docx", "action": "export"},
    )
    if permission.get("auth_result") is not True:
        raise Problem("export_forbidden")
    raw = snapshot["body"].encode() if summary else download(session, token, fmt)
    # Feishu exports the latest version, so discard it if the Wiki target, note,
    # document revision or actual content changed while the task was running.
    if preview(session, request)[1]["revision"] != snapshot["revision"]:
        raise Problem("changed")
    return {**snapshot, "format": fmt, "data": base64.b64encode(raw).decode("ascii")}


def handle(request):
    try:
        session = Session()
        action = request["action"]
        if request.get("account") and request["account"] != session.account:
            raise Problem("account_changed")
        result = {
            "account": session.account,
            "accountName": session.name,
            "mode": session.mode,
        }
        if action == "status":
            return result
        if action in {"documents", "meetings"}:
            result.update(search(session, request))
        elif action in {"preview", "export"}:
            token, snapshot = preview(session, request)
            if action == "export":
                snapshot = export(session, request, token, snapshot)
                del snapshot["body"]
            result.update(snapshot)
        else:
            raise Problem("invalid_request")
        if (session.cli or action == "export") and Session().account != session.account:
            raise Problem("account_changed")
        return result
    except (Problem, RuntimeError) as exc:
        raise Problem(provider_error(str(exc))) from None
    except requests.Timeout:
        raise Problem("timeout") from None
    except (
        requests.RequestException,
        OSError,
        ValueError,
        TypeError,
        KeyError,
        AttributeError,
    ):
        raise Problem("request_failed") from None
