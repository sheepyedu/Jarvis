"""Session-local Jarvis memory bridge. The signed desktop owns all memory writes."""

import json
import re
import sys
import uuid


def desktop(request):
    print(json.dumps({"jarvis_audio": request}, separators=(",", ":")), flush=True)
    line = sys.stdin.buffer.readline(2 * 1024 * 1024)
    if not line:
        raise RuntimeError("memory_offline")
    reply = json.loads(line)
    if not isinstance(reply, dict) or reply.get("error") == "access_revoked":
        raise RuntimeError("memory_revoked")
    return reply


def comparable(text):
    return re.sub(r"[^\w]", "", text.casefold())


class RecordingMemory:
    """Stage changes while the audio turn runs. Incomplete turns have no side effects."""

    def __init__(self, bridge, allowed, grant=""):
        self.grant = grant
        self.allowed = allowed
        self.bridge = bridge
        info = self.request({"op": "tools"})
        self.tools = info.get("tools", [])
        self.names = {spec["name"] for spec in self.tools}
        self.guidance = info.get("guidance", "")
        if not {"memory_get", "memory_create", "memory_update"} <= self.names:
            raise RuntimeError("memory_offline")
        self.begin()

    def begin(self):
        self.versions = {}
        self.pending = {}

    def request(self, request):
        if not self.allowed():
            raise RuntimeError("memory_revoked")
        return self.bridge(request)

    def invoke(self, name, parameters):
        if name not in self.names or not isinstance(parameters, dict):
            raise RuntimeError("unexpected_tool")
        args = dict(parameters)
        if name not in {"memory_update", "memory_create"}:
            reply = self.request({"op": "read", "name": name, "args": args})
            if name == "memory_get" and "revision" in reply:
                self.versions[reply["id"].lower()] = reply["revision"]
            return reply

        quote = args.pop("quote", None)
        if not isinstance(quote, str) or not comparable(quote) or len(quote) > 500:
            return {
                "error": "quote_required",
                "hint": "Supply a short exact quote from this clip.",
            }
        if name == "memory_update":
            key = str(args.get("id", "")).lower()
            if key not in self.versions:
                return {
                    "error": "read_first",
                    "hint": "Call memory_get on the current ID before editing.",
                }
            args["expectedRevision"] = self.versions[key]
        else:
            key = (
                args.get("category", ""),
                str(args.get("title", "")).strip().casefold(),
            )
            if not isinstance(key[0], str) or not key[1]:
                return {"error": "category_and_title_required"}
        change = {"name": name, "args": args}
        checked = self.request({"op": "validate", **change})
        if checked.get("ok") is not True:
            return checked
        self.pending[key] = (quote, change)
        return {"status": "staged", "pending": len(self.pending)}

    def enqueue(self, db, accepted):
        # Match only committed lines from this new time range, not the overlapping lead-in.
        unmatched = 0
        for quote, change in self.pending.values():
            snippet = comparable(quote)
            line = next(
                (key for key, text in accepted if snippet in comparable(text)), None
            )
            if line is None:
                unmatched += 1
                continue
            db.execute(
                "INSERT INTO memory_queue(token,line,change) VALUES(?,?,?)",
                (
                    str(uuid.uuid4()),
                    line,
                    json.dumps(dict(change, grant=self.grant), ensure_ascii=False),
                ),
            )
        self.begin()
        return unmatched

    def deliver(self, db, state):
        # The queue is committed with the transcript cursor. Do not retranscribe if
        # the app exits between a commit and its acknowledgement.
        until = db.execute("SELECT max(rowid) FROM memory_queue").fetchone()[0]
        if until is None:
            return
        for token, raw in db.execute(
            "SELECT q.token,q.change FROM memory_queue q JOIN lines l ON q.line=l.id "
            "WHERE q.rowid<=? ORDER BY q.rowid",
            (until,),
        ).fetchall():
            if json.loads(raw).get("grant", "") != self.grant:
                reply = {"error": "protected_record"}
            else:
                reply = self.request({"op": "commit", "token": token})
            if reply.get("ok") is True:
                key = "memory_created" if reply.get("created") else "memory_updated"
                if reply.get("changed"):
                    state[key] = state.get(key, 0) + 1
            elif reply.get("error") in {
                "revision_conflict",
                "duplicate_record",
                "protected_record",
                "invalid_arguments",
                "record_not_found",
                "invalid_memory_link",
            }:
                # A later edit wins. Do not keep retrying a stale diff.
                state["memory_skipped"] = state.get("memory_skipped", 0) + 1
            else:
                raise RuntimeError("memory_offline")
            with db:
                db.execute("DELETE FROM memory_queue WHERE token=?", (token,))
