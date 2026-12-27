"""Jarvis ID v1. Same transaction engine on the desktop and a paired SSH account.

No daemon, socket, model credentials, arbitrary CLI commands or memory database access.
The trusted host binds participant/session identity before it forwards a request.
"""

import base64
import hashlib
import json
import os
import sqlite3
import stat
import sys
import time
import uuid
from pathlib import Path


def require(ok, why="forbidden"):
    if not ok:
        raise ValueError(why)


def text(s, maximum=32000):
    require(
        isinstance(s, str) and 0 < len(s.strip()) <= maximum and "\0" not in s,
        "invalid_text",
    )
    return s


def encode(x):
    return json.dumps(
        x, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False
    )


def digest(x):
    return hashlib.sha256(x).hexdigest()


def fresh(kind):
    return kind + ":" + str(uuid.uuid4())


def timestamp():
    return int(time.time() * 1000)


SCHEMA = """
CREATE TABLE IF NOT EXISTS items(kind TEXT, id TEXT PRIMARY KEY, scope TEXT, value TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS in_scope ON items(kind,scope);
CREATE TABLE IF NOT EXISTS requests(actor TEXT, op_id TEXT, hash TEXT, response TEXT,
 PRIMARY KEY(actor,op_id));
CREATE TABLE IF NOT EXISTS request_access(actor TEXT,op_id TEXT,doc TEXT,epoch INTEGER,host INTEGER,assignment TEXT,
 PRIMARY KEY(actor,op_id));
CREATE INDEX IF NOT EXISTS by_document ON request_access(doc,actor);
CREATE TABLE IF NOT EXISTS revisions(doc TEXT, rev INTEGER, section TEXT, author TEXT,
 body TEXT, stamp INTEGER, PRIMARY KEY(doc,rev));
CREATE INDEX IF NOT EXISTS block_heads ON revisions(doc,section,rev);
CREATE TABLE IF NOT EXISTS cursors(doc TEXT, actor TEXT, fetched INTEGER DEFAULT 0,
 seen INTEGER DEFAULT 0, PRIMARY KEY(doc,actor));
CREATE TABLE IF NOT EXISTS eventlog(seq INTEGER PRIMARY KEY, actor TEXT, scope TEXT,
 action TEXT, stamp INTEGER, ref TEXT);
"""
READ = {
    "team.list",
    "team.show",
    "session.list",
    "session.show",
    "session.read",
    "session.models",
    "session.installed",
    "run.list",
    "run.show",
    "run.current",
    "task.list",
    "gate.list",
    "worker.next",
    "worker.children",
    "worker.list",
    "worker.show",
    "worker.read",
    "dispatch.show",
    "brief",
    "inbox",
    "request.show",
    "doc.list",
    "doc.read",
    "attachment.read",
    "history",
    "presence",
    "sync.list",
}
FINAL = {"completed", "failed", "cancelled", "abandoned"}


