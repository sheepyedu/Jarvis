"""Project references onto Jarvis Items without reading conversations."""

from datetime import UTC, datetime

from .core import Item
from .local_agents import LocalAgents, sources


class LocalAgentSource:
    def __init__(self, kind, connector=None):
        if kind not in sources.PROVIDERS:
            raise ValueError("source")
        self.kind = kind
        self.connector = connector or LocalAgents()

    def identity(self):
        return self.kind + ":local"

    def items(self, limit, previous):
        for r in self.connector.search(self.kind, limit=limit):
            provider = self.kind
            native_id = r["id"]
            if self.kind == "orca" and r.get("native_id"):
                provider = r["origin"]
                native_id = r["native_id"]
            key = f"{provider}:local:{native_id}"
            if not r["updated"]:
                continue
            yield Item(
                id=key,
                updated=datetime.fromtimestamp(r["updated"] / 1000, UTC).isoformat(),
                title=provider + " · local",
                body="",
                meta={
                    **r,
                    "reference_only": True,
                    "canonical_ref": key,
                    "partial": True,
                    "time_basis": "session_activity_or_file_mtime",
                },
            )
