"""Expose a filtered view of the local GitHub cache for the Jarvis host."""

import json
from datetime import UTC, datetime

from .core import Item
from .github import GitHubConnector, Problem


class GitHubSource:
    def __init__(self, connector=None, *, mine=False, public_only=False):
        self.connector = connector or GitHubConnector()
        self.mine = mine
        self.public_only = public_only

    def identity(self):
        if not self.connector.settings.exists():
            raise Problem("not_bound")
        return "github:" + json.loads(self.connector.settings.read_text())["uid"]

    def items(self, limit, previous):
        self.identity()
        for r in self.connector.search(
            limit=limit, mine=self.mine, public_only=self.public_only
        ):
            yield Item(
                id=r["repo"] + ":" + r["id"],
                updated=datetime.fromtimestamp(r["updated"] / 1000, UTC).isoformat(
                    timespec="milliseconds"
                ),
                title=r["title"],
                body=r["body"],
                actor=r["actor"] or "",
                url=r["url"],
                meta={
                    **{
                        k: r[k]
                        for k in [
                            "repository",
                            "repo",
                            "private",
                            "kind",
                            "mine",
                            "actor_id",
                            "state",
                            "parent",
                            "number",
                            "partial",
                        ]
                    },
                    "created_ms": r["ts"],
                },
            )
