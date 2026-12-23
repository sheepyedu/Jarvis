"""No mailbox or Keychain access unless explicitly running live_probe.py."""

import base64
import contextlib
import secrets
import socket
import socketserver
import ssl
from email.message import EmailMessage
from threading import Thread

import pytest
import trustme

from jarvis_connectors.core import Item, Store, reason
from jarvis_connectors.gmail import Gmail
from jarvis_connectors.mail import Eml, Imap, parse
from jarvis_connectors.notion import Notion


@contextlib.contextmanager
def local_imap(raw, validity=123):
    """TLS-only IMAP4rev1 protocol fixture. Login required even on loopback."""
    password = secrets.token_hex(24)
    commands = []
    ca = trustme.CA()
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ca.issue_cert("127.0.0.1").configure_cert(ctx)
    client = ssl.create_default_context()
    ca.configure_trust(client)

    class Handler(socketserver.StreamRequestHandler):
        def setup(self):
            self.request.settimeout(5)
            self.request = ctx.wrap_socket(self.request, server_side=True)
            super().setup()

        def handle(self):
            logged = False
            selected = False
            self.wfile.write(b"* OK Jarvis test\r\n")
            for line in self.rfile:
                tag, command = line.rstrip().split(b" ", 1)
                commands.append(
                    command.split()[0] if command.startswith(b"LOGIN") else command
                )
                if command == b"CAPABILITY":
                    self.wfile.write(b"* CAPABILITY IMAP4rev1\r\n")
                elif command == b'LOGIN local "' + password.encode() + b'"':
                    logged = True
                elif command == b'EXAMINE "INBOX"' and logged:
                    self.wfile.write(
                        b"* 1 EXISTS\r\n* OK [UIDVALIDITY %d] epoch\r\n" % validity
                    )
                    selected = True
                elif command == b"UID SEARCH ALL" and selected:
                    self.wfile.write(b"* SEARCH 77\r\n")
                elif command == b"UID FETCH 77 (UID BODY.PEEK[])" and selected:
                    self.wfile.write(
                        b"* 1 FETCH (UID 77 BODY[] {%d}\r\n" % len(raw) + raw + b")\r\n"
                    )
                elif command == b"LOGOUT":
                    self.wfile.write(b"* BYE bye\r\n")
                    return
                else:
                    self.wfile.write(tag + b" NO denied\r\n")
                    continue
                self.wfile.write(tag + b" OK done\r\n")

    with socketserver.ThreadingTCPServer(("127.0.0.1", 0), Handler) as server:
        thread = Thread(target=server.serve_forever, args=(0.05,), daemon=True)
        thread.start()
        try:
            yield (
                Imap(
                    "127.0.0.1",
                    "local",
                    password,
                    port=server.server_address[1],
                    context=client,
                ),
                commands,
            )
        finally:
            server.shutdown()
            thread.join()


def mail():
    m = EmailMessage()
    m["Subject"] = "测试 weekly"
    m["From"] = "Alice <a@example.com>"
    m["To"] = "me@example.com"
    m["Date"] = "Fri, 18 Dec 2026 17:15:00 +0800"
    m.set_content("正文内容")
    m.add_alternative("<b>备用</b>", subtype="html")
    m.add_attachment(
        b"secret", maintype="application", subtype="pdf", filename="附件.pdf"
    )
    return m.as_bytes()


def test_parse():
    r = parse(mail(), "x", "a@example.com")
    assert r.body == "正文内容" and r.title == "测试 weekly"
    assert r.updated == "2026-12-18T09:15:00+00:00"
    assert r.meta["attachments"] == ["附件.pdf"] and r.meta["from_matches_account"]
    assert "secret" not in repr(r)


def test_html():
    r = parse(
        b"Content-Type: text/html\r\n\r\n<head><title>X</title></head><script>alert(2)</script><p>hello</p>",
        "m",
    )
    assert r.body == "hello" and r.updated == ""


def test_tls():
    with local_imap(mail()) as (obj, commands):
        (r,) = obj.items(1, {})
        assert r.id == "123:77" and r.body == "正文内容"
        (cached,) = obj.items(1, {r.id: r})
        assert cached is r
        assert commands.count(b"UID FETCH 77 (UID BODY.PEEK[])") == 1
        assert b'EXAMINE "INBOX"' in commands
    with local_imap(mail(), 124) as (obj, _):
        (fresh,) = obj.items(1, {r.id: r})
        assert fresh.id == "124:77"


def test_no_bad_tls():
    with local_imap(mail()) as (obj, commands):
        obj.context = ssl.create_default_context()
        with pytest.raises(ssl.SSLCertVerificationError):
            list(obj.items(1, {}))
        assert not commands


def test_store(tmp_path):
    p = tmp_path / "x.eml"
    p.write_bytes(mail())
    db = Store(tmp_path)
    obj = Eml(p)
    db.sync("eml:one", obj)
    assert db.sync("eml:one", obj)["records"] == 1
    assert len(list(db.search(keyword="正文"))) == 1
    assert len(list(db.search(keyword="WEEKLY"))) == 1
    assert len(list(db.search("eml:two"))) == 0
    before = db.status()[0]["last_ok"]

    def fail(*args):
        yield Item("y", "", "", "")
        raise RuntimeError("secret private information")

    obj.items = fail
    with pytest.raises(RuntimeError):
        db.sync("eml:one", obj)
    assert db.status()[0]["last_ok"] == before
    assert "secret" not in repr(db.status())
    assert next(db.search())["body"] == "正文内容"
    with pytest.raises(RuntimeError, match="account_changed"):
        db.sync("eml:one", Eml(tmp_path))
    db.purge("eml:one")
    assert not db.status() and not list(db.search())


