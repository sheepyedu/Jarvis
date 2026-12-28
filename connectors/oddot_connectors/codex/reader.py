"""Read-only source adapter. Also sent via stdin to Python on the selected SSH host."""

import json
import re
import sqlite3
import sys
from contextlib import closing
from pathlib import Path

UUID = re.compile(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}")
ROLLOUT = re.compile(r"rollout-.*-(" + UUID.pattern + r")\.jsonl(?:\.zst)?$")


def connect(path):
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=4)
    db.execute("PRAGMA query_only=ON")
    db.execute("PRAGMA temp_store=MEMORY")
    db.execute("PRAGMA trusted_schema=OFF")
    return closing(db)


def versioned(folder, prefix):
    files = [
        p
        for p in folder.glob(prefix + "_*.sqlite")
        if p.stem[len(prefix) + 1 :].isdigit() and p.is_file()
    ]
    return max(files, key=lambda f: int(f.stem.rsplit("_", 1)[1]), default=None)


def sources(home):
    native = home / ".codex"
    orca = home / (
        "Library/Application Support/orca" if sys.platform == "darwin" else ".orca"
    )
    return native, orca, orca / "agent-session-domain.db"


def mappings(db):
    # Only relationships for the Codex provider and the current chat epoch.
    return db.execute("""
        SELECT r.session_id, r.adopted_native_id,
               json_extract(r.record_json,'$.createdAt'),json_extract(r.record_json,'$.updatedAt'),
               EXISTS(SELECT 1 FROM journal_items i WHERE i.session_id=s.session_id
               AND i.epoch=s.epoch AND i.kind='message' AND i.message_role IN ('user','assistant')
               AND i.hidden=0 AND i.root=1 AND i.subagent_row=0)
        FROM agent_session_records r LEFT JOIN journal_chat_state s ON s.session_id=r.session_id
        WHERE json_extract(r.record_json,'$.provider')='codex'
        """)


def scan(home, *, include_orca=True):
    native, orca, journal = sources(home)
    state = versioned(native, "state")
    history = versioned(native, "thread_history")
    if not state and not (include_orca and journal.is_file()):
        raise RuntimeError("no_source")
    available = set()
    if history:
        with connect(history) as db:
            available = {
                r[0]
                for r in db.execute(
                    "SELECT thread_id FROM thread_history_projection_state"
                )
            }
    paths = {}
    for name in ("sessions", "archived_sessions"):
        folder = native / name
        if folder.is_symlink():
            continue
        for p in folder.rglob("rollout-*.jsonl*"):
            m = ROLLOUT.fullmatch(p.name)
            if (
                m
                and not p.is_symlink()
                and p.is_file()
                and (
                    m[1] not in paths
                    or paths[m[1]].stat().st_mtime_ns < p.stat().st_mtime_ns
                )
            ):
                paths[m[1]] = p
    rows = {}
    if state:
        with connect(state) as db:
            for uid, cwd, created, updated, archived, source, declared in db.execute(
                "SELECT id,cwd,created_at,updated_at,archived,source,rollout_path FROM threads"
            ):
                if not UUID.fullmatch(uid):
                    raise ValueError("unknown_thread_id")
                p = paths.get(uid)
                rows[uid] = {
                    "id": uid,
                    "cwd": cwd,
                    "created": created * 1000,
                    "updated": updated * 1000,
                    "archived": int(bool(archived)),
                    "subagent": int("subagent" in source.lower()),
                    "rollout": str(p) if p else None,
                    "bytes": p.stat().st_size if p else 0,
                    "history": str(history) if uid in available else None,
                    "resolved": int(bool(p) and str(p) != declared),
                }
    links = []
    empty = 0
    if include_orca and journal.is_file():
        with connect(journal) as db:
            for sid, uid, created, updated, visible in mappings(db):
                if not visible:
                    empty += 1
                    continue
                if not UUID.fullmatch(sid) or (uid and not UUID.fullmatch(uid)):
                    raise ValueError("unknown_journal_id")
                key = uid or "orca:" + sid
                if key not in rows:
                    rows[key] = {
                        "id": key,
                        "cwd": None,
                        "created": created,
                        "updated": updated,
                        "archived": 0,
                        "subagent": 0,
                        "rollout": None,
                        "bytes": 0,
                        "history": str(history) if uid in available else None,
                        "resolved": 0,
                    }
                links.append({"session": sid, "id": key, "journal": str(journal)})
    # Never read the attachment index, which may itself contain large text excerpts.
    files = []
    codex_sessions = {l["session"] for l in links}
    for root, provider in [
        (native / "attachments", "codex"),
        (orca / "agent-session-attachments", "orca"),
    ]:
        if provider == "orca" and not include_orca:
            continue
        if root.is_symlink():
            continue
        for path in root.glob("*/*"):
            if provider == "orca" and path.parent.name not in codex_sessions:
                continue
            if (
                not path.parent.is_symlink()
                and not path.is_symlink()
                and path.is_file()
                and UUID.fullmatch(path.parent.name)
            ):
                files.append(
                    {
                        "path": str(path),
                        "provider": provider,
                        "bytes": path.stat().st_size,
                    }
                )
    return {
        "threads": list(rows.values()),
        "links": links,
        "files": files,
        "empty_orca": empty,
        "has_state": bool(state),
        "has_orca": include_orca and journal.is_file(),
        "orca_skipped": not include_orca,
        "has_history": bool(history),
    }


