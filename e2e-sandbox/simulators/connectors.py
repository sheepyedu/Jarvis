"""Synthetic HTTP providers and world-local JSONL sources. Never contact a vendor."""

import base64
import json
import os
import secrets
import stat
import threading
import time
import uuid
from email.message import EmailMessage
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlsplit

from . import LOOPBACK, local_path, now, strict_json

SOURCES = ("feishu", "wecom", "notion", "gmail", "github")
LOCAL = ("wechat", "recording", "just-press-record", "remote-codex", "codex-remote", "codex", "local-codex")
# Static Ed25519 test vector for ReleaseFeed.authenticate, signed with a disposable
# key over b"local.jarvis.desktop/release/v1\0" + canonical JSON. No production key.
UPDATE_KEY = "02h9s+w1kwXq8jYxeUlK5jHEJUMjrHVDdS8huYpho4U="
ARCHIVE = base64.b64decode(
    "UEsDBBQAAAAAAAAAIQCk46hALQAAAC0AAAAKAAAAUkVBRE1FLnR4dEphcnZpcyBzYW5kYm94IHVwZGF0ZSBmaXh0dXJlLiBObyBleGVjdXRhYmxlLlBLAQIUAxQAAAAAAAAAIQCk46hALQAAAC0AAAAKAAAAAAAAAAAAAACAAQAAAABSRUFETUUudHh0UEsFBgAAAAABAAEAOAAAAFUAAAAAAA=="
)
SIGNED = {
    "payload": "eyJhcmNoaXZlIjoiSmFydmlzLTk5OTkuemlwIiwiYnVpbGQiOjk5OTksImJ1bmRsZUlEIjoibG9jYWwuamFydmlzLmRlc2t0b3AiLCJieXRlcyI6MTYzLCJjaGFubmVsIjoic3RhYmxlIiwibm90ZXMiOiJTYW5kYm94IHJlbGVhc2UiLCJzY2hlbWEiOjEsInNoYTI1NiI6ImUzOTQ5YmQ3MGMxODgwZDA1OWM4OTk1YzQ2YjJjZmM1NTZkNTM2MjhkMzRhYjdlYjAyYjlhNGMyMDA2NTdiYWQiLCJ2ZXJzaW9uIjoiOS45OSJ9",
    "signature": "tQ3M1Q3ZAZFtfTRNV5EV83oVtM7aKLIvXK/d/1j5XJuLG2lnKc2wmOUmEahhvFuTwTOiY83nyqewdQ3ZKxapAA==",
}


def record(source, payload):
    if not all(isinstance(payload.get(k, ""), str) for k in ("sender", "text", "title")):
        raise ValueError("invalid message fields")
    if type(payload.get("sensitive", False)) is not bool:
        raise ValueError("sensitive must be boolean")
    row = {
        "id": uuid.uuid4().hex,
        "source": source,
        "title": payload.get("title", "Sandbox"),
        "timestamp": now(),
        "ms": int(time.time() * 1000),
    }
    # No employee message text, sender or raw envelope enters the WeCom store.
    if source != "wecom":
        row.update(
            sender=payload.get("sender", "Sandbox"),
            text=payload.get("text", ""),
            sensitive=payload.get("sensitive", False),
        )
    return row


