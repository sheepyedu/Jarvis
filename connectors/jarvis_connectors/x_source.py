from datetime import UTC, datetime

from .core import Item
from .x import XConnector


class XSource:
    def __init__(self, connector=None):
        self.connector = connector or XConnector()

    def identity(self):
        return "x:" + self.connector.settings()["account"]

    def items(self, limit, previous):
        for r in self.connector.search(limit=limit):
            yield Item(
                id=r["kind"] + ":" + r["id"],
                updated=datetime.fromtimestamp(r["sort_ms"] / 1000, UTC).isoformat(),
                title=r["kind"] + " · " + (r["author"] or "unknown"),
                body=r["body"],
                actor=r["author"] or "",
                url=r["url"],
                meta={
                    **{
                        k: r[k]
                        for k in [
                            "kind",
                            "account",
                            "partial",
                            "source",
                            "published",
                            "first_seen",
                            "last_seen",
                        ]
                    },
                    "time_basis": "published"
                    if r["kind"] in ("post", "reply") and r["published"]
                    else "observed",
                },
            )
