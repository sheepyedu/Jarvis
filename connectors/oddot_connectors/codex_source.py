"""Item projection uses only cached locators. Never reads transcripts or invokes SSH."""

from datetime import UTC, datetime

from .codex import CodexConnector, validate
from .core import Item


class CodexSource:
    def __init__(self, host="local", connector=None, *, subagents=False):
        self.host = validate(host)
        self.connector = connector or CodexConnector()
        self.subagents = subagents

    def identity(self):
        return "codex:" + self.host

    def items(self, limit, previous):
        for r in self.connector.search(
            self.host, limit=limit, subagents=self.subagents
        ):
            yield Item(
                id=self.host + ":" + r["id"],
                updated=datetime.fromtimestamp(r["updated"] / 1000, UTC).isoformat(),
                title="Codex · " + self.host,
                body="",
                meta={
                    **r,
                    "created_ms": r["created"],
                    "canonical_ref": f"codex:{self.host}:{r['id']}",
                    "partial": True,
                    "reference_only": True,
                    "time_basis": "thread_update",
                },
            )
