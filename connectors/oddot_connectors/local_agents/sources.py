"""Read local, user-visible conversation sources. Only locators leave scan()."""

import json
import re
import sqlite3
from contextlib import closing
from datetime import datetime
from urllib.parse import unquote, urlsplit

PROVIDERS = ("orca", "antigravity", "claude")
ID = re.compile(r"(?:local_)?[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
LIMIT = 16 * 1024 * 1024
VISIBLE = """i.kind='message' AND i.hidden=0 AND i.root=1 AND i.subagent_row=0
 AND i.message_role IN ('user','assistant')"""


def ro(path):
    c = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=5)
    c.execute("pragma query_only=on")
    c.execute("pragma trusted_schema=off")
    c.execute("pragma temp_store=memory")
    return closing(c)


def exists(p, home):
    return (
        p.is_absolute()
        and p.is_relative_to(home)
        and all(
            not s.is_symlink()
            for s in [p, *p.parents]
            if s != home and s.is_relative_to(home)
        )
        and p.is_file()
    )


def ms(value):
    if isinstance(value, int) and 0 < value < 10**14:
        return value
    if isinstance(value, str) and value.startswith("20"):
        try:
            return int(datetime.fromisoformat(value).timestamp() * 1000)
        except ValueError:
            return None
    return None


def workspace(v):
    if isinstance(v, str) and v.startswith("/") and "\n" not in v and len(v) < 4096:
        return v
    return None


def ref(kind, uid, origin, path, ts, cwd=None, lookup=None, ready=False, parent=None):
    return {
        "kind": kind,
        "id": uid,
        "origin": origin,
        "path": str(path) if path else None,
        "updated": ts,
        "project": workspace(cwd),
        "lookup": str(lookup) if lookup else None,
        "ready": int(ready),
        "parent": parent,
        "bytes": path.stat().st_size if path else 0,
    }


def orca(home):
    path = home / "Library/Application Support/orca/agent-session-domain.db"
    if not exists(path, home):
        return [], []
    records = []
    links = []
    with ro(path) as db:
        sql = f"""SELECT r.session_id,r.adopted_native_id,json_extract(r.record_json,'$.provider'),
        json_extract(r.record_json,'$.location.workspaceId'),json_extract(r.record_json,'$.updatedAt'),
        s.last_activity_at,EXISTS(SELECT 1 FROM journal_items i WHERE i.session_id=r.session_id
          AND i.epoch=s.epoch AND {VISIBLE})
        FROM agent_session_records r LEFT JOIN journal_chat_state s USING(session_id)"""
        for sid, uid, provider, w, t, last, visible in db.execute(sql):
            if not ID.fullmatch(sid) or provider not in (
                "codex",
                "claude",
                "antigravity",
            ):
                continue
            if uid and not ID.fullmatch(uid):
                uid = None
            cwd = (w or "").split("::", 1)[-1]
            obj = ref(
                "orca", sid, provider, None, ms(last) or ms(t), cwd, path, visible
            )
            records.append(obj)
            if uid:
                links.append(("orca", sid, provider, uid))
    return records, links


def ag_workspace(raw):
    try:
        a = json.loads(raw or "[]")
        if isinstance(a, list) and a and isinstance(a[0], str):
            url = urlsplit(a[0])
            if url.scheme == "file" and not url.netloc:
                return unquote(url.path)
    except ValueError:
        pass
    return None


