"""GitHub read-only development timeline."""

import json
import sqlite3
from contextlib import closing
from datetime import datetime

from .api import OfficialCLI, Problem, UserTokenHTTP
from .engine import Engine

__all__ = ["GitHubConnector", "OfficialCLI", "Problem", "UserTokenHTTP"]


def fmt(ms):
    if ms:
        return (
            datetime.fromtimestamp(ms / 1000)
            .astimezone()
            .isoformat(timespec="milliseconds")
        )
    return None


def millis(s):
    t = datetime.fromisoformat(s)
    return int(t.timestamp() * 1000)


class GitHubConnector(Engine):
    def reader(self):
        db = sqlite3.connect(self.db.as_uri() + "?mode=ro", uri=True, timeout=10)
        db.row_factory = sqlite3.Row
        db.execute("pragma query_only=on")
        return db

    def status(self):
        result = {"bound": self.settings.exists(), "paused": self.paused.exists()}
        if result["bound"]:
            cfg = json.loads(self.settings.read_text())
            result.update(login=cfg["login"], selected=len(cfg["ids"]))
        for key in ("status", "background"):
            f = self.home / (key + ".json")
            if f.exists():
                rec = json.loads(f.read_text())
                rec["time"] = fmt(rec["time"] * 1000)
                result[key] = rec
        if self.db.exists():
            with closing(self.reader()) as db:
                result.update(
                    dict(
                        db.execute(
                            """SELECT count(*) active_repos,coalesce(sum(private),0) private_repos FROM repos WHERE active"""
                        ).fetchone()
                    )
                )
                result.update(
                    dict(
                        db.execute("""SELECT count(*) available,coalesce(sum(mine),0) mine,
                     count(*)-count(mine) unattributed,min(ts) earliest,max(ts) latest FROM events e JOIN repos r ON r.id=e.repo WHERE r.active""").fetchone()
                    )
                )
                for k in ("earliest", "latest"):
                    result[k] = fmt(result[k])
                result["kinds"] = [
                    dict(row)
                    for row in db.execute(
                        """SELECT kind,count(*) total,coalesce(sum(mine),0) mine FROM events e JOIN repos r ON r.id=e.repo WHERE r.active GROUP BY kind ORDER BY total DESC"""
                    )
                ]
        return result

    def repos(self):
        if not self.db.exists():
            return []
        with closing(self.reader()) as db:
            rows = db.execute("""SELECT r.name,r.private,r.branch,r.last_ok,r.error,count(e.id) available,
              coalesce(sum(e.mine),0) mine,max(e.ts) latest FROM repos r LEFT JOIN events e ON r.id=e.repo
              WHERE r.active GROUP BY r.id ORDER BY latest DESC,r.name""")
            return [
                dict(
                    dict(r),
                    latest=fmt(r["latest"]),
                    last_ok=fmt((r["last_ok"] or 0) * 1000),
                )
                for r in rows
            ]

    def search(
        self,
        keyword="",
        repo="",
        actor="",
        kind="",
        state="",
        number=None,
        mine=False,
        public_only=False,
        start="",
        end="",
        limit=20,
        cursor="",
        event_id="",
    ):
        if not self.db.exists():
            return []
        if not 1 <= limit <= 10000:
            raise Problem("invalid_limit")
        terms = ["r.active=1"]
        args = []
        for val, sql in [
            (keyword, "instr(lower(e.title||' '||e.body),lower(?))"),
            (repo, "lower(r.name)=lower(?)"),
            (actor, "lower(e.actor)=lower(?)"),
            (kind, "e.kind=?"),
            (state, "lower(e.state)=lower(?)"),
            (number, "e.number=?"),
            (event_id, "e.id=?"),
        ]:
            if val:
                terms.append(sql)
                args.append(val)
        if mine:
            terms.append("e.mine=1")
        if public_only:
            terms.append("r.private=0")
        if start:
            terms.append("e.ts>=?")
            args.append(millis(start))
        if end:
            terms.append("e.ts<?")
            args.append(millis(end))
        if cursor:
            t, rid, eid = cursor.split("|", 2)
            terms.append("(e.ts,e.repo,e.id)<(?,?,?)")
            args.extend([int(t), rid, eid])
        sql = (
            """SELECT e.*,r.name as repository,r.private FROM events e JOIN repos r ON r.id=e.repo WHERE """
            + " AND ".join(terms)
            + " ORDER BY e.ts DESC,e.repo DESC,e.id DESC LIMIT ?"
        )
        with closing(self.reader()) as db:
            return [
                dict(
                    dict(r),
                    time=fmt(r["ts"]),
                    mine=None if r["mine"] is None else bool(r["mine"]),
                    cursor=f"{r['ts']}|{r['repo']}|{r['id']}",
                )
                for r in db.execute(sql, [*args, limit])
            ]
