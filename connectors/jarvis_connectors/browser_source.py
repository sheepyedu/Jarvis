"""Read filtered browser records into the common Jarvis source contract."""

from datetime import UTC, datetime

from .browser import BrowserConnector, Problem
from .core import Item, digest


class BrowserSource:
    def __init__(self, connector=None):
        self.connector = connector or BrowserConnector()

    def identity(self):
        if not self.connector.settings.exists():
            raise Problem("not_bound")
        return "browser:" + digest(str(self.connector.library))

    def items(self, limit, previous):
        self.identity()
        for r in self.connector.search(limit=limit):
            yield Item(
                id=r["profile"] + ":" + r["id"],
                updated=datetime.fromtimestamp(r["ts"] / 1000, UTC).isoformat(
                    timespec="milliseconds"
                ),
                title=r["title"],
                body=r["host"],
                url=r["url"],
                actor="",
                meta={
                    "profile": r["profile"],
                    "created_ms": r["ts"],
                    "domain": r["host"],
                    "kind": r["kind"],
                    "page": r["page"],
                    "duration_ms": r["duration_ms"],
                    "remote": r["remote"],
                    "partial": True,
                    "event": "browser_visit",
                },
            )
