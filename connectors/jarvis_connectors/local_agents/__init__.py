"""Three local agent views. No network, copied transcript or cached message snippets."""

import fcntl
import os
import re
import sqlite3
from collections import Counter
from contextlib import closing
from datetime import UTC, datetime
from pathlib import Path

from .. import filter_gate
from . import sources

HOME = Path.home() / "Library/Application Support/Jarvis/local_agents"
SCHEMA = """
CREATE TABLE IF NOT EXISTS refs(kind TEXT,id TEXT,origin TEXT,path TEXT,updated INTEGER,project TEXT,lookup TEXT,ready INTEGER,parent TEXT,bytes INTEGER,PRIMARY KEY(kind,id)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS links(label TEXT,alias TEXT,kind TEXT,id TEXT,PRIMARY KEY(label,alias,kind,id)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS checked(kind TEXT PRIMARY KEY,at TEXT) WITHOUT ROWID;
"""
FIELDS = [
    "kind",
    "id",
    "origin",
    "path",
    "updated",
    "project",
    "lookup",
    "ready",
    "parent",
    "bytes",
]
DESCRIPTORS = {
    name: {
        "auth": "local",
        "command": ["jarvis-connect", name],
        "fields": [{"name": "background", "control": "toggle", "group": name}],
        "storage": "references_only",
        "scope": "local",
        "actions": ["probe", "sync", "status", "list", "read"],
    }
    for name in sources.PROVIDERS
}


def mask(text):
    return re.sub(
        r"(?i)(?:bearer\s+|(?:password|api[_-]?key|token|secret)\s*[:=]\s*[\"']?)[^\s\"']+|(?:sk-|ghp_|github_pat_)[\w-]{12,}",
        "[redacted]",
        text,
    )


