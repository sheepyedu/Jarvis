"""Jarvis X integration. Posts and actions are deliberately kept distinct."""

import sqlite3
from contextlib import closing, nullcontext
from datetime import datetime
from zipfile import BadZipFile

from .archive import ingest
from .engine import ACTIONS, SCHEMA, Engine, Problem, atomic, handle, now

__all__ = ["ACTIONS", "Problem", "XConnector"]


def fmt(t):
    return (
        datetime.fromtimestamp(t / 1000).astimezone().isoformat(timespec="seconds")
        if t
        else None
    )


class XConnector(Engine):
    def verify_archive_id(self, account_id):
        cfg = self.settings()
        if cfg.get("archive_uid") and account_id != cfg["archive_uid"]:
            raise Problem("account_changed")
        cfg["archive_uid"] = account_id
        atomic(self.cfg, cfg)

    def import_archive(self, path):
        return ingest(self, path)

    def bind_archive(self, account, kinds, path):
        """Validate and import the entire ZIP before publishing an archive binding."""
        if path.is_symlink() or not path.is_file() or path.suffix.lower() != ".zip":
            raise Problem("archive_required")
        if self.paused.exists():
            raise Problem("paused")
        user = handle(account)
        if not kinds or not set(kinds) <= ACTIONS - {"history"}:
            raise Problem("invalid_scope")
        old = self.settings() if self.cfg.exists() else {}
        if old and old.get("account") != user:
            raise Problem("account_changed")
        cfg = {"account": user, "kinds": sorted(set(kinds)), "mode": "archive"}

        class Import(Engine):
            def settings(self):
                return cfg

            def writer(self, _cfg):
                return nullcontext(db)

            def verify_archive_id(self, uid):
                if old.get("archive_uid") not in (None, uid):
                    raise Problem("account_changed")
                cfg["archive_uid"] = uid

        self.home.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.db.touch(mode=0o600, exist_ok=True)
        with closing(sqlite3.connect(self.db, timeout=10)) as db, db:
            db.executescript(SCHEMA)
            db.execute("BEGIN IMMEDIATE")
            if db.execute(
                "SELECT 1 FROM events WHERE account<>? LIMIT 1", (user,)
            ).fetchone():
                raise Problem("different_cache")
            try:
                report = ingest(Import(self.home), path)
            except (
                BadZipFile,
                KeyError,
                AttributeError,
                TypeError,
                ValueError,
                NotImplementedError,
            ) as exc:
                raise Problem("archive_format") from exc
            if not report["files"]:
                raise Problem("archive_no_category")
            if not report["observed"]:
                raise Problem("archive_empty")
            if (
                self.paused.exists()
                or (self.settings() if self.cfg.exists() else {}) != old
            ):
                raise Problem("binding_changed")
            cfg.update(archive_at=now(), archive_count=report["observed"])
            # A malformed or wrong-account archive cannot change the prior scope or
            # publish partial batches. An interrupted commit leaves no false receipt.
            db.commit()
            atomic(self.cfg, cfg)
        return report

    def status(self):
        from . import native

        result = {
            "bound": self.cfg.exists(),
            "paused": self.paused.exists(),
            "registered": native.MANIFEST.exists(),
            "available": 0,
            "last_browser_batch": None,
        }
        if not self.cfg.exists():
            return result
        cfg = self.settings()
        result.update(account=cfg["account"], kinds=cfg["kinds"])
        if cfg.get("mode") == "archive":
            result.update(
                mode="archive",
                archive_at=cfg["archive_at"],
                archive_count=cfg["archive_count"],
            )
        if not self.db.exists():
            return result
        with closing(self.read()) as db:
            r = db.execute(
                "SELECT at,category,n FROM observations WHERE account=?",
                (cfg["account"],),
            ).fetchone()
            if r and cfg.get("mode") != "archive":
                result["last_browser_batch"] = {
                    "at": fmt(r["at"]),
                    "category": r["category"],
                    "count": r["n"],
                }
            result["counts"] = {
                k: n
                for k, n in db.execute(
                    "SELECT kind,count(*) FROM events WHERE account=? GROUP BY kind",
                    (cfg["account"],),
                )
                if k in cfg["kinds"]
            }
            result["available"] = sum(result["counts"].values())
        return result

    def search(
        self,
        kind="",
        author="",
        keyword="",
        mine=False,
        limit=20,
        start="",
        end="",
        cursor="",
    ):
        cfg = self.settings()
        if not self.db.exists():
            return []
        if not 1 <= limit <= 10000:
            raise Problem("invalid_limit")
        cond = ["account=?", "kind in (" + ",".join("?" for _ in cfg["kinds"]) + ")"]
        args = [cfg["account"], *cfg["kinds"]]
        for val, sql in [
            (kind, "kind=?"),
            (author.lstrip("@").lower(), "author=?"),
            (keyword, "instr(lower(body),lower(?))"),
        ]:
            if val:
                cond.append(sql)
                args.append(val)
        if mine:
            cond.append("kind IN ('post','reply') AND author=account")
        for val, sign in [(start, ">="), (end, "<")]:
            if val:
                d = datetime.fromisoformat(val)
                cond.append("sort_ms" + sign + "?")
                args.append(int(d.timestamp() * 1000))
        if cursor:
            t, k, pid = cursor.split("|")
            cond.append("(sort_ms,kind,id)<(?,?,?)")
            args.extend([int(t), k, pid])
        sql = (
            """SELECT * FROM (SELECT *,CASE WHEN kind IN ('post','reply') THEN coalesce(published,first_seen)
        ELSE first_seen END AS sort_ms FROM events) WHERE """
            + " AND ".join(cond)
            + " ORDER BY sort_ms DESC,kind DESC,id DESC LIMIT ?"
        )
        with closing(self.read()) as db:
            return [
                dict(
                    dict(r),
                    url="https://x.com/" + (r["author"] or "i") + "/status/" + r["id"],
                    published_at=fmt(r["published"]),
                    observed_at=fmt(r["first_seen"]),
                    cursor=f"{r['sort_ms']}|{r['kind']}|{r['id']}",
                )
                for r in db.execute(sql, [*args, limit])
            ]