def antigravity(home):
    records = {}
    for name in ("antigravity", "antigravity-cli"):
        root = home / ".gemini" / name
        path = root / "conversation_summaries.db"
        if not exists(path, home):
            continue
        with ro(path) as db:
            db.execute("BEGIN")
            visible = {
                x[0]
                for x in db.execute("""select distinct conversation_id from conversations_fts
                where length(user_step_byte_offsets)>0 or length(agent_step_byte_offsets)>0""")
            }
            for uid, ts, dirs, parent in db.execute(
                "select conversation_id,last_modified_time,workspace_uris,parent_conversation_id from conversation_summaries"
            ):
                if not ID.fullmatch(uid):
                    continue
                file = next(
                    (
                        p
                        for ext in (".db", ".pb")
                        if exists((p := root / "conversations" / (uid + ext)), home)
                    ),
                    None,
                )
                row = ref(
                    "antigravity",
                    uid,
                    name,
                    file,
                    ms(ts),
                    ag_workspace(dirs),
                    path,
                    uid in visible,
                    parent if parent and ID.fullmatch(parent) else None,
                )

                def score(x):
                    return (x["ready"], bool(x["path"]), x["updated"] or 0)

                if uid not in records or score(row) > score(records[uid]):
                    records[uid] = row
    return list(records.values())


def is_claude_log(path, home):
    if not path.is_relative_to(home) or ".." in path.parts:
        return False
    parts = path.relative_to(home).parts
    if len(parts) == 4 and parts[:2] == (".claude", "projects"):
        return True
    return (
        len(parts) == 11
        and parts[:2] == ("Library", "Application Support")
        and parts[2] in ("Claude", "Claude-3p")
        and parts[3] in ("claude-code-sessions", "local-agent-mode-sessions")
        and parts[-4:-2] == (".claude", "projects")
    )


def claude(home):
    records = {}
    links = []

    def logs(root, origin, pattern):
        if not root.is_dir():
            return
        for p in root.glob(pattern):
            if not ID.fullmatch(p.stem) or not exists(p, home):
                continue
            if p.stem in records and records[p.stem]["path"]:
                continue
            parent = p.parents[1].name if p.parent.name == "subagents" else None
            records[p.stem] = ref(
                "claude",
                p.stem,
                origin,
                p,
                p.stat().st_mtime_ns // 1000000,
                lookup=None,
                ready=p.stat().st_size > 0,
                parent=parent,
            )

    logs(home / ".claude/projects", "claude-code", "*/*.jsonl")
    for app in ("Claude", "Claude-3p"):
        for directory in ("claude-code-sessions", "local-agent-mode-sessions"):
            base = home / "Library/Application Support" / app / directory
            if not base.is_dir():
                continue
            logs(base, app + "/" + directory, "*/*/*/.claude/projects/*/*.jsonl")
            for p in base.glob("*/*/local_*.json"):
                if (
                    not ID.fullmatch(p.stem)
                    or not exists(p, home)
                    or p.stat().st_size > LIMIT
                ):
                    continue
                try:
                    obj = json.loads(p.read_bytes())
                except (UnicodeError, ValueError):
                    continue
                if not isinstance(obj, dict) or obj.get("sessionId") != p.stem:
                    continue
                uid = obj.get("cliSessionId")
                if not isinstance(uid, str) or not ID.fullmatch(uid):
                    continue
                if uid not in records:
                    records[uid] = ref(
                        "claude",
                        uid,
                        app + "/" + directory,
                        None,
                        ms(obj.get("lastActivityAt")),
                        lookup=p,
                    )
                target = records[uid]
                target["project"] = workspace(obj.get("cwd"))
                target["lookup"] = str(p)
                links.append(("desktop", p.stem, "claude", uid))
                for old in obj.get("previousCliSessionIds") or []:
                    if isinstance(old, str) and old in records and old != uid:
                        records[old]["parent"] = uid
    return list(records.values()), links


def scan(home, provider=None):
    # A provider-specific refresh must not even open a sibling's files.
    if provider == "orca":
        return orca(home)
    if provider == "claude":
        return claude(home)
    if provider == "antigravity":
        return antigravity(home), []
    if provider is not None:
        raise ValueError("invalid_source")
    oc, links = orca(home)
    ag = antigravity(home)
    cl, desktop = claude(home)
    native = {(x["kind"], x["id"]): x for x in ag + cl}
    sessions = {x["id"]: x for x in oc}
    for _, sid, kind, uid in links:
        row = sessions[sid]
        if kind == "codex" or not row["ready"]:
            continue
        if (kind, uid) not in native:
            native[kind, uid] = ref(
                kind, uid, "orca-only", None, row["updated"], row["project"]
            )
        elif not native[kind, uid]["project"]:
            native[kind, uid]["project"] = row["project"]
    return oc + list(native.values()), links + desktop


