"""Account-bound local snapshots. Basic identifiers and bounded text only."""

import fcntl
import json
import os
import re
import sqlite3
import tempfile
import time
from contextlib import closing, contextmanager
from datetime import datetime
from pathlib import Path

from .. import accounts, filter_gate
from .api import API, CHILDREN, CONNECTIONS, Problem

HOME = accounts.root() / "github"
SCHEMA = """
CREATE TABLE IF NOT EXISTS account(uid TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS repos(id TEXT PRIMARY KEY,name TEXT,private INTEGER,branch TEXT,tip TEXT,
active INTEGER,last_ok INTEGER,last_attempt INTEGER,error TEXT,commit_check INTEGER);
CREATE TABLE IF NOT EXISTS events(repo TEXT,id TEXT,kind TEXT,ts INTEGER,updated INTEGER,
actor TEXT,actor_id TEXT,mine INTEGER,number INTEGER,parent TEXT,title TEXT,body TEXT,
url TEXT,state TEXT,partial INTEGER,PRIMARY KEY(repo,id));
CREATE INDEX IF NOT EXISTS by_time ON events(ts);
CREATE INDEX IF NOT EXISTS by_kind ON events(kind,repo);
"""
SECRET = re.compile(
    r'(?i)-----BEGIN [^-]*PRIVATE KEY-----|(?:gh[pousr]_|github_pat_|sk-|xox[baprs]-|AKIA)[a-z0-9_\-]{8,}|(?:authorization|password|passphrase|access[_-]?key|secret|token|api[_-]?key|密码|密钥|验证码)\s*["\x27]*\s*[:=：]|bearer\s+\S+'
)


def clean(s, limit):
    s = s or ""
    if SECRET.search(s):
        return "[敏感内容已隐藏]"
    s = re.sub(r"(?s)```.*?(?:```|$)|~~~.*?(?:~~~|$)", "[代码块]", s)
    s = re.sub(
        r"(?im)^\s*(?:diff --git|@@ |--- a/|\+\+\+ b/).*\Z",
        "[补丁已省略]",
        s,
        flags=re.DOTALL,
    )
    s = re.sub(r"(?i)https?://\S+", "[链接]", s)
    s = re.sub(r"[\w+.-]+@[\w.-]+\.[A-Za-z]+", "[邮箱]", s)
    s = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f]", "", s).strip()
    return s[:limit]


def ms(value):
    return int(datetime.fromisoformat(value).timestamp() * 1000)


def write(path, obj):
    fd, tmp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(obj, f)
        os.replace(tmp, path)
    finally:
        Path(tmp).unlink(missing_ok=True)


def code(exc):
    return str(exc) if isinstance(exc, (Problem, filter_gate.FilterUnavailableError)) else type(exc).__name__


def record(
    uid, repo, key, kind, dt, updated, actor, number, parent, title, body, url, state
):
    actor = actor or {}
    actor_id = actor.get("id")
    title = title or ""
    body = body or ""
    text = clean(body, 4096)
    heading = clean(title, 300)
    url = url if url and url.startswith("https://github.com/") else ""
    return (
        repo,
        key,
        kind,
        ms(dt),
        ms(updated or dt),
        actor.get("login"),
        actor_id,
        None if not actor_id else int(actor_id == uid),
        number,
        parent,
        heading,
        text,
        url.split("?")[0].split("#")[0] if "?" in url else url,
        state,
        int(text != body or heading != title),
    )


def conversation(api, uid, rid, kind, x, number=None, parent=None, title=None):
    key = x["id"]
    actor = x.get("author")
    url = x.get("url")
    if kind == "releases":
        if x["isDraft"] or not x["publishedAt"]:
            return
        yield record(
            uid,
            rid,
            key,
            "release",
            x["publishedAt"],
            None,
            actor,
            None,
            None,
            x["name"] or x["tagName"],
            x["description"],
            url,
            "prerelease" if x["isPrerelease"] else "published",
        )
        return
    number = x.get("number", number)
    title = x.get("title", title)
    if kind != "threads":
        if kind == "review" and not x.get("submittedAt"):
            return
        dt = x.get("submittedAt") or x["createdAt"]
        state = "DRAFT" if x.get("isDraft") else x.get("state")
        event = {"prs": "pr", "issues": "issue", "discussions": "discussion"}.get(
            kind, kind
        )
        yield record(
            uid,
            rid,
            key,
            event,
            dt,
            x.get("updatedAt"),
            actor,
            number,
            parent,
            title,
            x.get("bodyText"),
            url,
            state,
        )
        if x.get("mergedAt"):
            yield record(
                uid,
                rid,
                key + ":merge",
                "merge",
                x["mergedAt"],
                None,
                x.get("mergedBy"),
                number,
                key,
                title,
                "",
                url,
                "MERGED",
            )
        elif x.get("closedAt"):
            yield record(
                uid,
                rid,
                key + ":closed",
                event + "_closed",
                x["closedAt"],
                None,
                None,
                number,
                key,
                title,
                "",
                url,
                "CLOSED",
            )
    for child in CHILDREN.get(kind, []):
        nested = x[CONNECTIONS[child][1]]
        for item in api.nodes(child, key, first=nested):
            yield from conversation(
                api,
                uid,
                rid,
                child,
                item,
                number,
                parent if kind == "threads" else key,
                title,
            )