def test_notion(monkeypatch):
    monkeypatch.setattr("jarvis_connectors.notion.time.sleep", lambda _: None)

    def request(path, **params):
        if path == "/search":
            cursor = params["json"].get("start_cursor")
            return {
                "results": [
                    {
                        "id": cursor or "1",
                        "url": "local",
                        "parent": {},
                        "created_time": "a",
                        "last_edited_time": "b",
                        "properties": {
                            "名称": {"type": "title", "title": [{"plain_text": "笔记"}]}
                        },
                    }
                ],
                "has_more": not cursor,
                "next_cursor": "2",
            }
        return {
            "markdown": "https://host/image?X-Amz-Signature=secret",
            "truncated": path.startswith("/pages/1"),
        }

    n = Notion("test")
    n.request = request
    a, b = n.items(3, {})
    assert a.meta["partial"] and b.title == "笔记" and "secret" not in b.body
    x, y = n.items(3, {"1": a, "2": b})
    assert x is not a and y is b


def test_gmail():
    g = Gmail("test")

    def request(path, params=None):
        if path == "/profile":
            return {"emailAddress": "me@example.com"}
        if path == "/messages":
            assert params["includeSpamTrash"] == "false"
            if "pageToken" in params:
                return {"messages": [{"id": "b"}]}
            return {"messages": [{"id": "a"}], "nextPageToken": "next"}
        return {
            "raw": base64.urlsafe_b64encode(mail()).decode().rstrip("="),
            "threadId": "th",
            "internalDate": "10000",
            "labelIds": ["SENT"],
        }

    g.request = request
    g.identity()
    a, b = g.items(5, {})
    assert b.id == "b" and a.meta["sent"] and a.body == "正文内容"
    assert next(g.items(1, {"a": a})) is a
    assert reason(RuntimeError("http_403")) == "http_403"


def test_cli_probe_and_catalog(tmp_path, monkeypatch):
    from types import SimpleNamespace

    from jarvis_connectors import cli

    monkeypatch.setattr(cli, "Store", lambda: Store(tmp_path))
    catalog = cli.run(SimpleNamespace(op="describe"))
    assert catalog["sources"]["gmail"]["fields"] == []
    p = tmp_path / "message.eml"
    p.write_bytes(mail())
    probe = cli.run(SimpleNamespace(op="probe", kind="eml", profile="local", path=p))
    assert probe["sample_count"] == 1 and probe["has_text"]
    assert not Store(tmp_path).status() and not list(Store(tmp_path).search())


def test_expired_gmail_can_refresh(monkeypatch):
    from unittest.mock import Mock

    from jarvis_connectors import auth

    fake = Mock(valid=False, token="updated")
    fake.to_json.return_value = "{}"
    monkeypatch.setattr(auth, "load", lambda k, p: {})
    monkeypatch.setattr(auth.Credentials, "from_authorized_user_info", lambda *_: fake)
    save = Mock()
    monkeypatch.setattr(auth, "save", save)
    assert auth.gmail_token("test") == "updated"
    fake.refresh.assert_called_once()
    save.assert_called_once_with("gmail", "test", {})


def test_notion_no_overwrite_on_bad_token(monkeypatch):
    from unittest.mock import Mock

    from jarvis_connectors import auth

    save = Mock()
    monkeypatch.setattr(auth, "save", save)
    monkeypatch.setattr(Notion, "identity", Mock(side_effect=RuntimeError("http_401")))
    monkeypatch.setattr("jarvis_connectors.core.Store", Mock())
    with pytest.raises(RuntimeError, match="http_401"):
        auth.save_notion("test", "invalid")
    save.assert_not_called()


def test_tls_eof_moves_to_second_address(monkeypatch):
    # A real TCP accept followed by a close during the TLS handshake reproduces
    # the failing route. The second endpoint is the existing verified IMAP server.
    from jarvis_connectors import mail as mail_module

    attempts = []

    class CloseAfterHello(socketserver.BaseRequestHandler):
        def handle(self):
            self.request.settimeout(3)
            attempts.append(self.request.recv(8192)[:1])

    with local_imap(mail()) as (obj, commands), socketserver.TCPServer(
        ("127.0.0.1", 0), CloseAfterHello
    ) as broken:
        thread = Thread(target=broken.handle_request, daemon=True)
        thread.start()
        rows = [
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", broken.server_address),
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", (obj.host, obj.port)),
        ]
        monkeypatch.setattr(mail_module, "_addresses", lambda *a: rows)
        (record,) = obj.items(1, {})
        thread.join(3)
        assert attempts == [b"\x16"]
        assert record.id == "123:77" and commands.count(b"LOGIN") == 1
        assert b'EXAMINE "INBOX"' in commands
        assert b"UID FETCH 77 (UID BODY.PEEK[])" in commands


def test_rejected_login_does_not_retry(monkeypatch):
    from jarvis_connectors import mail as mail_module

    with local_imap(mail()) as (obj, commands):
        rows = mail_module._addresses(obj.host, obj.port)
        monkeypatch.setattr(mail_module, "_addresses", lambda *a: rows * 2)
        obj.password = "wrong"
        with pytest.raises(RuntimeError, match="^imap_login_rejected$") as exc:
            list(obj.items(1, {}))
        assert reason(exc.value) == "imap_login_rejected"
        assert commands.count(b"LOGIN") == 1
