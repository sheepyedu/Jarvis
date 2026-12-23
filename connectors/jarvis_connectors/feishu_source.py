"""Optional read-only projection onto the shared Jarvis Item/Source protocol.

Reads the current, visible local Feishu history. Does not run remote sync or
persist another copy unless the caller explicitly passes it to Store.sync.
"""

import json
from contextlib import closing
from datetime import UTC, datetime

from .core import Item
from .feishu import FeishuConnector, Problem
from .feishu.query import clean


class FeishuSource:
    def __init__(self, connector: FeishuConnector):
        self.connector = connector

    def identity(self) -> str:
        cfg = json.loads((self.connector.home / "settings.json").read_text())
        return f"feishu:{cfg['app']}:{cfg['user']}"

    def items(self, limit, previous):
        if not 1 <= limit <= 10000:
            raise ValueError("limit")
        cfg = json.loads((self.connector.home / "settings.json").read_text())
        sql = """
            SELECT m.*, c.name AS conversation, p.name AS author
            FROM messages m JOIN chats c ON c.id=m.chat
            LEFT JOIN people p ON p.id=m.sender
            WHERE c.active AND NOT m.deleted AND m.kind!='system'
            ORDER BY m.ts DESC, m.id DESC LIMIT ?
        """
        with closing(self.connector.connect()) as db:
            account = db.execute("SELECT uid FROM account").fetchone()
            if not account or account["uid"] != cfg["user"]:
                raise Problem("account_changed")
            rows = db.execute(sql, (limit,)).fetchall()
        for row in rows:
            yield Item(
                id=row["id"],
                updated=datetime.fromtimestamp(row["updated"] / 1000, UTC).isoformat(
                    timespec="milliseconds"
                ),
                title=row["conversation"],
                body=clean(row["text"]),
                actor=row["author"] or row["sender"],
                meta={
                    "chat_id": row["chat"],
                    "created_ms": row["ts"],
                    "sender_id": row["sender"],
                    "mine": bool(row["mine"]),
                    "kind": row["kind"],
                    "parent": row["parent"],
                    "thread": row["thread"],
                    "partial": row["kind"] not in ("text", "post")
                    or len(row["text"]) > 3000,
                },
            )
