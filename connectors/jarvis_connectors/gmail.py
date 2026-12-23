import base64
from urllib.parse import quote

from .core import Http
from .mail import Imap, parse


class GmailImap(Imap):
    """Gmail read-only IMAP using a Google App Password over TLS 993."""

    def __init__(self, user, password, folder="INBOX", port=993, host="imap.gmail.com"):
        clean_user = user.strip()
        clean_pass = "".join(password.split())
        if "@" not in clean_user:
            raise RuntimeError("imap_address")
        super().__init__(host, clean_user, clean_pass, port, folder)

    def identity(self):
        return self.user.lower()


class Gmail(Http):
    def __init__(self, token):
        super().__init__("https://gmail.googleapis.com/gmail/v1/users/me", token)

    def identity(self):
        self.user = self.request("/profile")["emailAddress"]
        return self.user

    def raw(self, id):
        r = self.request(
            "/messages/" + id,
            params={"format": "raw", "fields": "id,threadId,labelIds,internalDate,raw"},
        )
        return r, base64.urlsafe_b64decode(r.pop("raw") + "===")

    def items(self, limit, previous):
        params = {"q": "-in:drafts", "includeSpamTrash": "false"}
        seen = set()
        while limit:
            params["maxResults"] = min(100, limit)
            page = self.request("/messages", params=params)
            for msg in page.get("messages", []):
                id = msg["id"]
                if id in previous:
                    yield previous[id]
                else:
                    r, raw = self.raw(id)
                    item = parse(
                        raw,
                        id,
                        self.user,
                        int(r["internalDate"]) / 1000,
                        thread=r["threadId"],
                        sent="SENT" in r.get("labelIds", []),
                    )
                    item.url = (
                        "https://mail.google.com/mail/u/?authuser="
                        + quote(self.user, safe="")
                        + "#all/"
                        + r["threadId"]
                    )
                    yield item
                limit -= 1
                if not limit:
                    return
            cursor = page.get("nextPageToken")
            if not cursor:
                return
            if cursor in seen:
                raise RuntimeError("invalid_cursor")
            seen.add(cursor)
            params["pageToken"] = cursor