def clean(text):
    # Conservative suppression of typical secret assignments. Not a DLP guarantee.
    return re.sub(
        r"(?i)(?:bearer\s+|(?:password|api[_-]?key|token|secret)\s*[:=]\s*[\"']?)[^\s\"']+|(?:sk-|ghp_|github_pat_)[\w-]{12,}",
        "[redacted]",
        text,
    )


def page(home, request):
    uid = request["id"]
    via = request["via"]
    after, limit, chars = (request[k] for k in ("after", "limit", "chars"))
    skip = request.get("skip", 0)
    if not (
        0 <= skip
        and (skip == 0 or limit == 1)
        and UUID.fullmatch(uid)
        and via in ("orca", "codex")
        and -1 <= after < 2**63
        and 1 <= limit <= 50
        and 1 <= chars <= 4000
    ):
        raise ValueError("invalid_page")
    native, _, journal = sources(home)
    if via == "orca":
        path = journal
        sql = """SELECT i.ordinal,i.message_role,NULL,i.payload_json FROM journal_items i
            JOIN journal_chat_state s USING(session_id,epoch)
            JOIN agent_session_records r ON r.session_id=i.session_id
            WHERE i.session_id=? AND json_extract(r.record_json,'$.provider')='codex'
              AND i.hidden=0 AND i.root=1 AND i.subagent_row=0 AND i.kind='message'
              AND i.message_role IN ('user','assistant') AND i.ordinal>?
            ORDER BY i.ordinal LIMIT ?"""
    else:
        path = versioned(native, "thread_history")
        if not path:
            raise RuntimeError("history_unavailable")
        registry = versioned(native, "state")
        if not registry:
            raise RuntimeError("no_registry")
        with connect(registry) as state:
            if not state.execute("SELECT 1 FROM threads WHERE id=?", (uid,)).fetchone():
                raise RuntimeError("missing_thread")
        sql = """SELECT rollout_ordinal,item_type,created_at_ms,item_json FROM thread_items
            WHERE thread_id=? AND item_type IN ('userMessage','agentMessage') AND rollout_ordinal>?
            ORDER BY rollout_ordinal LIMIT ?"""
    output = []
    with connect(path) as db:
        db.execute("BEGIN")
        if via == "orca":
            mapping = db.execute(
                "select adopted_native_id from agent_session_records where session_id=?",
                (uid,),
            ).fetchone()
            if not mapping or (mapping[0] or "orca:" + uid) != request["native"]:
                raise RuntimeError("stale_mapping")
        for pos, role, stamp, raw in db.execute(sql, (uid, after, limit + 1)):
            if len(output) == limit:
                return {"messages": output, "next": output[-1]["position"]}
            item = json.loads(raw)
            if via == "orca":
                body = item["body"]
                if body.get("role") != role:
                    raise ValueError("unexpected_role")
                blocks = body.get("blocks", [])
                stamp = item.get("observedAt")
            elif role == "userMessage":
                role = "user"
                blocks = item.get("content", [])
            else:
                role = "assistant"
                blocks = [{"type": "text", "text": item.get("text")}]
            text = clean(
                "\n".join(
                    b["text"]
                    for b in blocks
                    if isinstance(b, dict)
                    and b.get("type") == "text"
                    and isinstance(b.get("text"), str)
                )
            )
            output.append(
                {
                    "position": pos,
                    "role": role,
                    "at_ms": stamp,
                    "text": text[skip : skip + chars],
                    "truncated": len(text) > skip + chars,
                    "next_char": skip + chars if len(text) > skip + chars else None,
                }
            )
    return {"messages": output, "next": None}


def run(request, include_orca=False):
    if request is None:
        return scan(Path.home(), include_orca=include_orca)
    if not include_orca and request.get("via") == "orca":
        raise ValueError("orca_disconnected")
    return page(Path.home(), request)