def blocks(v):
    if isinstance(v, str):
        return v
    if not isinstance(v, list):
        return ""
    return "\n".join(
        x["text"]
        for x in v
        if isinstance(x, dict)
        and x.get("type") == "text"
        and isinstance(x.get("text"), str)
    )


def claude_messages(path, uid, after, stats):
    with path.open("rb") as f:
        if after >= 0:
            # Position is the starting byte of the last emitted JSONL line.
            f.seek(after)
            while True:
                part = f.readline(LIMIT)
                if not part or part.endswith(b"\n"):
                    break
        while True:
            pos = f.tell()
            line = f.readline(LIMIT + 1)
            if not line:
                break
            if len(line) > LIMIT:
                stats["oversize"] += 1
                while line and not line.endswith(b"\n"):
                    line = f.readline(LIMIT)
                continue
            if pos <= after or not line.strip():
                continue
            try:
                item = json.loads(line)
            except (UnicodeError, ValueError):
                if not line.endswith(b"\n"):
                    break
                stats["malformed"] += 1
                continue
            if not isinstance(item, dict) or item.get("type") not in (
                "user",
                "assistant",
            ):
                continue
            if any(
                item.get(k)
                for k in (
                    "isMeta",
                    "isSidechain",
                    "isCompactSummary",
                    "isApiErrorMessage",
                    "isVirtual",
                )
            ):
                continue
            if item.get("sessionId") not in (None, uid):
                continue
            message = item.get("message")
            if not isinstance(message, dict) or message.get("role") != item["type"]:
                continue
            text = blocks(message.get("content"))
            if text.strip():
                yield pos, item["type"], ms(item.get("timestamp")), text


def orca_messages(path, sid, provider, expected, after):
    with ro(path) as db:
        db.execute("BEGIN")
        mapping = db.execute(
            "select adopted_native_id,json_extract(record_json,'$.provider') from agent_session_records where session_id=?",
            (sid,),
        ).fetchone()
        if mapping != (expected, provider):
            raise ValueError("stale_orca_mapping")
        sql = f"""select i.ordinal,i.message_role,i.payload_json from journal_items i
          join journal_chat_state s using(session_id,epoch)
          where i.session_id=? and {VISIBLE} and i.ordinal>? order by i.ordinal"""
        for pos, role, raw in db.execute(sql, (sid, after)):
            item = json.loads(raw)
            if item["body"].get("role") != role:
                raise ValueError("unexpected_role")
            text = blocks(item["body"].get("blocks"))
            if text.strip():
                yield pos, role, ms(item.get("observedAt")), text


def ag_messages(path, uid, after):
    # Search projections store UTF-8 byte offsets, not character offsets.
    with ro(path) as db:
        last = after
        for user, assistant, uo, ao in db.execute(
            """select user_body,agent_body,
            user_step_byte_offsets,agent_step_byte_offsets from conversations_fts
            where conversation_id=? and chunk_last_step>? order by chunk_index""",
            (uid, after),
        ):
            steps = []
            for role, body, offsets in (
                ("user", user, uo),
                ("assistant", assistant, ao),
            ):
                data = (body or "").encode("utf-8")
                pairs = json.loads(offsets or "[]") or []
                for i, (idx, start) in enumerate(pairs):
                    stop = pairs[i + 1][1] if i + 1 < len(pairs) else len(data)
                    if not (0 <= start <= stop <= len(data)):
                        raise ValueError("bad_offsets")
                    text = data[start:stop].decode().strip()
                    if text and idx > last:
                        steps.append((idx, role, None, text))
            for step in sorted(steps):
                if step[0] > last:
                    last = step[0]
                    yield step
