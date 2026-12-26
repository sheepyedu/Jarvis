import email.policy
import hashlib
import imaplib
import ipaddress
import re
import socket
import ssl
import time
from email.parser import BytesParser
from email.utils import getaddresses, parsedate_to_datetime
from pathlib import Path

from bs4 import BeautifulSoup

from .core import Item, utc


def parse(raw, uid, login="", timestamp=None, *, require_headers=False, **meta):
    msg = BytesParser(policy=email.policy.default).parsebytes(raw)
    if require_headers and not msg.keys():
        raise RuntimeError("invalid_message")
    body = msg.get_body(preferencelist=("plain", "html"))
    text = ""
    if body:
        try:
            text = body.get_content()
        except (LookupError, UnicodeError):
            text = body.get_payload(decode=True).decode("utf-8", "replace")
        if body.get_content_type() == "text/html":
            soup = BeautifulSoup(text, "html.parser")
            for tag in soup(["script", "style", "head", "template"]):
                tag.decompose()
            text = soup.get_text(" ", strip=True)
    sender = str(msg.get("From", ""))
    addresses = [v.casefold() for _, v in getaddresses([sender])]
    if timestamp is None:
        try:
            date = parsedate_to_datetime(str(msg["Date"]))
            if date.tzinfo:
                timestamp = date.timestamp()
        except (TypeError, ValueError, OverflowError):
            pass
    meta.update(
        to=str(msg.get("To", "")),
        cc=str(msg.get("Cc", "")),
        message_id=str(msg.get("Message-ID", "")),
        in_reply_to=str(msg.get("In-Reply-To", "")),
        from_matches_account=login.casefold() in addresses if login else None,
        attachments=[
            p.get_filename() for p in msg.iter_attachments() if p.get_filename()
        ],
        partial=body is None,
    )
    return Item(
        uid,
        utc(timestamp) if timestamp is not None else "",
        str(msg.get("Subject", "")),
        text.strip(),
        sender,
        meta=meta,
    )


class Eml:
    def __init__(self, path):
        self.path = Path(path).resolve()

    def identity(self):
        return str(self.path)

    def items(self, limit, previous):
        files = (
            [self.path]
            if self.path.is_file()
            else sorted(
                self.path.glob("*.eml"), key=lambda p: p.stat().st_mtime, reverse=True
            )
        )
        if not files:
            raise FileNotFoundError()
        for p in files[:limit]:
            if p.suffix.lower() != ".eml" or p.is_symlink():
                raise ValueError()
            raw = p.read_bytes()
            yield parse(raw, hashlib.sha256(raw).hexdigest(), require_headers=True)


def ok(response):
    status, values = response
    if status != "OK":
        raise RuntimeError("imap_failed")
    return values


def validate_imap(host, user, password, port, folder):
    """Reject URLs, injected commands and unsupported LOGIN literals before any I/O."""
    if not isinstance(host, str) or "%" in host:
        raise RuntimeError("imap_host")
    try:
        ipaddress.ip_address(host)
    except ValueError:
        if len(host) > 253 or any(
            not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", name)
            for name in host.split(".")
        ):
            raise RuntimeError("imap_host") from None
    if type(port) is not int or not 1 <= port <= 65535:
        raise RuntimeError("imap_port")
    if not re.fullmatch(r"[ -~]+", user) or user != user.strip():
        raise RuntimeError("imap_address")
    if not re.fullmatch(r"[ -~]+", password) or not password.strip():
        raise RuntimeError("imap_password")
    if not re.fullmatch(r"[ -~]+", folder) or not folder.strip():
        raise RuntimeError("imap_folder")


def quoted(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _addresses(host, port):
    """Keep the resolver's first choice, then try the other family before duplicates."""
    rows = list(dict.fromkeys(socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)))
    if not rows:
        raise socket.gaierror("no_addresses")
    for i, row in enumerate(rows):
        if row[0] != rows[0][0]:
            rows.insert(1, rows.pop(i))
            break
    return rows


class _VerifiedIMAP(imaplib.IMAP4_SSL):
    """Select a route only after both TCP and verified TLS have succeeded."""

    def _create_socket(self, timeout):
        deadline = time.monotonic() + timeout
        addresses = _addresses(self.host, self.port)
        for index, (family, kind, proto, _, address) in enumerate(addresses):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("imap_connect_timeout")
            last = index == len(addresses) - 1
            # Reserve time for a second family if the first route silently drops packets.
            attempt_end = deadline if last else min(deadline, time.monotonic() + 10)
            try:
                with socket.socket(family, kind, proto) as raw:
                    raw.settimeout(max(0.001, attempt_end - time.monotonic()))
                    raw.connect(address)
                    raw.settimeout(max(0.001, attempt_end - time.monotonic()))
                    secure = self.ssl_context.wrap_socket(raw, server_hostname=self.host)
            except ssl.SSLEOFError:
                if last:
                    raise
                continue
            except ssl.SSLError:
                # In particular, never work around a failed certificate check.
                raise
            except OSError as exc:
                if last:
                    raise ConnectionError("imap_connection_failed") from exc
                continue
            secure.settimeout(timeout)
            return secure


class Imap:
    def __init__(self, host, user, password, port=993, folder="INBOX", context=None):
        validate_imap(host, user, password, port, folder)
        self.host, self.user, self.password, self.port, self.folder = (
            host,
            user,
            password,
            port,
            folder,
        )
        self.context = context or ssl.create_default_context()

    def identity(self):
        return f"{self.user}@{self.host}:{self.port}/{self.folder}"

    @property
    def login_name(self):
        # imaplib quotes the password, but passes the username through unchanged.
        return (
            self.user
            if re.fullmatch(r"[A-Za-z0-9_+.@-]+", self.user)
            else quoted(self.user)
        )

    def items(self, limit, previous):
        folder = quoted(self.folder)
        with _VerifiedIMAP(
            self.host, self.port, ssl_context=self.context, timeout=25
        ) as server:
            try:
                ok(server.login(self.login_name, self.password))
            except imaplib.IMAP4.abort:
                raise
            except imaplib.IMAP4.error:
                raise RuntimeError("imap_login_rejected") from None
            ok(server.select(folder, readonly=True))
            validity = server.response("UIDVALIDITY")[1][0]
            if not validity or not validity.isdigit():
                raise RuntimeError("imap_uidvalidity")
            uids = ok(server.uid("SEARCH", None, "ALL"))[0].split()
            for uid in reversed(uids[-limit:]):
                if not uid.isdigit():
                    raise RuntimeError("imap_uid")
                key = (validity + b":" + uid).decode()
                if key in previous:
                    yield previous[key]
                    continue
                part = ok(server.uid("FETCH", uid, "(UID BODY.PEEK[])"))
                raw = next(
                    (
                        x[1]
                        for x in part
                        if isinstance(x, tuple)
                        and re.search(rb"\bUID " + uid + rb"\b", x[0])
                    ),
                    None,
                )
                if not raw:
                    raise RuntimeError("imap_fetch")
                yield parse(raw, key, self.user, folder=self.folder)