class Runtime:
    def __init__(self, root):
        self.root = Path(root)
        self.root.mkdir(mode=0o700, parents=True, exist_ok=True)
        require(
            not self.root.is_symlink() and not self.root.stat().st_mode & 0o077,
            "unsafe_store_permissions",
        )
        require(not self.root.is_symlink() and self.root.stat().st_uid == os.getuid())
        file = self.root / "runtime.sqlite3"
        require(not file.is_symlink())
        self.db = sqlite3.connect(file, timeout=10)
        self.db.execute("PRAGMA busy_timeout=10000")
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA synchronous=FULL")
        self.db.executescript(SCHEMA)

    def rows(self, kind, scope=None):
        sql = "SELECT value FROM items WHERE kind=?"
        args = [kind]
        if scope is not None:
            sql += " AND scope=?"
            args.append(scope)
        return [
            json.loads(r[0]) for r in self.db.execute(sql + " ORDER BY rowid", args)
        ]

    def save(self, kind, value, scope=None):
        self.db.execute(
            """INSERT INTO items(kind,id,scope,value) VALUES(?,?,?,?)
          ON CONFLICT(id) DO UPDATE SET value=excluded.value WHERE items.kind=excluded.kind""",
            (kind, value["id"], scope, encode(value)),
        )
        return value

    def get(self, kind, key, required=True):
        row = self.db.execute(
            "SELECT value FROM items WHERE kind=? AND id=?", (kind, key)
        ).fetchone()
        require(row or not required, "unavailable")
        return json.loads(row[0]) if row else None

    def call(self, req):
        require(type(req) is dict and req.get("version") == 1, "protocol_mismatch")
        a = req.get("args", {})
        act = text(req["op"], 60)
        actor = text(req["actor"], 220)
        require(actor.startswith("jarvis_session_id:") and type(a) is dict)
        self.actor = actor
        self.trusted = req.get("host") is True
        audience = a.get("reader", "agent") if act.startswith("doc.") else "agent"
        require(
            audience == "agent" or (self.trusted and audience in ("person", "export"))
        )
        self.reader = actor if audience == "agent" else audience + ":" + actor
        self.advance = audience != "export"
        self.op = act
        self.a = a
        proof = digest(encode([act, a, self.trusted]).encode())
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            self.identity = self.get("session", actor, False)
            if act != "session.register":
                require(
                    self.identity and not self.identity.get("revoked"),
                    "session_expired",
                )
            self.partner = None
            if act.startswith("doc.") and a.get("assignment"):
                active = self.get("worker", a["assignment"])
                require(active["state"] == "running" and active["assignee"] == actor)
                self.partner = active["origin"]
                require(not self.get("session", self.partner).get("revoked"))
            if act.startswith(("doc.", "attachment.")) and a.get("doc"):
                roles = self.get("doc", a["doc"])["roles"]
                require(actor in roles and (not self.partner or self.partner in roles))
            if act == "request.show":
                row = self.db.execute(
                    """SELECT r.response,p.doc,p.epoch,p.host,p.assignment FROM requests r
                  LEFT JOIN request_access p ON p.actor=r.actor AND p.op_id=r.op_id
                  WHERE r.actor=? AND r.op_id=?""",
                    (actor, text(a["id"], 128)),
                ).fetchone()
                if not row:
                    return {"known": False, "receipt": None}
                data = json.loads(row[0])
                # Prior versions did not store authority with a receipt. Never
                # release legacy document content through a generic lookup.
                if row[3] is None:
                    require(
                        "roles" not in data
                        and not any(k in data for k in ("draft", "current", "path"))
                        and not str(data.get("id", "")).startswith("doc:"),
                        "legacy_receipt_restricted",
                    )
                else:
                    require(not row[3] or self.trusted)
                    if row[1]:
                        doc = self.get("doc", row[1])
                        require(
                            actor in doc["roles"]
                            and doc.get("epochs", {}).get(actor, 0) == row[2]
                        )
                        if row[4]:
                            worker = self.get("worker", row[4])
                            require(
                                worker["state"] == "running"
                                and worker["assignee"] == actor
                                and worker["origin"] in doc["roles"]
                            )
                return {"known": True, "receipt": data}
            token = ""
            if act not in READ:
                token = text(req["request"], 128)
                former = self.db.execute(
                    "SELECT hash,response FROM requests WHERE actor=? AND op_id=?",
                    (actor, token),
                ).fetchone()
                if former:
                    require(former[0] == proof, "request_id_conflict")
                    if act.startswith(("doc.", "attachment.")) and a.get("doc"):
                        gate = self.db.execute(
                            "SELECT epoch FROM request_access WHERE actor=? AND op_id=?",
                            (actor, token),
                        ).fetchone()
                        current = (
                            self.get("doc", a["doc"]).get("epochs", {}).get(actor, 0)
                        )
                        require(current == (gate[0] if gate else 0), "grant_replaced")
                    return dict(json.loads(former[1]), replayed=True)
            if act.startswith("session."):
                out = self.session()
            elif act.startswith("team."):
                out = self.team()
            elif act.startswith(("doc.", "attachment.")):
                out = self.document()
            elif act.startswith("run.") or act in ("history", "reset"):
                out = self.run()
            elif act in ("inbox", "check", "send", "reply", "ask", "worker.next"):
                out = self.mail()
            else:
                out = self.orchestration()
            require(len(encode(out).encode()) < 3_500_000, "page_required")
            if token:
                self.db.execute(
                    "INSERT INTO requests VALUES(?,?,?,?)",
                    (actor, token, proof, encode(out)),
                )
                subject = (
                    a.get("doc") if act.startswith(("doc.", "attachment.")) else None
                )
                if act in ("doc.create", "doc.publish"):
                    subject = out["id"]
                epoch = (
                    self.get("doc", subject).get("epochs", {}).get(actor, 0)
                    if subject
                    else None
                )
                self.db.execute(
                    "INSERT INTO request_access VALUES(?,?,?,?,?,?)",
                    (
                        actor,
                        token,
                        subject,
                        epoch,
                        int(self.trusted),
                        a.get("assignment") if subject else None,
                    ),
                )
                self.db.execute(
                    "INSERT INTO eventlog(actor,scope,action,stamp,ref) VALUES(?,?,?,?,?)",
                    (
                        actor,
                        a.get("run", a.get("doc")),
                        act,
                        timestamp(),
                        out.get("id", token),
                    ),
                )
            return out

    def fence(self, seeds, state="cancelled", reason="stopped"):
        # Include live descendants even if an intermediate task already reported.
        workers = self.rows("worker")
        children = {}
        for w in workers:
            children.setdefault(w.get("parent"), []).append(w)
        queue = list(seeds)
        visited = set()
        fenced = []
        for w in queue:
            if w["id"] in visited:
                continue
            visited.add(w["id"])
            queue.extend(children.get(w["id"], []))
            if w["state"] in FINAL:
                continue
            task = self.get("task", w["task"])
            if task.get("dispatch") != w["id"]:
                continue
            self.save(
                "worker",
                dict(w, state=state, stopConfirmed=False, reason=reason),
                w["run"],
            )
            self.save("task", dict(task, status=state), w["run"])
            fenced.append(w["id"])
        if fenced:
            for m in self.rows("mail"):
                if m.get("dispatch") in fenced and m["kind"] == "dispatch":
                    self.save("mail", dict(m, state=state), m["run"])
        return fenced

    def remove_document_member(self, doc, member):
        key = doc["id"]
        if doc["roles"].pop(member, None) is not None:
            files = {r["id"] for r in self.rows("attachment", key)}
            self.fence(
                [
                    w
                    for w in self.rows("worker")
                    if w["state"] not in FINAL
                    and member in (w["assignee"], w.get("origin"))
                    and files.intersection(w.get("attachments", []))
                ],
                reason="attachment_revoked",
            )
            doc.setdefault("epochs", {})[member] = (
                doc.get("epochs", {}).get(member, 0) + 1
            )
            for reader in (member, "person:" + member, "export:" + member):
                self.db.execute(
                    "DELETE FROM cursors WHERE doc=? AND actor=?", (key, reader)
                )

    def team_member(self, fields):
        if isinstance(fields, str):
            fields = {"member": fields}
        require(type(fields) is dict)
        who = text(fields.get("member", fields.get("id")), 220)
        identity = self.get("session", who)
        require(not identity.get("revoked"), "session_expired")
        host = text(fields.get("host", identity.get("host", "local")), 240)
        kind = fields.get("kind", identity.get("kind")) or (
            "remote_ssh" if host.startswith("remote:") else
            "orca" if host.startswith("orca:") else "local_work")
        require(kind in ("local_work", "remote_ssh", "orca", "desktop", "home"))
        if kind in ("remote_ssh", "orca"):
            prefix = "remote:" if kind == "remote_ssh" else "orca:"
            require(host.startswith(prefix) and host[len(prefix):].strip(), "invalid_host")
        else:
            require(host == "local", "invalid_host")
        scope = fields.get("memory_scope", identity.get("memory_scope", "work"))
        if kind in ("remote_ssh", "orca", "desktop"):
            scope = "off"
        require(scope in ("work", "combined", "selected", "off"))
        result = dict(id=who, display_name=text(fields.get("display_name", identity["title"]), 260),
                      provider=text(fields.get("provider", identity["provider"]), 60),
                      host=host, kind=kind, memory_scope=scope, directory="",
                      generation=identity["generation"])
        if fields.get("directory"):
            result["directory"] = text(fields["directory"], 4096)
        if fields.get("target_id"):
            require(kind in ("orca", "desktop"))
            result["target_id"] = text(fields["target_id"], 1024)
        return result

    def team_info(self, team):
        members = []
        for item in team["members"]:
            identity = self.get("session", item["id"])
            if not identity.get("revoked"):
                members.append(dict(item, status="registered"))
        boards = []
        for key in team["boards"]:
            doc = self.get("doc", key)
            boards.append({k: doc[k] for k in ("id", "title", "rev")})
        return dict(team, members=members, boards=boards)

    def make_board(self, title, roles, sections, team=None):
        require(type(sections) is list and len(sections) <= 64, "invalid_sections")
        doc = dict(id=fresh("doc"), title=text(title, 220), owner=self.actor,
                   roles=roles, rev=0)
        if team:
            doc["team"] = team["id"]
            team["boards"].append(doc["id"])
            self.save("team", team)
        used = set()
        for field in sections:
            if isinstance(field, str):
                field = {"section": field}
            require(type(field) is dict)
            section = text(field.get("section", field.get("title")), 160)
            require(section not in used and not section.startswith("attachment:"))
            used.add(section)
            body = field.get("body", "")
            if body != "":
                text(body, 64000)
            doc["rev"] += 1
            self.db.execute("INSERT INTO revisions VALUES(?,?,?,?,?,?)",
                            (doc["id"], doc["rev"], section, self.actor, body, timestamp()))
        return self.save("doc", doc)

    def team(self):
        op, a, me = self.op, self.a, self.actor
        if op == "team.list":
            return {"items": [self.team_info(t) for t in self.rows("team")
                              if any(m["id"] == me for m in t["members"])]}
        if op == "team.create":
            require(self.trusted)
            name = text(a["name"], 160)
            raw = a.get("members", [])
            require(type(raw) is list and len(raw) <= 25)
            members = {me: self.team_member(a.get("owner", me))}
            require(members[me]["id"] == me)
            for fields in raw:
                member = self.team_member(fields)
                members[member["id"]] = member
            require(len(members) <= 25)
            team = dict(id=fresh("team"), name=name, owner=me,
                        authority=self.identity["device"], members=list(members.values()),
                        boards=[], created=timestamp())
            if "plan" in a:
                team["plan"] = text(a["plan"], 128)
            roles = dict.fromkeys(members, "write")
            roles[me] = "owner"
            self.make_board(a.get("board_title") or name, roles, a.get("sections", []), team)
            return self.team_info(team)
        team = self.get("team", text(a["team"], 128))
        members = {m["id"]: m for m in team["members"]}
        require(me in members)
        if op == "team.show":
            return self.team_info(team)
        require(self.trusted and team["owner"] == me)
        if op == "team.transfer":
            successor = text(a["member"], 220)
            require(successor in members and successor != me)
            team["owner"] = successor
            for key in team["boards"]:
                doc = self.get("doc", key)
                doc["owner"] = successor
                doc["roles"][successor] = "owner"
                doc["roles"][me] = "write"
                self.save("doc", doc)
        elif op == "team.rename":
            team["name"] = text(a["name"], 160)
        elif op == "team.member.add":
            member = self.team_member(a)
            who = member["id"]
            require(who not in members and len(members) < 25, "already_member_or_full")
            members[who] = member
            for key in team["boards"]:
                doc = self.get("doc", key)
                doc["roles"][who] = "write"
                self.save("doc", doc)
        elif op == "team.member.rename":
            who = text(a["member"], 220)
            require(who in members)
            members[who]["display_name"] = text(a["display_name"], 260)
        elif op == "team.member.remove":
            who = text(a["member"], 220)
            require(who in members and who != me)
            del members[who]
            for key in team["boards"]:
                doc = self.get("doc", key)
                self.remove_document_member(doc, who)
                self.save("doc", doc)
        else:
            raise ValueError("unknown_operation")
        team["members"] = list(members.values())
        result = self.team_info(self.save("team", team))
        if op == "team.member.add" and a.get("request_plan"):
            result["request_plan"] = text(a["request_plan"], 128)
        return result

    def boards(self):
        """Atomically replace a host-verified local group's automatic board grants.

        Membership never infers access to manually shared documents, worker
        assignments, exports, private transcripts or another device's sessions.
        """
        require(self.trusted)
        members = self.peers(self.a.get("members", []))
        require(len(members) <= 25)
        teams = [t for t in self.rows("team")
                 if set(members) <= {m["id"] for m in t["members"]}]
        if self.a.get("team"):
            teams = [t for t in teams if t["id"] == self.a["team"]]
            require(teams)
        if teams and (self.a.get("team") or len(members) > 1):
            return {"boards": [key for t in teams for key in t["boards"]]}
        for who in members:
            require(self.get("session", who)["device"] == self.identity["device"])
        targets = set(members)
        ids = []
        for doc in self.rows("doc"):
            if not doc.get("autoBoard"):
                continue
            owner = doc["owner"]
            if owner in targets:
                for who in set(doc["roles"]) - targets:
                    self.remove_document_member(doc, who)
                doc["roles"] = {who: "write" for who in members}
                doc["roles"][owner] = "owner"
                ids.append(doc["id"])
            else:
                # A participant has just left a different group.
                old = set(doc["roles"]) & targets
                if not old:
                    continue
                for who in old:
                    self.remove_document_member(doc, who)
            self.save("doc", doc)
        if not ids and self.a.get("ensure") is True:
            key = fresh("doc")
            roles = {who: "write" for who in members}
            roles[self.actor] = "owner"
            self.save("doc", {
                "id": key, "title": key.split(":", 1)[1], "autoBoard": True,
                "owner": self.actor, "roles": roles, "rev": 0,
            })
            ids.append(key)
        return {"boards": ids}

    def session(self):
        op, a, me = self.op, self.a, self.actor
        if op == "session.boards":
            return self.boards()
        if op == "session.register":
            require(self.trusted)
            current = self.identity
            host = text(a["device"], 160)
            if current:
                require(
                    current["device"] == host and not current.get("revoked"),
                    "session_expired",
                )
            else:
                current = {
                    "id": me,
                    "device": host,
                    "created": timestamp(),
                    "generation": str(uuid.uuid4()),
                }
            current.update(
                title=text(a.get("title", "Work"), 260),
                provider=text(a.get("provider", "jarvis"), 60),
                capabilities=a.get("capabilities", []),
                lastSeen=timestamp(),
            )
            for key in ("host", "kind", "memory_scope"):
                if key in a:
                    current[key] = text(a[key], 240)
            if current.get("kind") in ("remote_ssh", "orca", "desktop"):
                current["memory_scope"] = "off"
            return self.save("session", current)
        if op == "session.revoke":
            require(self.trusted)
            self.fence(
                [
                    w
                    for w in self.rows("worker")
                    if me
                    in (
                        w["assignee"],
                        w.get("origin"),
                        self.get("run", w["run"])["owner"],
                    )
                ],
                reason="session_expired",
            )
            return self.save("session", dict(self.identity, revoked=True))
        if op == "session.bind":
            require(self.trusted)
            key = [
                text(a[k], 512)
                for k in ("provider", "environment", "kind", "native", "generation")
            ]
            external = "binding:" + digest(encode(key).encode())
            old = self.get("binding", external, False)
            if old:
                return old
            require(all("\\0" not in part for part in key))
            alias = "jarvis_session_id:" + digest(chr(0).join(key[:4]).encode())[:32]
            return self.save(
                "binding", {"id": external, "jarvisID": alias, "route": key}
            )
        if op in (
            "session.list",
            "session.show",
            "session.models",
            "session.installed",
        ):
            visible = {me}
            for run in self.my_runs():
                visible.update(run["members"])
            items = [
                s
                for s in self.rows("session")
                if not s.get("revoked") and (s["id"] in visible or self.trusted)
            ]
            if op == "session.show":
                return next(
                    (s for s in items if s["id"] == a["id"]), {"state": "unavailable"}
                )
            if op in ("session.models", "session.installed"):
                return {
                    "providers": sorted({s["provider"] for s in items}),
                    "capabilities": [s["capabilities"] for s in items],
                }
            return {"items": items}
        if op == "session.read":
            return {
                "items": [
                    m
                    for m in self.rows("mail")
                    if me in (m["to"], m["from"]) and a["id"] in (m["to"], m["from"])
                ][-100:]
            }
        raise ValueError("unknown_operation")

    def peers(self, peers):
        require(isinstance(peers, list) and len(peers) <= 128)
        for peer in peers:
            require(not self.get("session", text(peer, 220)).get("revoked"))
        return list(dict.fromkeys([self.actor] + peers))

    def my_runs(self):
        return [
            x
            for x in self.rows("run")
            if self.actor in x["members"] and not x.get("archived")
        ]

    def current(self):
        run = self.get("run", self.a.get("run") or self.identity.get("run"))
        require(self.actor in run["members"] and not run.get("archived"))
        return run

    def run(self):
        op, a, me = self.op, self.a, self.actor
        if op == "run.list":
            return {"items": self.my_runs()}
        if op == "run.create":
            require(self.trusted)
            run = {
                "id": fresh("run"),
                "owner": me,
                "members": self.peers(a.get("members", [])),
                "objective": text(a["objective"]),
                "created": timestamp(),
            }
            self.save("run", run)
        else:
            run = self.current()
        if op in ("run.create", "run.use"):
            self.save("session", dict(self.identity, run=run["id"]))
            return run
        if op in ("run.current", "run.show"):
            return run
        require(run["owner"] == me and self.trusted)
        if op == "history":
            return {
                "items": list(
                    self.db.execute(
                        "SELECT seq,actor,action,stamp,ref FROM eventlog WHERE scope=? AND seq>? LIMIT 100",
                        (run["id"], int(a.get("after", 0))),
                    )
                )
            }
        if op == "reset":
            require(
                a.get("confirm") == run["id"]
                and all(t["status"] in FINAL for t in self.rows("task", run["id"]))
            )
            return self.save("run", dict(run, archived=True))
        if op == "run.invite":
            return self.save(
                "run", dict(run, members=self.peers(run["members"] + a["members"]))
            )
        raise ValueError("unknown_operation")

    def post(self, run, target, kind, body, parent=None, **data):
        require(target in run["members"] and target != self.actor)
        require(not self.get("session", target).get("revoked"))
        row = dict(
            id=fresh("msg"),
            run=run["id"],
            to=target,
            **{"from": self.actor},
            kind=kind,
            text=text(body),
            parent=parent,
            state="queued",
            stamp=timestamp(),
            **data,
        )
        self.save("mail", row, run["id"])
        return {"id": row["id"], "status": "queued", "to": target}

    def mail(self):
        op, a, me = self.op, self.a, self.actor
        if op == "worker.next":
            # A view of the latest 100 messages is not a delivery queue. Select
            # the oldest live attempt even after large bursts, checks and restarts.
            sender = text(a["from"], 220)
            require(not self.get("session", sender).get("revoked"))
            candidate = self.db.execute(
                """
                SELECT m.value FROM items m
                JOIN items w ON w.kind='worker' AND w.id=json_extract(m.value,'$.dispatch')
                JOIN items r ON r.kind='run' AND r.id=m.scope
                WHERE m.kind='mail' AND json_extract(m.value,'$.to')=?
                  AND json_extract(m.value,'$.from')=? AND json_extract(m.value,'$.kind')='dispatch'
                  AND json_extract(w.value,'$.state')='queued' AND json_extract(w.value,'$.assignee')=?
                  AND coalesce(json_extract(r.value,'$.archived'),0)=0
                ORDER BY m.rowid LIMIT 1""",
                (me, sender, me),
            ).fetchone()
            return {"items": [json.loads(candidate[0])] if candidate else []}
        if op in ("inbox", "check"):
            rows = [
                r
                for r in self.rows("mail", a.get("run"))
                if r["to"] == me and (op == "inbox" or r["state"] == "queued")
            ]
            if op == "check" and rows and not a.get("peek"):
                item = rows[0]
                self.save("mail", dict(item, state="delivered"), item["run"])
                rows = [item]
            return {"items": rows[-100:] if op == "inbox" else rows[:100]}
        if op == "reply":
            src = self.get("mail", a["id"])
            require(src["to"] == me)
            run = self.get("run", src["run"])
            require(not run.get("archived"))
            self.save("mail", dict(src, state="answered"), src["run"])
            return self.post(run, src["from"], "reply", a["text"], src["id"])
        run = self.current()
        target = a.get("to", run["owner"])
        kind = "question" if op == "ask" else a.get("kind", "status")
        require(
            kind
            in (
                "question",
                "status",
                "dispatch",
                "handoff",
                "merge_ready",
                "escalation",
                "decision_gate",
            )
        )
        targets = (
            [p for p in run["members"] if p != me] if target == "@all" else [target]
        )
        docs = a.get("attachments", [])
        require(isinstance(docs, list) and len(docs) <= 32)
        for key in docs:
            ref = self.get("attachment", key)
            doc = self.get("doc", ref["doc"])
            require(set(targets + [me]).issubset(doc["roles"]))
        results = [
            self.post(run, p, kind, a["text"], attachments=docs) for p in targets
        ]
        return results[0] if len(results) == 1 else {"items": results}

    def orchestration(self):
        op, a, me = self.op, self.a, self.actor
        run = self.current()
        rid = run["id"]
        owner = me == run["owner"]

        def get(kind, key):
            v = self.get(kind, key)
            require(v["run"] == rid)
            return v

        def save(kind, row):
            return self.save(kind, dict(row, run=rid), rid)

        def ready(task):
            return all(
                get("task", k)["status"] == "completed" for k in task["depends"]
            ) and all(
                g["state"] == "approved"
                for g in self.rows("gate", rid)
                if g["task"] == task["id"]
            )

        if op in ("task.list", "gate.list", "worker.list"):
            rows = self.rows(op.split(".")[0], rid)
            return {
                "items": rows if owner else [x for x in rows if x.get("assignee") == me]
            }
        if op == "task.create":
            deps = a.get("depends", [])
            parent = a.get("parent")
            require(type(deps) is list and len(deps) <= 100)
            if not owner:
                require(parent, "no_parent_grant")
                current = get("worker", parent)
                require(current["state"] == "running" and current["assignee"] == me)
                require(all(get("task", d).get("parent") == parent for d in deps))
            t = {
                "creator": me,
                "parent": parent,
                "id": fresh("task"),
                "spec": text(a["spec"]),
                "depends": list(set(deps)),
                "status": "pending",
                "created": timestamp(),
            }
            if ready(t):
                t["status"] = "ready"
            return save("task", t)
        if op == "gate.resolve":
            gate = get("gate", a["id"])
            require(
                owner
                and gate["state"] == "pending"
                and a["decision"] in ("approved", "denied")
            )
            save(
                "gate", dict(gate, state=a["decision"], reason=text(a["reason"], 1000))
            )
            t = get("task", gate["task"])
            if t["status"] == "blocked" and ready(t):
                save("task", dict(t, status="ready"))
            return {"id": gate["id"], "decision": a["decision"]}
        if op in (
            "gate.create",
            "dispatch",
            "dispatch.show",
            "worker.start",
            "task.update",
        ):
            task = get("task", a["task"])
            tid = task["id"]
            if op == "dispatch.show":
                require(owner or me == task.get("assignee"))
                return get("worker", task["dispatch"])
            if op == "task.update":
                if "note" in a:
                    require(
                        task["status"] == "dispatched"
                        and (
                            owner
                            or (
                                task["assignee"] == me
                                and task["dispatch"] == a.get("dispatch")
                            )
                        )
                    )
                    return save(
                        "task",
                        dict(task, note=text(a["note"], 2000), updated=timestamp()),
                    )
                require(
                    owner
                    and task["status"] != "dispatched"
                    and a["status"]
                    in (
                        "pending",
                        "ready",
                        "blocked",
                        "failed",
                        "completed",
                        "cancelled",
                    )
                )
                require(
                    a["status"] not in ("ready", "completed") or ready(task),
                    "dependencies",
                )
                return save(
                    "task", dict(task, status=a["status"], result=a.get("result", ""))
                )
            if not owner:
                require(
                    op in ("worker.start", "dispatch")
                    and task.get("creator") == me
                    and task.get("parent")
                    and task["parent"] == a.get("parent")
                )
            if op == "gate.create":
                require(task["status"] in ("pending", "ready", "blocked"))
                save("task", dict(task, status="blocked"))
                return save(
                    "gate",
                    {
                        "id": fresh("gate"),
                        "task": tid,
                        "question": text(a["question"]),
                        "state": "pending",
                    },
                )
            require(ready(task), "dependencies")
            retry = a.get("retry_of")
            if retry:
                require(
                    retry == task.get("dispatch")
                    and task["status"] in {"failed", "abandoned", "cancelled"}
                )
            else:
                require(task["status"] in ("pending", "ready"))
            target = a["to"]
            require(target in run["members"] and target != me)
            parent = task.get("parent") or a.get("parent")
            if parent:
                parent_row = get("worker", parent)
                require(
                    parent_row["state"] == "running"
                    and (owner or me == parent_row["assignee"])
                )
                ancestor = parent_row
                while ancestor:
                    require(
                        target not in (ancestor["origin"], ancestor["assignee"]),
                        "delegation_cycle",
                    )
                    ancestor = (
                        get("worker", ancestor["parent"])
                        if ancestor.get("parent")
                        else None
                    )
                require(parent_row.get("depth", 0) < 8, "depth_limit")
            memory = a.get("memory_scope", "off")
            sources = a.get("memory_sources", [])
            require(
                memory in ("work", "combined", "selected", "off")
                and type(sources) is list
                and len(sources) <= 128
                and all(type(s) is str and 0 < len(s) <= 128 for s in sources)
                and len(sources) == len(set(sources))
                and bool(sources) == (memory == "selected"),
                "invalid_memory_scope",
            )
            if parent:
                ceiling = parent_row.get("effective_scope", "off")
                require(
                    memory == "off"
                    or (
                        ceiling == memory
                        and set(sources) <= set(parent_row.get("effective_sources", []))
                    )
                    or (ceiling == "combined" and memory == "work"),
                    "outside_memory_grant",
                )
            w = save(
                "worker",
                {
                    "id": fresh("dispatch"),
                    "task": tid,
                    "assignee": target,
                    "state": "queued",
                    "origin": me,
                    "memory_scope": memory,
                    "memory_sources": sorted(sources),
                    "attachments": a.get("attachments", []),
                    "parent": parent,
                    "depth": (parent_row.get("depth", 0) + 1) if parent else 0,
                    "created": timestamp(),
                    "keep": False,
                    "output": "",
                },
            )
            save(
                "task",
                dict(task, status="dispatched", dispatch=w["id"], assignee=target),
            )
            refs = a.get("attachments", [])
            require(isinstance(refs, list) and len(refs) <= 32)
            for ref in refs:
                attachment = self.get("attachment", ref)
                roles = self.get("doc", attachment["doc"])["roles"]
                require(target in roles and me in roles)
            receipt = self.post(
                run,
                target,
                "dispatch",
                task["spec"],
                dispatch=w["id"],
                task=tid,
                attachments=refs,
            )
            return dict(w, receipt=receipt)
        w = get("worker", a["dispatch"])
        require(owner or w["assignee"] == me)
        t = get("task", w["task"])
        if op == "worker.children":
            require(me == w["assignee"] and w["state"] == "running")
            return {
                "members": run["members"],
                "items": [
                    r
                    for r in self.rows("worker", rid)
                    if r.get("parent") == w["id"] and r.get("origin") == me
                ],
            }
        if op in ("worker.show", "brief", "worker.read"):
            out = dict(w, spec=t["spec"])
            if op == "brief":
                manifest = []
                for key in w.get("attachments", []):
                    ref = self.get("attachment", key)
                    roles = self.get("doc", ref["doc"])["roles"]
                    require(
                        me in roles
                        and w["assignee"] in roles
                        and w.get("origin", run["owner"]) in roles
                    )
                    manifest.append(
                        {
                            field: ref[field]
                            for field in ("id", "doc", "size", "sha256", "name")
                        }
                    )
                out["manifest"] = manifest
            return out
        if op == "worker.stopped":
            require(me == w["assignee"] and w["state"] == "cancelled")
            return save("worker", dict(w, stopConfirmed=True))
        if (
            op == "worker.done"
            and self.trusted
            and w["assignee"] == me
            and w["state"] in ("cancelled", "abandoned")
        ):
            # Drop a stale report from our durable queue, never certify process exit.
            return {"id": w["id"], "state": w["state"], "status": "fenced"}
        require(t.get("dispatch") == w["id"], "old_attempt")
        if op == "worker.keep-open" or op == "worker.release":
            require(owner and (op != "worker.release" or w["state"] in FINAL))
            return save(
                "worker",
                dict(w, keep=op == "worker.keep-open", released=op == "worker.release"),
            )
        require(w["state"] not in FINAL, "already_settled")
        if op == "worker.accept":
            require(w["assignee"] == me and w["state"] == "queued")
            require(
                not self.get("session", w.get("origin", run["owner"])).get("revoked"),
                "sender_revoked",
            )
            for key in w.get("attachments", []):
                roles = self.get("doc", self.get("attachment", key)["doc"])["roles"]
                require(me in roles and w.get("origin", run["owner"]) in roles)
            if w.get("parent"):
                require(
                    get("worker", w["parent"])["state"]
                    not in ("cancelled", "abandoned"),
                    "parent_not_running",
                )
            for mail in self.rows("mail", rid):
                if mail.get("dispatch") == w["id"] and mail["to"] == me:
                    self.save("mail", dict(mail, state="accepted"), rid)
            effective = a.get("effective_scope", "off")
            sources = a.get("effective_sources", [])
            limit = w.get("memory_scope", "off")
            require(
                type(sources) is list
                and bool(sources) == (effective == "selected")
                and (
                    effective == "off"
                    or effective == limit
                    and set(sources) <= set(w.get("memory_sources", []))
                    or limit == "combined"
                    and effective == "work"
                ),
                "outside_memory_grant",
            )
            return save(
                "worker",
                dict(
                    w,
                    state="running",
                    effective_scope=effective,
                    effective_sources=sources,
                ),
            )
        if op == "worker.prompt":
            require(w["assignee"] == me and w["state"] == "running")
            return save(
                "worker",
                dict(
                    w,
                    prompt=fresh("approval"),
                    decision=None,
                    reason=None,
                    question=text(a["question"]),
                    state="waiting",
                ),
            )
        if op in ("approve", "deny"):
            require(
                owner
                and self.trusted
                and w["state"] == "waiting"
                and a["prompt"] == w["prompt"]
            )
            return save(
                "worker",
                dict(w, state="running", decision=op, reason=text(a["reason"])),
            )
        if op in ("worker.stop", "worker.abandon"):
            require(owner)
            # Fence a stopped attempt and every descendant. A running process must
            # confirm cancellation separately. Never treat a fence as proof of exit.
            state = "abandoned" if op == "worker.abandon" else "cancelled"
            return {
                "id": w["id"],
                "fenced": self.fence([w], state),
                "stopConfirmed": False,
            }
        require(op == "worker.done" and w["assignee"] == me and w["state"] == "running")
        state = a["status"]
        require(state in ("failed", "completed"))
        output = text(a["result"])
        save("task", dict(t, status=state))
        result = save(
            "worker", dict(w, state=state, output=output, finished=timestamp())
        )
        for recipient in dict.fromkeys([w.get("origin", run["owner"]), run["owner"]]):
            if recipient != me and not self.get("session", recipient).get("revoked"):
                self.post(
                    run,
                    recipient,
                    "worker_done",
                    output,
                    dispatch=w["id"],
                    task=t["id"],
                    status=state,
                )
        for item in self.rows("task", rid):
            if item["status"] == "pending" and ready(item):
                save("task", dict(item, status="ready"))
        return result

    def summary(self, doc, reader=None):
        member = self.actor
        reader = reader or self.reader
        key = doc["id"]
        seen = self.db.execute(
            "SELECT seen FROM cursors WHERE doc=? AND actor=?", (key, reader)
        ).fetchone()
        cursor = seen[0] if seen else 0
        unread = self.db.execute(
            "SELECT count(*) FROM revisions WHERE doc=? AND rev>? AND author<>?",
            (key, cursor, member),
        ).fetchone()[0]
        obj = dict(doc, seen=cursor, unread=unread)
        obj["grant"] = doc.get("epochs", {}).get(member, 0)
        obj.pop("epochs", None)
        if self.trusted and reader == member:
            obj["userUnread"] = self.summary(doc, "person:" + member)["unread"]
        return obj

    def document(self):
        op, a, me = self.op, self.a, self.actor
        if op == "doc.list":
            return {
                "items": [
                    self.summary(d)
                    for d in self.rows("doc")
                    if me in d["roles"]
                    and (not a.get("team") or a["team"] == d.get("team"))
                    and (not self.partner or self.partner in d["roles"])
                ]
            }
        if op == "doc.create":
            require(self.trusted)
            roles = {p: "write" for p in self.peers(a.get("members", []))}
            for p in a.get("readers", []):
                require(p in roles)
                roles[p] = "read"
            roles[me] = "owner"
            team = None
            if a.get("team"):
                team = self.get("team", a["team"])
                require(team["owner"] == me)
                roles = {m["id"]: "write" for m in team["members"]
                         if not self.get("session", m["id"]).get("revoked")}
                roles[me] = "owner"
            return self.make_board(a["title"], roles, a.get("sections", []), team)
        key = a["doc"]
        doc = self.get("doc", key)
        require(not a.get("team") or doc.get("team") == a["team"])
        role = doc["roles"].get(me)
        require(role)
        if op == "doc.publish":
            # Start a clean revision stream. Only the reviewed text, title,
            # recipient and requested role are copied from this request.
            require(
                role == "owner" and self.trusted and a["through"] == doc["rev"],
                "review_required",
            )
            destination = text(a["member"], 220)
            require(
                destination != me
                and not self.get("session", destination).get("revoked")
            )
            require(a["role"] in ("read", "write"))
            target = fresh("doc")
            published = {
                "id": target,
                "title": text(a["title"], 220),
                "owner": me,
                "roles": {me: "owner", destination: a["role"]},
                "rev": 1,
            }
            self.db.execute(
                "INSERT INTO revisions VALUES(?,?,?,?,?,?)",
                (
                    target,
                    1,
                    text(a["section"], 160),
                    me,
                    text(a["body"], 64000),
                    timestamp(),
                ),
            )
            return self.save("doc", published)
        if op == "doc.member":
            require(role == "owner" and self.trusted and not doc.get("autoBoard") and not doc.get("team"))
            member = text(a["member"], 220)
            require(member != me)
            if a.get("role") == "removed":
                self.remove_document_member(doc, member)
            else:
                require(
                    a["role"] in ("read", "write")
                    and not self.get("session", member).get("revoked")
                )
                if member not in doc["roles"] and doc["rev"] > 0:
                    require(
                        a.get("same_scope") is True
                        or a.get("reviewed_through") == doc["rev"],
                        "review_required",
                    )
                doc["roles"][member] = a["role"]
            return self.save("doc", doc)
        self.db.execute(
            "INSERT OR IGNORE INTO cursors(doc,actor) VALUES(?,?)", (key, self.reader)
        )
        if op == "doc.read":
            summary = self.summary(doc)
            after = a.get("after", summary["seen"])
            require(type(after) is int and 0 <= after <= doc["rev"])
            rows = []
            size = 0
            for row in self.db.execute(
                """SELECT rev,section,author,body,stamp FROM revisions
                         WHERE doc=? AND rev>? ORDER BY rev LIMIT 100""",
                (key, after),
            ):
                rows.append(
                    dict(zip(("rev", "section", "author", "body", "stamp"), row))
                )
                size += len(row[3].encode())
                if size >= min(240000, max(10000, int(a.get("pageBytes", 240000)))):
                    break
            through = rows[-1]["rev"] if rows else after
            self.db.execute(
                """UPDATE cursors SET fetched=max(fetched,?)
                             WHERE doc=? AND actor=? AND fetched>=?""",
                (through, key, self.reader, after),
            )
            files = [
                {k: v for k, v in x.items() if k != "path"}
                for x in self.rows("attachment", key)
            ]
            return dict(summary, changes=rows, through=through, attachments=files)
        if op == "doc.ack":
            require(self.advance)
            rev = a["through"]
            require(type(rev) is int and 0 <= rev <= doc["rev"])
            updated = self.db.execute(
                """UPDATE cursors SET seen=max(seen,?)
                         WHERE doc=? AND actor=? AND fetched>=?""",
                (rev, key, self.reader, rev),
            )
            require(updated.rowcount == 1, "not_fetched")
            return self.summary(doc)
        if op == "attachment.read":
            ref = self.get("attachment", a["id"])
            require(ref["doc"] == key and self.trusted)
            offset = a.get("offset", 0)
            require(type(offset) is int and 0 <= offset <= ref["size"])
            with opened(ref["path"]) as stream:
                require(fingerprint(stream) == ref["fingerprint"], "file_changed")
                stream.seek(offset)
                chunk = stream.read(262144)
            return {
                "chunk": base64.b64encode(chunk).decode(),
                "sha256": ref["sha256"],
                "next": offset + len(chunk),
                "size": ref["size"],
            }
        require(role in ("owner", "write"))
        if op == "attachment.chunk":
            require(self.trusted)
            token = str(uuid.UUID(text(a["upload"], 36)))
            offset = a["offset"]
            data = base64.b64decode(a["data"], validate=True)
            require(type(offset) is int and 0 <= offset and len(data) <= 262144)
            folder = self.root / "attachments"
            folder.mkdir(mode=0o700, exist_ok=True)
            require(not folder.is_symlink())
            upload = folder / (digest(encode([me, key, token]).encode()) + ".partial")
            fd = os.open(upload, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
            with os.fdopen(fd, "r+b") as stream:
                stream.seek(0, 2)
                if stream.tell() == offset:
                    stream.write(data)
                    stream.flush()
                    os.fsync(stream.fileno())
                else:
                    stream.seek(offset)
                    require(stream.read(len(data)) == data, "invalid_offset")
            if not a.get("final"):
                return {"next": offset + len(data)}
            require(upload.stat().st_size == offset + len(data))
            h = hashlib.sha256()
            with opened(upload) as stream:
                for part in iter(lambda: stream.read(262144), b""):
                    h.update(part)
            require(h.hexdigest() == a["sha256"], "digest_mismatch")
            name = text(a["name"], 255)
            require(Path(name).name == name and name not in (".", ".."))
            final = folder / h.hexdigest()
            if final.exists():
                require(
                    not final.is_symlink()
                    and final.stat().st_size == upload.stat().st_size
                )
                upload.unlink()
            else:
                os.replace(upload, final)
            with opened(final) as stream:
                f = fingerprint(stream)
            item = self.save(
                "attachment",
                {
                    "id": fresh("attachment"),
                    "doc": key,
                    "name": name,
                    "path": str(final),
                    "fingerprint": f,
                    "size": f[2],
                    "sha256": h.hexdigest(),
                    "author": me,
                },
                key,
            )
            section, body, base = item["id"], name, 0
        elif op == "attachment.add":
            require(self.trusted)
            path = Path(text(a["path"], 4096))
            require(
                path.is_absolute()
                and path == path.resolve()
                and self.root.resolve() not in path.parents
            )
            h = hashlib.sha256()
            with opened(path) as stream:
                f = fingerprint(stream)
                for part in iter(lambda: stream.read(262144), b""):
                    h.update(part)
                require(fingerprint(stream) == f, "file_changed")
            file = self.save(
                "attachment",
                {
                    "id": fresh("attachment"),
                    "doc": key,
                    "name": path.name,
                    "path": str(path),
                    "fingerprint": f,
                    "size": f[2],
                    "sha256": h.hexdigest(),
                    "author": me,
                },
                key,
            )
            section = file["id"]
            body = file["name"]
            base = 0
        else:
            require(op == "doc.update", "unknown_operation")
            body = text(a["body"], 64000)
            section = text(a.get("section", "Progress"), 160)
            require(not section.startswith("attachment:"))
            base = a.get("base", 0)
            if a.get("append") is True:
                section = section + " · " + fresh("note")
                base = 0
        previous = self.db.execute(
            """SELECT rev,body FROM revisions WHERE doc=? AND section=?
                            ORDER BY rev DESC LIMIT 1""",
            (key, section),
        ).fetchone()
        head = previous[0] if previous else 0
        if base != head:
            return {
                "status": "conflict",
                "head": head,
                "section": section,
                "current": previous[1] if previous else "",
                "draft": body,
            }
        author = me
        if "exchange" in a:
            require(
                op == "doc.update"
                and role == "owner"
                and self.trusted
                and a.get("append") is True
            )
            author = "external:" + str(uuid.UUID(text(a["exchange"], 36)))
        doc["rev"] += 1
        self.db.execute(
            "INSERT INTO revisions VALUES(?,?,?,?,?,?)",
            (key, doc["rev"], section, author, body, timestamp()),
        )
        self.save("doc", doc)
        return {"id": key, "rev": doc["rev"], "section": section, "status": "saved"}


def opened(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise ValueError("invalid_attachment")
    return os.fdopen(fd, "rb")


def fingerprint(stream):
    s = os.fstat(stream.fileno())
    return [s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns]


def execute(root, request):
    db = Runtime(root)
    try:
        return {"ok": True, "result": db.call(request)}
    except ValueError as exc:
        return {
            "ok": False,
            "error": str(exc) if str(exc).isidentifier() else "invalid_request",
        }
    except (KeyError, TypeError, IndexError, OverflowError, AttributeError):
        return {"ok": False, "error": "invalid_request"}
    except (OSError, sqlite3.Error):
        return {"ok": False, "error": "storage_unavailable"}
    finally:
        db.db.close()


def remote(host, request):
    import re
    import subprocess

    require(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,127}", host), "invalid_host")
    script = Path(__file__).read_text().split("\nif __name__ ==")[0]
    payload = base64.b64encode(encode(request).encode()).decode()
    batch = (
        script
        + "\nos.umask(0o077)\nprint(encode(execute(Path.home()/'.jarvis-id',json.loads(base64.b64decode('"
        + payload
        + "')))))\n"
    )
    child = subprocess.run(
        [
            "/usr/bin/ssh",
            "-T",
            "-oBatchMode=yes",
            "-oStrictHostKeyChecking=yes",
            "-oForwardAgent=no",
            "-oClearAllForwardings=yes",
            "-oConnectTimeout=6",
            "--",
            host,
            "python3 -I -S -B -",
        ],
        input=batch.encode(),
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        timeout=22,
        check=False,
    )
    if child.returncode:
        raise ConnectionError()
    answer = json.loads(child.stdout)
    if not isinstance(answer, dict) or type(answer.get("ok")) != bool:
        raise ConnectionError()
    return answer


def route(root, request, transport=remote):
    """Replicate only the participant's own writes. Conflicts stay visible until resolved."""
    import subprocess

    # Do not mutate the caller's packet. A replay must target the same host.
    request = dict(request)
    host = request.pop("remote", "")
    if not host:
        return execute(root, request)
    require(request["op"] not in ("attachment.add",), "remote_paths_not_accepted")
    key = digest(encode([host, request["actor"]]).encode())
    folder = root / "replicas" / key
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    cache = folder / "cache.sqlite3"
    db = sqlite3.connect(cache, timeout=10)
    try:
        with db:
            db.execute(
                "CREATE TABLE IF NOT EXISTS pending (id TEXT PRIMARY KEY, packet TEXT, conflict TEXT)"
            )
            db.execute(
                "CREATE TABLE IF NOT EXISTS snapshot (key TEXT PRIMARY KEY, data TEXT)"
            )
            op = request["op"]
            token = request.get("request")
            durable = op in (
                "doc.update",
                "worker.done",
                "worker.stopped",
                "worker.stop",
            )
            if op == "sync.flush":
                require(request.get("host") is True)
            if op == "sync.list":
                return {
                    "ok": True,
                    "result": {
                        "items": [
                            {"id": k, "conflict": v}
                            for k, v in db.execute(
                                "SELECT id,conflict FROM pending ORDER BY rowid"
                            )
                        ]
                    },
                }
            if op == "sync.drop":
                require(request.get("host") is True)
                db.execute("DELETE FROM pending WHERE id=?", (request["args"]["id"],))
                return {"ok": True, "result": {"status": "discarded"}}
            if durable:
                text(token, 128)
                original = db.execute(
                    "SELECT packet FROM pending WHERE id=?", (token,)
                ).fetchone()
                require(
                    not original or original[0] == encode(request),
                    "request_id_conflict",
                )
                db.execute(
                    "INSERT OR IGNORE INTO pending VALUES(?,?,NULL)",
                    (token, encode(request)),
                )
        cache_key = encode([op, request.get("args", {})])
        try:
            if durable:
                previous = db.execute(
                    "SELECT conflict FROM pending WHERE id=?", (token,)
                ).fetchone()
                if previous and previous[0]:
                    return json.loads(previous[0])
            if op not in ("session.register", "session.revoke"):
                for uid, packet in db.execute(
                    "SELECT id,packet FROM pending WHERE conflict IS NULL ORDER BY CASE json_extract(packet,'$.op') WHEN 'worker.stop' THEN 0 WHEN 'worker.stopped' THEN 1 WHEN 'worker.done' THEN 2 ELSE 3 END, rowid LIMIT 20"
                ).fetchall():
                    answer = transport(host, json.loads(packet))
                    with db:
                        if not answer.get("ok") and answer.get("error") in (
                            "forbidden",
                            "session_expired",
                            "unavailable",
                            "grant_replaced",
                        ):
                            db.execute("DELETE FROM snapshot")
                        if (
                            answer.get("result", {}).get("status") == "conflict"
                            or not answer["ok"]
                        ):
                            db.execute(
                                "UPDATE pending SET conflict=? WHERE id=?",
                                (encode(answer), uid),
                            )
                        else:
                            db.execute("DELETE FROM pending WHERE id=?", (uid,))
                    if durable and token == uid:
                        return answer
            if durable:
                return {"ok": True, "result": {"status": "pending", "id": token}}
            if op == "sync.flush":
                counts = db.execute(
                    "SELECT count(*),count(conflict) FROM pending"
                ).fetchone()
                return {
                    "ok": True,
                    "result": {
                        "pending": counts[0] - counts[1],
                        "conflicts": counts[1],
                    },
                }
            answer = transport(host, request)
            with db:
                if answer["ok"] and op == "session.revoke":
                    db.execute("DELETE FROM pending")
                    db.execute("DELETE FROM snapshot")
                if answer["ok"] and op in ("doc.read", "doc.list"):
                    # A fresh authorised list invalidates all obsolete pages,
                    # regardless of the page size or whether a grant was reissued.
                    if op == "doc.list" and not request.get("args", {}).get(
                        "assignment"
                    ):
                        grants = {
                            d["id"]: d.get("grant", 0)
                            for d in answer["result"]["items"]
                        }
                        for k, raw in db.execute(
                            "SELECT key,data FROM snapshot"
                        ).fetchall():
                            saved = json.loads(raw)["result"]
                            docs = saved.get("items", [saved])
                            if any(
                                grants.get(d.get("id")) != d.get("grant", 0)
                                for d in docs
                            ):
                                db.execute("DELETE FROM snapshot WHERE key=?", (k,))
                    db.execute(
                        "INSERT OR REPLACE INTO snapshot VALUES(?,?)",
                        (cache_key, encode(answer)),
                    )
                if not answer["ok"] and answer["error"] in (
                    "forbidden",
                    "session_expired",
                    "unavailable",
                ):
                    db.execute("DELETE FROM snapshot")
            return answer
        except (
            ConnectionError,
            OSError,
            subprocess.TimeoutExpired,
            json.JSONDecodeError,
        ):
            if durable:
                return {"ok": True, "result": {"status": "pending", "id": token}}
            if op in ("doc.list", "doc.read") and request.get("host") is True:
                last = db.execute(
                    "SELECT data FROM snapshot WHERE key=?", (cache_key,)
                ).fetchone()
                if last:
                    result = json.loads(last[0])
                    result["result"]["offline"] = True
                    return result
            return {"ok": False, "error": "delivery_unconfirmed"}
    finally:
        db.close()


if __name__ == "__main__":
    os.umask(0o077)
    try:
        root = Path.home() / "Library/Application Support/Jarvis/runtime-v1"
        if len(sys.argv) == 3 and sys.argv[1] == "--store":
            root = Path(sys.argv[2])
        packet = json.loads(sys.stdin.buffer.read(4000000))
        result = route(root, packet)
    except (
        KeyError,
        ValueError,
        IndexError,
        TypeError,
        AttributeError,
        sqlite3.Error,
        OSError,
        OverflowError,
    ):
        result = {"ok": False, "error": "invalid_request"}
    print(encode(result))