class LocalAgents:
    def __init__(self, home=HOME, user=None):
        self.root = Path(user) if user else Path.home()
        self.home = Path(home)
        self.path = self.home / "refs.sqlite3"

    def open(self, write=False):
        if write:
            self.home.mkdir(mode=0o700, parents=True, exist_ok=True)
            if self.home.is_symlink() or self.home.stat().st_mode & 0o077:
                raise PermissionError("private_directory_required")
            os.close(
                os.open(self.path, os.O_CREAT | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
            )
            db = sqlite3.connect(self.path, timeout=8)
            db.execute("PRAGMA secure_delete=ON")
            db.executescript(SCHEMA)
        else:
            db = sqlite3.connect(self.path.as_uri() + "?mode=ro", uri=True)
        db.row_factory = sqlite3.Row
        return closing(db)

    def _approve(self, rows):
        root = filter_gate.root_for(self.home)

        def approve(source, batch):
            return filter_gate.apply_filter(
                root, source, batch, scope=str(self.root), record_type="ref",
                record_id=lambda r: r["kind"] + ":" + r["id"],
                payload=lambda r: {k: r[k] for k in FIELDS},
            )

        # The desktop can grant individual agent providers or the entire group.
        if filter_gate.configured(root, "local_agents"):
            return approve("local_agents", rows)
        selected = {kind for kind in sources.PROVIDERS if filter_gate.configured(root, kind)}
        if not selected:
            return approve("local_agents", rows)
        kept, dropped = [], set()
        for kind in {r["kind"] for r in rows}:
            approved, rejected = approve(kind, [r for r in rows if r["kind"] == kind])
            kept.extend(approved)
            dropped.update(rejected)
        return kept, dropped

    def sync(self, provider=None):
        with self.open(True) as db, db, (self.home / "sync.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            rows, links = sources.scan(self.root, provider)
            if not rows:
                raise ValueError("no_local_source")
            db.execute("BEGIN IMMEDIATE")
            previous = {
                (r["kind"], r["id"]): tuple(r)
                for r in db.execute("SELECT * FROM refs")
                if provider is None
                or (r["kind"] == provider and r["origin"] != "orca-only")
            }
            current = {(r["kind"], r["id"]): tuple(r[k] for k in FIELDS) for r in rows}
            if len(current) != len(rows):
                raise ValueError("duplicate_session")
            if {k for k, i in previous} - {k for k, i in current}:
                raise ValueError("source_unavailable")
            if {
                r[2]
                for r in previous.values()
                if r[2] in ("antigravity", "antigravity-cli", "claude-code")
            } - {r[2] for r in current.values()}:
                raise ValueError("missing_native_root")
            # Run source availability checks on raw counts, before intentional drops.
            kept, dropped = self._approve(rows)
            if kept is not rows:
                current = {(r["kind"], r["id"]): tuple(r[k] for k in FIELDS) for r in kept}
            changed = [v for k, v in current.items() if previous.get(k) != v]
            db.executemany(
                "INSERT OR REPLACE INTO refs VALUES(?,?,?,?,?,?,?,?,?,?)", changed
            )
            removed = previous.keys() - current.keys()
            db.executemany("DELETE FROM refs WHERE kind=? AND id=?", removed)
            # Orca owns cross-provider aliases. Claude owns desktop aliases.
            old_links = {
                tuple(r)
                for r in db.execute("select * from links")
                if provider is None
                or (provider == "orca" and r["label"] == "orca")
                or (provider == "claude" and r["label"] == "desktop")
            }
            new_links = set(links)
            if dropped:
                new_links = {r for r in new_links if r[2] + ":" + r[3] not in dropped
                             and r[0] + ":" + r[1] not in dropped}
                db.executemany("DELETE FROM links WHERE kind=? AND id=? OR label=? AND alias=?",
                               (key.split(":", 1) * 2 for key in dropped))
            db.executemany(
                "delete from links where label=? and alias=? and kind=? and id=?",
                old_links - new_links,
            )
            db.executemany("insert into links values(?,?,?,?)", new_links - old_links)
            now = datetime.now(UTC).isoformat(timespec="seconds")
            db.executemany(
                "INSERT OR REPLACE INTO checked VALUES(?,?)",
                [
                    (k, now)
                    for k in (sources.PROVIDERS if provider is None else (provider,))
                ],
            )
            db.commit()
            filter_gate.after_sync("local_agents", records=len(current))
            return {
                "at": now,
                "upserted": len(changed),
                "removed": len(removed),
                "links_changed": len(old_links ^ new_links),
            }

    def records(self, kind):
        if kind not in sources.PROVIDERS:
            raise ValueError("invalid_source")
        if not self.path.exists():
            return []
        with self.open() as db:
            db.execute("BEGIN")
            pairs = list(db.execute("select * from links where kind=?", (kind,)))
            linked = {
                r["alias"]: (r["kind"], r["id"])
                for r in db.execute("select * from links where label='orca'")
            }
            orcas = {
                r["id"]: dict(r)
                for r in db.execute("select * from refs where kind='orca' and ready=1")
            }
            rows = [
                dict(r)
                for r in db.execute(
                    "select * from refs where kind=? order by updated desc,id", (kind,)
                )
            ]
        for r in rows:
            r["orca_ids"] = [
                a["alias"]
                for a in pairs
                if a["label"] == "orca" and a["id"] == r["id"] and a["alias"] in orcas
            ]
            r["desktop_ids"] = [
                a["alias"]
                for a in pairs
                if a["label"] == "desktop" and a["id"] == r["id"]
            ]
            if kind == "orca":
                r["native_id"] = linked.get(r["id"], (None, None))[1]
            if r["orca_ids"]:
                other = orcas[r["orca_ids"][0]]
                r["updated"] = max(r["updated"] or 0, other["updated"] or 0) or None
                r["orca_path"] = other["lookup"]
            r["available"] = bool(r["ready"] or r["orca_ids"])
        return sorted(rows, key=lambda x: -(x["updated"] or 0))

    def status(self, kind):
        rows = self.records(kind)
        if not rows:
            return {"source": kind, "indexed": False}
        with self.open() as db:
            stamp = db.execute(
                "select at from checked where kind=?", (kind,)
            ).fetchone()[0]
        return {
            "source": kind,
            "indexed": True,
            "at": stamp,
            "registered": len(rows),
            "available": sum(r["available"] for r in rows),
            "native": sum(r["ready"] for r in rows),
            "orca_only": sum(bool(r["orca_ids"]) and not r["ready"] for r in rows),
            "linked_to_orca": sum(bool(r["orca_ids"]) for r in rows),
            "desktop_aliases": sum(len(r["desktop_ids"]) for r in rows),
            "by_origin": dict(Counter(r["origin"] for r in rows if r["available"])),
            "referenced_bytes": sum(r["bytes"] for r in rows),
            "shared_index_bytes": self.path.stat().st_size,
        }

    def search(self, kind, *, project="", all_records=False, limit=20, offset=0):
        if not (1 <= limit <= 10000 and offset >= 0):
            raise ValueError("invalid_page")
        return [
            r
            for r in self.records(kind)
            if (r["available"] or all_records)
            and project.casefold() in (r["project"] or r["path"] or "").casefold()
        ][offset : offset + limit]

    def read(self, kind, uid, *, via="auto", after=-1, limit=10, chars=1000, skip=0):
        uid = uid.removeprefix("orca_session_id:")
        if not sources.ID.fullmatch(uid) or via not in ("auto", "orca", "native"):
            raise ValueError("bad_id_or_source")
        if not (
            1 <= limit <= 50
            and 1 <= chars <= 4000
            and -1 <= after < 2**63
            and skip >= 0
            and (not skip or limit == 1)
        ):
            raise ValueError("invalid_page")
        choices = [
            r
            for r in self.records(kind)
            if uid in [r["id"], *r["orca_ids"], *r["desktop_ids"]]
        ]
        if len(choices) != 1 or not choices[0]["available"]:
            raise ValueError("no_readable_source")
        r = choices[0]
        if kind == "orca" and via == "native":
            raise ValueError("use_provider_command")
        if via == "auto":
            via = (
                "orca"
                if kind == "orca" or uid in r["orca_ids"] or not r["ready"]
                else "native"
            )
        stats = Counter()
        if via == "orca":
            if kind != "orca":
                if len(r["orca_ids"]) != 1 and uid not in r["orca_ids"]:
                    raise ValueError("specify_orca_session")
                sid = uid if uid in r["orca_ids"] else r["orca_ids"][0]
                return self.read(
                    "orca",
                    sid,
                    via="orca",
                    after=after,
                    limit=limit,
                    chars=chars,
                    skip=skip,
                )
            path = (
                self.root / "Library/Application Support/orca/agent-session-domain.db"
            )
            if not sources.exists(path, self.root):
                raise ValueError("missing_source")
            stream = sources.orca_messages(
                path, r["id"], r["origin"], r["native_id"], after
            )
        elif not r["ready"]:
            raise ValueError("native_unavailable")
        elif kind == "antigravity":
            path = self.root / ".gemini" / r["origin"] / "conversation_summaries.db"
            if r["origin"] not in (
                "antigravity",
                "antigravity-cli",
            ) or not sources.exists(path, self.root):
                raise ValueError("missing_source")
            stream = sources.ag_messages(path, r["id"], after)
        else:
            path = Path(r["path"])
            if (
                not sources.is_claude_log(path, self.root)
                or not sources.exists(path, self.root)
                or path.name != r["id"] + ".jsonl"
                or path.parents[1].name != "projects"
                or path.parents[2].name != ".claude"
                or ".." in path.parts
            ):
                raise ValueError("missing_source")
            stream = sources.claude_messages(path, r["id"], after, stats)
        messages = []
        cursor = None
        with closing(stream):
            for pos, role, stamp, body in stream:
                if len(messages) == limit:
                    cursor = messages[-1]["position"]
                    break
                text = mask(body)
                messages.append(
                    {
                        "position": pos,
                        "role": role,
                        "at_ms": stamp,
                        "text": text[skip : skip + chars],
                        "truncated": len(text) > skip + chars,
                        "next_char": skip + chars if len(text) > skip + chars else None,
                    }
                )
        return {
            "source": kind,
            "via": via,
            "messages": messages,
            "next": cursor,
            "skipped": dict(stats),
        }
