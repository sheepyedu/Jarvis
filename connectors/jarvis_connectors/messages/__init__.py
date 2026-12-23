"""Public SDK for authorized local Apple Messages, with no network calls."""

import json
from datetime import datetime

from .engine import MessagesConnector as Engine
from .engine import Problem, readonly

__all__ = ["MessagesConnector", "Problem"]


def formatted(t):
    return (
        datetime.fromtimestamp(t / 1000).astimezone().isoformat(timespec="milliseconds")
        if t
        else None
    )


def millis(s):
    value = datetime.fromisoformat(s)
    return int(value.timestamp() * 1000)


class MessagesConnector(Engine):
    def status(self):
        result = json.loads(self.state.read_text()) if self.state.exists() else {}
        result.update(
            bound=self.settings.exists(),
            paused=self.paused.exists(),
            cached=self.db.exists(),
        )
        for key in ("last_ok", "last_attempt"):
            if key in result:
                result[key] = formatted(result[key] * 1000)
        if self.db.exists():
            with readonly(self.db) as db:
                if not db.execute(
                    "SELECT 1 FROM sqlite_master WHERE name='events'"
                ).fetchone():
                    return result
                result.update(
                    dict(
                        db.execute("""SELECT count(*) available,count(distinct chat_id) chats,
                    coalesce(sum(mine),0) mine,min(ts) earliest,max(ts) latest FROM events""").fetchone()
                    )
                )
                for k in ("earliest", "latest"):
                    result[k] = formatted(result[k])
                result["services"] = dict(
                    db.execute("SELECT service,count(*) FROM events GROUP BY service")
                )
                result["kinds"] = dict(
                    db.execute("SELECT kind,count(*) FROM events GROUP BY kind")
                )
        return result

    def chats(self):
        if not self.db.exists():
            return []
        with readonly(self.db) as db:
            return [
                dict(dict(r), latest=formatted(r["latest"]))
                for r in db.execute("""SELECT chat_id,chat,
                group_concat(distinct service) services,count(*) available,sum(mine) mine,max(ts) latest
                FROM events GROUP BY chat_id ORDER BY latest DESC""")
            ]

    def search(
        self,
        keyword="",
        chat="",
        sender="",
        service="",
        start="",
        end="",
        mine=None,
        limit=20,
        message_id="",
        cursor=None,
    ):
        if not 1 <= limit <= 10000:
            raise Problem("invalid_limit")
        if not self.db.exists():
            return []
        where = ["1"]
        args = []
        for value, condition in [
            (keyword, "instr(lower(body),lower(?))"),
            (chat, "instr(lower(chat||chat_id),lower(?))"),
            (sender, "instr(lower(actor||actor_id),lower(?))"),
            (service, "lower(service)=lower(?)"),
            (message_id, "id=?"),
        ]:
            if value:
                where.append(condition)
                args.append(value)
        if start:
            where.append("ts>=?")
            args.append(millis(start))
        if end:
            where.append("ts<?")
            args.append(millis(end))
        if mine is not None:
            where.append("mine=?")
            args.append(int(mine))
        if cursor:
            ms, mid, cid = cursor.split(":")
            where.append("(ts,id,chat_id)<(?,?,?)")
            args.extend([int(ms), mid, cid])
        args.append(limit)
        with readonly(self.db) as db:
            rows = db.execute(
                "SELECT * FROM events WHERE "
                + " AND ".join(where)
                + " ORDER BY ts DESC,id DESC,chat_id DESC LIMIT ?",
                args,
            )
            return [
                dict(
                    dict(r),
                    time=formatted(r["ts"]),
                    mine=bool(r["mine"]),
                    attachment=bool(r["attachment"]),
                    cursor=f"{r['ts']}:{r['id']}:{r['chat_id']}",
                )
                for r in rows
            ]