def inject_local_source(world_dir, source, payload, *, mark_sensitive=None):
    if source not in LOCAL:
        raise ValueError("unknown local source")
    row = record(source, payload)
    if source in ("remote-codex", "codex-remote", "codex", "local-codex"):
        remote = source in ("remote-codex", "codex-remote")
        if remote:
            node = payload.get("node", "gpu-1")
            if node not in ("gpu-1", "dev-1"):
                raise ValueError("unknown node")
            home = local_path(world_dir, "home/remote-nodes", node)
        else:
            if "node" in payload:
                raise ValueError("unexpected remote node on local Codex")
            home = local_path(world_dir, "home")
        stamp = row["timestamp"]
        uid = str(uuid.UUID(row["id"]))
        path = local_path(
            world_dir,
            home,
            "codex-home/sessions" if remote else ".codex/sessions",
            stamp[:10].replace("-", "/"),
            f"rollout-{stamp[:19].replace(':', '-')}-{uid}.jsonl",
        )
        rows = [
            {
                "type": "session_meta",
                "timestamp": stamp,
                "payload": {
                    "id": uid,
                    "timestamp": stamp,
                    "cwd": str(home / "工作区 Project A"),
                    "source": "cli",
                },
            },
            {
                "type": "response_item",
                "timestamp": stamp,
                "payload": {
                    "type": "message",
                    "role": "user",
                    "content": [{"type": "input_text", "text": row["text"]}],
                },
            },
        ]
    else:
        folder = "wechat" if source == "wechat" else "just-press-record"
        name = "messages.jsonl" if folder == "wechat" else "recordings.jsonl"
        path = local_path(world_dir, "home/Library/Application Support/Jarvis", folder, name)
        if folder == "just-press-record":
            row["transcript"] = row["text"]
        rows = [row]
    if mark_sensitive and row["sensitive"]:
        mark_sensitive(source, row["id"])
    path.parent.mkdir(parents=True, exist_ok=True)
    raw = "".join(json.dumps(item, ensure_ascii=False) + "\n" for item in rows).encode()
    fd = os.open(path, os.O_CREAT | os.O_APPEND | os.O_WRONLY | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    with os.fdopen(fd, "ab") as f:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid():
            raise ValueError("unsafe local source file")
        f.write(raw)
    return {"id": row["id"], "source": source, "path": str(path)}


def _page(items, query):
    offset = int(query.get("page_token") or query.get("pageToken") or query.get("start_cursor") or 0)
    size = min(100, int(query.get("page_size") or query.get("maxResults") or 100))
    if offset < 0 or size <= 0:
        raise ValueError("invalid cursor")
    end = offset + size
    return items[offset:end], str(end) if end < len(items) else None


def _feishu(route, q, rows):
    token = "feishu-sandbox-token"
    if route.startswith("auth/") or route == "token":
        return {
            "code": 0,
            "msg": "ok",
            "tenant_access_token": token,
            "app_access_token": token,
            "access_token": token,
            "expire": 7200,
        }
    if route == "authen/v1/user_info":
        return {"code": 0, "data": {"open_id": "ou_me", "name": "Sandbox User"}}
    route = route.removeprefix("im/v1/")
    chat, thread = "oc_sandbox", "omt_sandbox"
    messages = [
        {
            "message_id": r["id"],
            "chat_id": chat,
            "thread_id": thread,
            "sender": {
                "id": "ou_" + r["id"],
                "name": r["sender"],
                "sender_type": "user",
                "id_type": "open_id",
            },
            "msg_type": "text",
            "create_time": str(r["ms"]),
            "update_time": str(r["ms"]),
            "body": {"content": json.dumps({"text": r["text"]}, ensure_ascii=False)},
            "sensitive": r["sensitive"],
            "deleted": False,
        }
        for r in rows
    ]
    if route == "chats":
        items = [{"chat_id": chat, "name": "Sandbox team", "chat_mode": "group", "external": False}]
    elif route.endswith("/members"):
        items = [{"member_id": m["sender"]["id"], "name": m["sender"]["name"]} for m in messages]
    elif route == "threads" or route.endswith("/threads"):
        items = [{"thread_id": thread, "chat_id": chat, "message_count": len(messages)}]
    elif route == "messages" or route.endswith("/messages"):
        items = messages
        if q.get("container_id") not in (None, chat, thread):
            items = []
        if q.get("sort_type") == "ByCreateTimeAsc":
            items = items[::-1]
    elif route.startswith("messages/"):
        items = [m for m in messages if m["message_id"] == route.split("/")[-1]]
    else:
        raise KeyError(route)
    items, cursor = _page(items, q)
    return {"code": 0, "msg": "ok", "data": {"items": items, "has_more": bool(cursor), "page_token": cursor}}


def _notion(route, q, rows):
    if route == "users/me":
        return {"id": "sandbox", "object": "user", "type": "bot"}
    pages = [
        {
            "id": r["id"],
            "object": "page",
            "created_time": r["timestamp"],
            "last_edited_time": r["timestamp"],
            "last_edited_by": {"id": r["sender"]},
            "parent": {"type": "workspace", "workspace": True},
            "properties": {"Name": {"type": "title", "title": [{"plain_text": r["title"]}]}},
            "url": f"about:blank#{r['id']}",
        }
        for r in rows
    ]
    if route in ("search", "pages"):
        items, cursor = _page(list({p["id"]: p for p in reversed(pages)}.values())[::-1], q)
        return {"object": "list", "results": items, "next_cursor": cursor, "has_more": bool(cursor)}
    parts = route.split("/")
    if len(parts) < 2 or parts[0] not in ("pages", "blocks"):
        raise KeyError(route)
    revisions = [r for r in rows if r["id"] == parts[1]]
    if not revisions:
        raise KeyError(route)
    row = revisions[0]
    truncated = row["truncated"] or q.get("fault") in ("truncated", "truncated_revision")
    body = row["text"][: len(row["text"]) // 2] if truncated else row["text"]
    if parts[-1] == "markdown":
        return {"markdown": body, "truncated": truncated, "unknown_block_ids": []}
    if parts[-1] == "revisions":
        return {
            "results": [{"id": r["revision"], "last_edited_time": r["timestamp"]} for r in revisions],
            "has_more": False,
            "truncated": truncated,
        }
    if parts[0] == "blocks":
        block = {
            "id": row["id"],
            "type": "paragraph",
            "object": "block",
            "paragraph": {"rich_text": [{"plain_text": body}]},
        }
        if parts[-1] == "children":
            return {"results": [block], "has_more": False, "next_cursor": None, "truncated": truncated}
        return block
    return next(p for p in pages if p["id"] == parts[1])


def _gmail(route, q, rows):
    if route == "profile":
        return {"emailAddress": "user@example.invalid", "messagesTotal": len(rows)}
    msgs = [
        {
            "id": r["id"],
            "threadId": r["id"],
            "internalDate": str(r["ms"]),
            "labelIds": ["INBOX"],
            "snippet": r["text"][:160],
        }
        for r in rows
    ]
    if route in ("messages", "inbox"):
        items, cursor = _page(msgs, q)
        return {"messages": items, "nextPageToken": cursor, "resultSizeEstimate": len(msgs)}
    for msg, r in zip(msgs, rows):
        if route == "messages/" + r["id"]:
            email = EmailMessage()
            email["From"] = " ".join(r["sender"].splitlines()) + " <sender@example.invalid>"
            email["To"] = "user@example.invalid"
            email["Subject"] = " ".join(r["title"].splitlines())
            email.set_content(r["text"])
            return dict(msg, raw=base64.urlsafe_b64encode(email.as_bytes()).decode())
    raise KeyError(route)


def _github(route, rows):
    def connection(nodes):
        return {"nodes": nodes, "pageInfo": {"hasNextPage": False, "endCursor": None}}

    empty = connection([])
    entries = [
        {
            "id": r["id"],
            "number": r["number"],
            "title": r["title"],
            "bodyText": r["text"],
            "body": r["text"],
            "author": {"login": r["sender"], "id": r["id"]},
            "state": "OPEN",
            "isDraft": False,
            "url": "about:blank#" + r["id"],
            "createdAt": r["timestamp"],
            "updatedAt": r["timestamp"],
            "comments": empty,
            "reviews": empty,
            "reviewThreads": empty,
        }
        for r in rows
    ]
    pulls = [item for item, r in zip(entries, rows) if r["pr"]]
    issues = [item for item, r in zip(entries, rows) if not r["pr"]]
    if route == "graphql":
        repo = {
            "id": "R_fixture",
            "nameWithOwner": "sandbox/jarvis",
            "isPrivate": False,
            "isArchived": False,
            "isFork": False,
            "hasDiscussionsEnabled": False,
            "owner": {"id": "fixture", "login": "sandbox"},
            "updatedAt": rows[0]["timestamp"],
            "pushedAt": rows[0]["timestamp"],
            "url": "about:blank",
            "defaultBranchRef": None,
            "issues": connection(issues),
            "pullRequests": connection(pulls),
            "releases": empty,
            "discussions": empty,
        }
        viewer = {"id": "fixture", "login": "sandbox", "repositories": connection([repo])}
        return {"data": {"viewer": viewer, "node": repo, "repository": repo}}
    if route.split("/")[-1] in ("pulls", "prs", "issues"):
        return issues if route.endswith("issues") else pulls
    raise KeyError(route)


class ConnectorHub:
    def __init__(self, emit=None):
        self.lock = threading.RLock()
        self.emit = emit or (lambda *args, **kwargs: None)
        self.rows = {name: [] for name in SOURCES}
        self.qr = self.wecom_token = None
        for source in SOURCES:
            self.inject_message(source, {"title": "Project review", "text": "Review the test run."})
        self.inject_message("github", {"title": "Fix the fixture", "kind": "pr", "text": "Ready for review."})
        self.server = None

    def inject_message(self, source, payload):
        if source not in SOURCES:
            raise ValueError("unknown connector")
        row = record(source, payload)
        with self.lock:
            if source == "notion":
                row["revision"] = row["id"]
                row["id"] = payload.get("page_id", row["id"])
                if type(payload.get("truncated", False)) is not bool:
                    raise ValueError("invalid truncation flag")
                if not isinstance(row["id"], str) or not row["id"] or "/" in row["id"]:
                    raise ValueError("invalid page id")
                row["truncated"] = payload.get("fault") in ("truncated", "truncated_revision") or bool(
                    payload.get("truncated")
                )
            if source == "github":
                row.update(
                    pr=payload.get("kind") in ("pr", "pull_request"), number=len(self.rows[source]) + 1
                )
            self.rows[source].insert(0, row)
        return {"id": row["id"], "source": source}

    def _wecom(self, route, q, auth):
        if route == "qr/create":
            self.qr = secrets.token_urlsafe(16)
            return {
                "ok": True,
                "qr_id": self.qr,
                "qrId": self.qr,
                "ticket": self.qr,
                "qr_url": f"about:blank#{self.qr}",
            }
        if route == "qr/confirm":
            if not self.qr or q.get("qr_id", q.get("qrId", q.get("ticket"))) != self.qr:
                raise PermissionError
            self.qr = None
            self.wecom_token = secrets.token_urlsafe(24)
            return {
                "ok": True,
                "status": "confirmed",
                "token": self.wecom_token,
                "access_token": self.wecom_token,
            }
        if route != "sync":
            raise KeyError(route)
        if not self.wecom_token or (
            auth != "Bearer " + self.wecom_token and q.get("token", q.get("access_token")) != self.wecom_token
        ):
            raise PermissionError
        ts = int(time.time())
        tasks = [
            {"todo_id": r["id"], "title": r["title"], "status": "proceed", "update_time": r["ms"] // 1000}
            for r in self.rows["wecom"]
        ]
        sessions = [{"chat_id": "bot-1", "chat_name": "Sandbox bot", "last_msg_time": ts}]
        return {
            "ok": True,
            "tasks": tasks,
            "calendar": [{"schedule_id": "s1", "subject": "Review", "begin_time": ts, "end_time": ts + 1800}],
            "meetings": [{"meeting_id": "m1", "subject": "Standup", "begin_time": ts, "end_time": ts + 600}],
            "docs": [{"docid": "d1", "doc_name": "Agenda", "doc_type": "doc", "modify_time": ts}],
            "bot_sessions": sessions,
            "sessions": sessions,
        }

    def route(self, path, q, auth):
        path = path.strip("/")
        if path.startswith("wecom/"):
            return self._wecom(path[6:], q, auth)
        if path.startswith(("feishu/", "open-apis/")):
            return _feishu(path.removeprefix("feishu/").removeprefix("open-apis/"), q, self.rows["feishu"])
        if path.startswith(("notion/", "v1/")):
            return _notion(path.removeprefix("notion/").removeprefix("v1/"), q, self.rows["notion"])
        if path.startswith("gmail/"):
            return _gmail(path.removeprefix("gmail/").removeprefix("v1/users/me/"), q, self.rows["gmail"])
        if path.startswith(("github/", "repos/")) or path == "graphql":
            return _github(path.removeprefix("github/"), self.rows["github"])
        if path.startswith(("release/", "releases/", "jarvis/stable/")):
            if path.endswith("Jarvis-9999.zip"):
                return ARCHIVE
            if path.endswith("public-key"):
                return {"publicKey": UPDATE_KEY}
            if "unsigned" in path or q.get("signed") in ("false", "0"):
                return {"payload": SIGNED["payload"]}
            if path.endswith(("signed", "signed.json", "manifest.json", "feed")):
                return SIGNED
        raise KeyError(path)

    def status(self):
        with self.lock:
            return {
                "url": self.url,
                "counts": {s: len(rows) for s, rows in self.rows.items()},
                "wecomConnected": bool(self.wecom_token),
            }

    def start(self):
        hub = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def handle_request(self):
                route = ""
                status = 200
                try:
                    url = urlsplit(self.path)
                    route = url.path
                    if (
                        len(self.headers.get_all("Host", [])) != 1
                        or self.headers.get_all("Origin")
                        or len(self.headers.get_all("Authorization", [])) > 1
                        or self.headers.get("Host")
                        not in (
                            f"{LOOPBACK}:{self.server.server_port}",
                            f"localhost:{self.server.server_port}",
                        )
                    ):
                        raise PermissionError
                    q = {k: v[0] for k, v in parse_qs(url.query).items()}
                    size = int(self.headers.get("Content-Length", "0"))
                    if (
                        not 0 <= size <= 1048576
                        or len(self.headers.get_all("Content-Length", [])) > 1
                        or self.headers.get_all("Transfer-Encoding")
                    ):
                        raise ValueError
                    if size:
                        body = strict_json(self.rfile.read(size))
                        if not isinstance(body, dict):
                            raise ValueError
                        q.update(body)
                    with hub.lock:
                        result = hub.route(url.path, q, self.headers.get("Authorization"))
                except PermissionError:
                    status, result = 401, {"error": "unauthorized"}
                except KeyError:
                    status, result = 404, {"error": "not found"}
                except (ValueError, TypeError, RecursionError, OverflowError):
                    status, result = 400, {"error": "invalid request"}
                hub.emit("connectors.http", path=route, status=status)
                binary = isinstance(result, bytes)
                data = (
                    result if binary else json.dumps(result, sort_keys=True, separators=(",", ":")).encode()
                )
                self.send_response(status)
                self.send_header("Content-Type", "application/zip" if binary else "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(data)

            do_GET = do_POST = handle_request

            def setup(self):
                self.request.settimeout(2)
                super().setup()

        self.server = HTTPServer((LOOPBACK, 0), Handler)
        self.port = self.server.server_port
        self.url = f"http://{LOOPBACK}:{self.port}"
        self.thread = threading.Thread(
            target=self.server.serve_forever, args=(0.05,), daemon=True, name="sandbox-connectors"
        )
        self.thread.start()
        return self

    def close(self):
        if self.server:
            self.server.shutdown()
            self.server.server_close()
            self.thread.join()
            self.server = None
