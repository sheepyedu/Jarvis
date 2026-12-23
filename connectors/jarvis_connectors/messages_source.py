"""Expose only filtered Messages data through the common Jarvis Item protocol."""

import json
from datetime import UTC, datetime

from .core import Item
from .messages import MessagesConnector, Problem


class MessagesSource:
    def __init__(self, connector=None):
        self.connector = connector or MessagesConnector()

    def identity(self):
        if not self.connector.settings.exists():
            raise Problem("not_bound")
        return "messages:" + json.loads(self.connector.settings.read_text())["source"]

    def items(self, limit, previous):
        self.identity()
        for r in self.connector.search(limit=limit):
            yield Item(
                id=r["id"] + ":" + r["chat_id"],
                updated=datetime.fromtimestamp(r["updated"] / 1000, UTC).isoformat(
                    timespec="milliseconds"
                ),
                title=r["chat"],
                body=r["body"],
                actor=r["actor"],
                meta={
                    "chat_id": r["chat_id"],
                    "message_id": r["id"],
                    "sender_id": r["actor_id"],
                    "created_ms": r["ts"],
                    "mine": r["mine"],
                    "service": r["service"],
                    "parent": r["parent"],
                    "kind": r["kind"],
                    "partial": r["attachment"] or r["kind"] != "text",
                },
            )
