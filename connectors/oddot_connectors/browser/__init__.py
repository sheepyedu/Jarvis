"""Browser visits, not proof that content was read."""

import json
import sqlite3
from contextlib import closing
from datetime import datetime

from .engine import Engine, Problem

__all__ = ["BrowserConnector", "Problem"]


def fmt(t):
    return (
        datetime.fromtimestamp(t / 1000).astimezone().isoformat(timespec="milliseconds")
        if t
        else None
    )


def millis(iso):
    dt = datetime.fromisoformat(iso)
    return int(dt.timestamp() * 1000)


class BrowserConnector(Engine):
    def reader(self):
        if not self.db.exists():
            raise Problem("no_cache")
        db = sqlite3.connect(self.db.as_uri() + "?mode=ro", uri=True, timeout=8)
        db.execute("pragma query_only=on")
        db.row_factory = sqlite3.Row
        return db

    def status(self):
        info = {
            "bound": self.settings.exists(),
            "paused": self.paused.exists(),
            "available": 0,
            "profiles": [],
        }
        if self.settings.exists():
            info["selection"] = json.loads(self.settings.read_text())["profiles"]
        bg = self.home / "background.json"
        if bg.exists():
            last = json.loads(bg.read_text())
            info["background"] = {
                "time": fmt(last["time"] * 1000),
                "errors": last["errors"],
                "verified": not last["errors"]
                and bool(last["results"])
                and sorted(last["results"]) == info.get("selection"),
            }
        if not self.db.exists():
            return info
        with closing(self.reader()) as db:
            for r in db.execute("""SELECT p.profile,p.last_ok,p.last_attempt,p.error,p.stats,
               count(v.id) available,count(distinct v.page) pages,count(distinct v.host) domains,
               min(v.ts) earliest,max(v.ts) latest,count(v.duration_ms) timed,
               sum(v.remote) synced_from_elsewhere FROM progress p
               LEFT JOIN visits v ON p.profile=v.profile GROUP BY p.profile ORDER BY p.profile"""):
                d = dict(r)
                for k in ["last_ok", "last_attempt"]:
                    d[k] = fmt((d[k] or 0) * 1000)
                for k in ["earliest", "latest"]:
                    d[k] = fmt(d[k])
                d["stats"] = json.loads(d["stats"] or "{}")
                info["profiles"].append(d)
                info["available"] += r["available"]
        return info

    def search(
        self,
        keyword="",
        profile="",
        domain="",
        kind="",
        start="",
        end="",
        min_seconds=0,
        local_only=False,
        limit=20,
        cursor="",
        view="visits",
    ):
        if not 1 <= limit <= 10000 or min_seconds < 0:
            raise Problem("invalid_limit")
        if not self.db.exists():
            return []
        cond = ["1"]
        args = []
        for value, expr in [
            (keyword, "instr(lower(title||' '||url),lower(?))"),
            (profile, "profile=?"),
            (kind, "kind=?"),
        ]:
            if value:
                cond.append(expr)
                args.append(value)
        if domain:
            cond.append("(host=? OR substr(host,-length(?)-1)='.'||?)")
            args.extend([domain.lower().strip(".")] * 3)
        if start:
            cond.append("ts>=?")
            args.append(millis(start))
        if end:
            cond.append("ts<?")
            args.append(millis(end))
        if min_seconds:
            cond.append("duration_ms>=?")
            args.append(min_seconds * 1000)
        if local_only:
            cond.append("remote=0")
        if cursor:
            if view != "visits":
                raise Problem("cursor_requires_visits")
            t, source, vid = cursor.split("|")
            cond.append("(ts,profile,id)<(?,?,?)")
            args.extend([int(t), source, vid])
        where = " WHERE " + " AND ".join(cond)
        if view == "visits":
            sql = (
                "SELECT * FROM visits"
                + where
                + " ORDER BY ts DESC,profile DESC,id DESC LIMIT ?"
            )
        elif view == "pages":
            sql = (
                """WITH ranked AS (SELECT *,count(*) OVER (PARTITION BY profile,page) visits,
                 min(ts) OVER (PARTITION BY profile,page) earliest,
                 row_number() OVER (PARTITION BY profile,page ORDER BY ts DESC,id DESC) position
                 FROM visits"""
                + where
                + """) SELECT profile,page,host,title,url,kind,visits,earliest,ts
                 FROM ranked WHERE position=1 ORDER BY visits DESC,ts DESC,page LIMIT ?"""
            )
        elif view == "reading":
            # These are explicit evidence flags, not a reading-completion score.
            sql = (
                """WITH candidates AS (SELECT *,row_number() OVER
                  (PARTITION BY profile,page ORDER BY ts DESC,id DESC) AS pos
                  FROM visits"""
                + where
                + """) SELECT profile,page,host,
                max(CASE WHEN pos=1 THEN title END) title,max(CASE WHEN pos=1 THEN url END) url,
                max(CASE WHEN pos=1 THEN kind END) kind,count(*) visits,
                count(distinct date(ts/1000,'unixepoch','+8 hours')) days,
                max(duration_ms) longest_ms, sum(remote=1) from_sync,
                min(ts) earliest,max(ts) ts FROM candidates GROUP BY profile,page
                HAVING days>=2 OR longest_ms>=60000 OR kind IN ('paper','research')
                ORDER BY ts DESC, profile,page LIMIT ?"""
            )
        elif view == "domains":
            sql = (
                "SELECT profile,host,count(*) visits,count(distinct page) pages,min(ts) earliest,max(ts) ts FROM visits"
                + where
                + " GROUP BY profile,host ORDER BY visits DESC,ts DESC,host LIMIT ?"
            )
        else:
            raise Problem("unknown_view")
        with closing(self.reader()) as db:
            result = []
            for r in db.execute(sql, [*args, limit]):
                d = dict(r)
                if view == "visits":
                    d["time"] = fmt(d["ts"])
                    d["cursor"] = f"{d['ts']}|{d['profile']}|{d['id']}"
                else:
                    d["earliest"] = fmt(d["earliest"])
                    d["latest"] = fmt(d.pop("ts"))
                if view == "reading":
                    d["signals"] = [
                        reason
                        for reason, match in (
                            ("multiple_days", d["days"] >= 2),
                            ("visit_60s", (d["longest_ms"] or 0) >= 60000),
                            ("research_url", d["kind"] in ("paper", "research")),
                        )
                        if match
                    ]
                result.append(d)
            return result