class Engine:
    def __init__(self, home=HOME, transport=None):
        self.home = Path(home).expanduser().absolute()
        self.settings = self.home / "settings.json"
        self.db = self.home / "events.sqlite3"
        self.paused = self.home / "paused"
        if transport is None and (self.home/"use-token").exists():
            from ..auth import load
            from .api import UserTokenHTTP
            transport = UserTokenHTTP(lambda: load("github","default")["token"])
        self.api = API(transport)

    @contextmanager
    def locked(self):
        self.home.mkdir(mode=0o700, exist_ok=True, parents=True)
        with (self.home / "sync.lock").open("a") as f:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Problem("sync_busy") from None
            yield

    @contextmanager
    def writer(self, uid):
        self.db.touch(mode=0o600, exist_ok=True)
        with closing(sqlite3.connect(self.db, timeout=15)) as db:
            db.execute("PRAGMA secure_delete=ON")
            db.execute("PRAGMA temp_store=MEMORY")
            db.executescript(SCHEMA)
            row = db.execute("select uid from account").fetchone()
            if row and row[0] != uid:
                raise Problem("account_changed")
            db.execute("INSERT OR IGNORE INTO account VALUES(?)", (uid,))
            db.commit()
            yield db

    def probe(self):
        return self.api.identity()

    def discover(self):
        user, repos = self.api.discover()
        return {
            "login": user["login"],
            "repositories": [
                {
                    "repo": r["nameWithOwner"],
                    "private": r["isPrivate"],
                    "archived": r["isArchived"],
                    "mine": r["owner"]["id"] == user["id"],
                }
                for r in repos.values()
            ],
        }

    def bind(self, include=(), all_repos=False, exclude=()):
        with self.locked():
            if bool(all_repos) == bool(include):
                raise Problem("choose_all_or_list")
            user, repos = self.api.discover()
            names = {r["nameWithOwner"].lower(): k for k, r in repos.items()}
            try:
                ids = set(repos) if all_repos else {names[n.lower()] for n in include}
                ids -= {names[n.lower()] for n in exclude}
            except KeyError:
                raise Problem("unknown_repo") from None
            if not ids:
                raise Problem("empty_scope")
            with self.writer(user["id"]) as db, db:
                db.execute("UPDATE repos SET active=0")
                db.executemany(
                    "UPDATE repos SET active=1 WHERE id=?", [(k,) for k in ids]
                )
                write(
                    self.settings,
                    {"uid": user["id"], "login": user["login"], "ids": sorted(ids)},
                )
            return {
                "login": user["login"],
                "selected": len(ids),
                "private": sum(repos[i]["isPrivate"] for i in ids),
            }

    def _repo(self, db, repo, uid, now, full):
        rid = repo["id"]
        ref = repo["defaultBranchRef"] or {}
        tip = (ref.get("target") or {}).get("oid")
        old = db.execute(
            "SELECT tip,commit_check FROM repos WHERE id=?", (rid,)
        ).fetchone()
        refresh = (
            full or not old or not old[1] or old[0] != tip or now - old[1] >= 86400
        )
        rows = []
        if refresh and tip:
            for x in self.api.nodes("commits", rid, oid=tip):
                msg = x["message"].split("\n", 1)
                rows.append(
                    record(
                        uid,
                        rid,
                        x["oid"],
                        "commit",
                        x["committedDate"],
                        None,
                        (x["author"] or {}).get("user"),
                        None,
                        None,
                        msg[0],
                        msg[1] if len(msg) > 1 else "",
                        x["url"],
                        None,
                    )
                )
        groups = ["issues", "prs", "releases"]
        if repo["hasDiscussionsEnabled"]:
            groups.append("discussions")
        overview = self.api.overview(rid, groups)
        for kind in groups:
            for x in self.api.nodes(kind, rid, first=overview[kind]):
                rows.extend(conversation(self.api, uid, rid, kind, x))
        gated = filter_gate.enabled(filter_gate.root_for(self.home), "github")
        if gated and not refresh:
            # Cached commits skipped by the daily API check still need a new policy.
            rows.extend(db.execute("SELECT * FROM events WHERE repo=? AND kind='commit'", (rid,)))
        rows, _ = filter_gate.filter_tuples(
            self.home, "github", rows,
            "repo id kind ts updated actor actor_id mine number parent title body url state partial",
            scope=(uid, rid), key=1, rev=4,
        )
        with db:
            db.execute("DROP TABLE IF EXISTS temp.stage")
            db.execute("CREATE TEMP TABLE stage AS SELECT * FROM events LIMIT 0")
            db.executemany(
                "INSERT INTO stage VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", rows
            )
            db.execute("CREATE UNIQUE INDEX stage_ids ON stage(id)")
            removed = db.execute(
                """DELETE FROM events WHERE repo=? AND (? OR kind!='commit')
             AND NOT EXISTS(SELECT 1 FROM stage WHERE id=events.id)""",
                (rid, refresh or gated),
            ).rowcount
            changed = db.execute(
                "INSERT OR REPLACE INTO events SELECT * FROM stage EXCEPT SELECT * FROM events WHERE repo=?",
                (rid,),
            ).rowcount
            db.execute(
                """UPDATE repos SET branch=?,tip=?,last_ok=?,last_attempt=?,error=NULL,commit_check=?,active=1 WHERE id=?""",
                (ref.get("name"), tip, now, now, now if refresh else old[1], rid),
            )
        filter_gate.after_sync("github", records=len(rows))
        return changed, removed

    def _sync(self, full):
        if not self.settings.exists():
            raise Problem("not_bound")
        cfg = json.loads(self.settings.read_text())
        self.api.expected = cfg["uid"]
        user, repos = self.api.discover()
        now = int(time.time())
        errors = {}
        changed = removed = ok = 0
        with self.writer(user["id"]) as db:
            with db:
                db.execute("UPDATE repos SET active=0")
                for rid in cfg["ids"]:
                    if rid not in repos:
                        db.execute(
                            "UPDATE repos SET last_attempt=?,error='not_visible' WHERE id=?",
                            (now, rid),
                        )
                        errors[rid] = "not_visible"
                        continue
                    r = repos[rid]
                    db.execute(
                        """INSERT INTO repos(id,name,private,active) VALUES(?,?,?,1)
                    ON CONFLICT(id) DO UPDATE SET name=excluded.name,private=excluded.private,active=1""",
                        (rid, r["nameWithOwner"], int(r["isPrivate"])),
                    )
            for rid in cfg["ids"]:
                if rid not in repos:
                    continue
                if self.paused.exists():
                    raise Problem("paused_during_sync")
                try:
                    a, b = self._repo(db, repos[rid], user["id"], now, full)
                    changed += a
                    removed += b
                    ok += 1
                except Problem as exc:
                    errors[rid] = code(exc)
                    with db:
                        db.execute(
                            "UPDATE repos SET last_attempt=?,error=?,active=? WHERE id=?",
                            (
                                now,
                                code(exc),
                                int(
                                    code(exc)
                                    not in (
                                        "forbidden",
                                        "not_found",
                                        "http_403",
                                        "http_404",
                                    )
                                ),
                                rid,
                            ),
                        )
                    if code(exc) in (
                        "account_changed",
                        "rate_limited",
                        "login_required",
                        "http_429",
                        "http_401",
                    ):
                        raise
        return {
            "selected": len(cfg["ids"]),
            "succeeded": ok,
            "errors": errors,
            "changed_or_new": changed,
            "removed": removed,
        }

    def sync(self, full=False, background=False):
        with self.locked():
            if self.paused.exists():
                return {"paused": True}
            try:
                result = self._sync(full)
            except filter_gate.FilterUnavailableError:
                raise
            except Exception as exc:  # noqa: BLE001 - avoid persisting sensitive failures
                result = {"errors": {"sync": code(exc)}}
            result.update(time=int(time.time()), background=background)
            write(self.home / "status.json", result)
            if background:
                write(self.home / "background.json", result)
            return result
