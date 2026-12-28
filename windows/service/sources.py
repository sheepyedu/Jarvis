"""Isolated, read-only Windows adapters. Inputs and credentials arrive on stdin only.

The process never creates a cache. Only the parent may publish a complete,
filtered snapshot. Adapter exceptions cannot leak request headers or data.
"""

from __future__ import annotations

import csv
import hashlib
import importlib.util
import io
import json
import mimetypes
import os
import re
import shutil
import sqlite3
import stat
import subprocess
import sys
import time
import types
from contextlib import closing
from datetime import UTC, datetime
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent
BUNDLED = (ROOT / "connectors").is_dir()
MODULES = ROOT / "connectors" if BUNDLED else ROOT.parents[1] / "connectors"
EXTRA = ROOT if BUNDLED else ROOT.parents[1] / "macOS/Resources/JarvisID"
sys.path[:0] = [str(ROOT), str(MODULES), str(EXTRA)]
import connector_sources as extra
from connector_oauth import access as oauth_access
from jarvis_connectors import gmail, mail, notion
from jarvis_connectors.codex_remote import reader as codex_reader
from jarvis_connectors.codex_remote import ssh_command
from jarvis_connectors.core import Http
from jarvis_connectors.tencent_meeting.report import Reports
from jarvis_connectors.wecom import AUTH as WECOM_AUTH
from jarvis_connectors.wecom import ME as WECOM_ME
from jarvis_connectors.wecom import METHODS as WECOM_METHODS
from jarvis_connectors.wecom import collect as wecom_collect
from jarvis_connectors.wecom import digest as wecom_digest


def leaf(package, name):
    """Import a stateless reader without importing its macOS-only launchd parent."""
    owner = "jarvis_connectors." + package
    folder = MODULES / "jarvis_connectors" / package
    if owner not in sys.modules:
        parent = types.ModuleType(owner)
        parent.__path__ = [str(folder)]
        sys.modules[owner] = parent
    key = owner + "." + name
    if key not in sys.modules:
        spec = importlib.util.spec_from_file_location(key, folder / (name + ".py"))
        module = importlib.util.module_from_spec(spec)
        sys.modules[key] = module
        spec.loader.exec_module(module)
    return sys.modules[key]


class ReaderError(Exception):
    pass


def fingerprint(*fields):
    return hashlib.sha256(json.dumps(fields, ensure_ascii=False).encode()).hexdigest()


def safe_path(raw, folder=False):
    if not raw or not isinstance(raw, str):
        raise ReaderError("path")
    path = Path(raw).expanduser().absolute()
    if any(
        p.is_symlink() or (hasattr(p, "is_junction") and p.is_junction())
        for p in [path, *path.parents]
    ):
        raise ReaderError("linked_path")
    if not (path.is_dir() if folder else path.is_file()):
        raise ReaderError("path")
    return path


def files(path, endings):
    if path.is_file():
        if path.suffix.lower() not in endings:
            raise ReaderError("format")
        yield path
        return
    for f in path.rglob("*"):
        if f.suffix.lower() in endings and f.is_file():
            yield safe_path(str(f))


def read(path, limit=64 * 1024 * 1024):
    if not stat.S_ISREG(path.stat().st_mode) or path.stat().st_size > limit:
        raise ReaderError("size")
    return path.read_text("utf-8-sig")


def ro(file):
    db = sqlite3.connect(file.resolve().as_uri() + "?mode=ro", uri=True, timeout=3)
    db.execute("PRAGMA query_only=on")
    db.execute("PRAGMA trusted_schema=off")
    db.execute("PRAGMA temp_store=memory")
    return closing(db)


def stamp(value):
    if value is None or isinstance(value, bool):
        raise ReaderError("time")
    if isinstance(value, (int, float)) or re.fullmatch(
        r"[0-9]{9,13}(\.[0-9]+)?", str(value)
    ):
        seconds = float(value)
        seconds /= 1000 if seconds >= 10**11 else 1
        dt = datetime.fromtimestamp(seconds, UTC)
    else:
        dt = datetime.fromisoformat(str(value)).astimezone(UTC)
    return dt.isoformat(timespec="milliseconds")


def row(key, when, title, body, mine=None, actor="", url="", private=False, **meta):
    return {
        "id": str(key),
        "updated": stamp(when),
        "title": str(title or "")[:500],
        "body": codex_reader.clean(str(body or ""))[:128000],
        "actor": str(actor or "")[:180],
        "url": str(url or "")[:4096],
        "mine": None if mine is None else bool(mine),
        "isPrivate": bool(private),
        "meta": meta,
    }


def from_item(item):
    return row(
        item.id,
        item.updated or item.meta.get("timestamp") or time.time(),
        item.title,
        item.body,
        item.meta.get(
            "sent", item.meta.get("mine", item.meta.get("from_matches_account"))
        ),
        item.actor,
        item.url,
        partial=item.meta.get("partial", False),
    )


def from_tuple(r):
    return row(r[0], r[1], r[3], r[4], r[2])


def browser(file, blocked):
    domains = [d.strip().lower() for d in blocked.split(",") if d.strip()]
    with ro(file) as db:
        firefox = db.execute(
            "SELECT count(1) FROM sqlite_master WHERE type='table' AND name='moz_places'"
        ).fetchone()[0]
        query = (
            "SELECT v.id,u.title,u.url,v.visit_date / 1000000.0 FROM moz_historyvisits v JOIN moz_places u ON u.id=v.place_id ORDER BY v.visit_date DESC"
            if firefox
            else "SELECT v.id,u.title,u.url,v.visit_time / 1000000.0-11644473600 FROM visits v JOIN urls u ON v.url=u.id ORDER BY v.visit_time DESC"
        )
        for key, title, uri, when in db.execute(query):
            try:
                parsed = urlsplit(uri)
                domain = parsed.hostname
            except ValueError:
                continue
            if (
                not domain
                or parsed.scheme not in ("http", "https")
                or parsed.username
                or parsed.password
            ):
                continue
            if any(domain == d or domain.endswith("." + d) for d in domains):
                continue
            url = parsed._replace(query="", fragment="").geturl()
            yield row(key, when, title or domain, url, True, url=url, domain=domain)


def codex(path):
    seen = set()
    for file in sorted(path.glob("thread_history*.sqlite"), reverse=True)[:1]:
        with ro(safe_path(str(file))) as db:
            q = "SELECT thread_id,rollout_ordinal,item_type,created_at_ms,item_json FROM thread_items WHERE item_type IN ('userMessage','agentMessage') ORDER BY created_at_ms DESC"
            for sid, n, kind, ts, raw in db.execute(q):
                item = json.loads(raw)
                item["type"] = kind
                pair = codex_reader.visible(item)
                if pair:
                    seen.add(sid)
                    yield row(
                        f"{sid}/{n}",
                        ts,
                        "Codex",
                        pair[1],
                        pair[0] == "user",
                        pair[0],
                        session=sid,
                    )
    logs = (
        [path / "sessions", path / "archived_sessions"]
        if (path / "sessions").is_dir()
        else [path]
    )
    for folder in logs:
        if not folder.is_dir():
            continue
        for file in files(folder, {".jsonl"}):
            if not file.name.startswith("rollout-"):
                continue
            pairs = []
            canonical = set()
            sid = file.stem[-36:]
            with file.open("rb") as fd:
                for n, line in enumerate(fd):
                    if not line.strip() or len(line) > 8 * 1024 * 1024:
                        continue
                    try:
                        item = json.loads(line)
                    except ValueError:
                        if not line.endswith(b"\n"):
                            break
                        raise ReaderError("format") from None
                    kind = item.get("type")
                    payload = item.get("payload") or {}
                    if kind == "session_meta":
                        if isinstance(payload.get("source"), dict) and payload[
                            "source"
                        ].get("subagent"):
                            break
                        sid = payload.get("id") or sid
                        if sid in seen:
                            break
                    if kind not in ("response_item", "event_msg"):
                        continue
                    pair = codex_reader.visible(payload)
                    if pair:
                        if kind == "response_item":
                            canonical.add(pair[0])
                        pairs.append(
                            (
                                kind,
                                n,
                                item.get("timestamp") or file.stat().st_mtime,
                                pair,
                            )
                        )
            for kind, n, ts, (role, text) in pairs:
                if kind == "response_item" or role not in canonical:
                    yield row(
                        f"{sid}/{n}",
                        ts,
                        "Codex",
                        text,
                        role == "user",
                        role,
                        session=sid,
                    )


def _sanitize_server_id(value, fallback):
    raw = str(value or "").strip()
    if raw and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}", raw):
        return raw
    cleaned = re.sub(r"[^A-Za-z0-9_.-]+", "-", raw).strip(".-")[:128]
    if cleaned and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}", cleaned):
        return cleaned
    return str(fallback)[:32]


def _resolve_remote_profile(cfg, hosts=None):
    merged = {}
    pool = []
    if isinstance(hosts, list):
        pool.extend(h for h in hosts if isinstance(h, dict))
    if isinstance(cfg.get("remoteHosts"), list):
        pool.extend(h for h in cfg["remoteHosts"] if isinstance(h, dict))
    if isinstance(cfg.get("profile"), dict):
        merged.update(cfg["profile"])
    ref_id = cfg.get("serverId") or cfg.get("server_id") or cfg.get("profileId")
    ref_host = cfg.get("host") or cfg.get("ssh_host")
    ref_user = cfg.get("user") or cfg.get("ssh_user")
    ref_port = cfg.get("port") or cfg.get("ssh_port")
    matched = None
    if pool:
        if ref_id:
            matched = next(
                (h for h in pool if h.get("id") == ref_id or h.get("serverId") == ref_id),
                None,
            )
        if not matched and ref_host:
            matched = next(
                (
                    h
                    for h in pool
                    if (h.get("host") or h.get("ssh_host")) == ref_host
                    and (not ref_user or (h.get("user") or h.get("ssh_user") or "") == ref_user)
                    and (
                        not ref_port
                        or not (h.get("port") or h.get("ssh_port"))
                        or int(h.get("port") or h.get("ssh_port")) == int(ref_port)
                    )
                ),
                None,
            ) or next(
                (h for h in pool if (h.get("host") or h.get("ssh_host")) == ref_host),
                None,
            )
    if matched:
        merged.update(matched)
    for k, v in cfg.items():
        if v not in (None, ""):
            merged[k] = v
    return merged


def _validate_codex_dir(value):
    if not isinstance(value, str):
        raise ReaderError("invalid_codex_dir")
    text = value.strip()
    if not text or any(ch in text for ch in ("\x00", "\r", "\n")):
        raise ReaderError("invalid_codex_dir")
    if text in ("$CODEX_HOME", "${CODEX_HOME}"):
        return text
    if not (text.startswith("/") or text.startswith("~/")) or ".." in Path(text).parts:
        raise ReaderError("invalid_codex_dir")
    return text


def remote_codex(cfg, *, probe=False, hosts=None, sync_state=None, cached=None):
    merged = _resolve_remote_profile(cfg, hosts)
    host = merged.get("host") or merged.get("ssh_host")
    if not host or not isinstance(host, str):
        raise ValueError("invalid_host")
    port = int(merged.get("port") or merged.get("ssh_port") or 22)
    user = merged.get("user") or merged.get("ssh_user") or None
    identity_file = merged.get("identityFile") or merged.get("identity_file") or None
    proxy_jump = merged.get("proxyJump") or merged.get("proxy_jump") or None
    if identity_file:
        identity_file = str(identity_file).strip()
        if any(ch in identity_file for ch in ("\x00", "\r", "\n")):
            raise ValueError("invalid_identity_file")
    codex_dir = _validate_codex_dir(
        merged.get("codexHome")
        or merged.get("codex_home")
        or merged.get("codex_dir")
        or merged.get("remote")
        or "~/.codex"
    )
    target = {
        "ssh_host": host,
        "ssh_port": port,
        "ssh_user": user,
        "identity_file": identity_file,
        "proxy_jump": proxy_jump,
    }
    args = ssh_command(target)
    binary = (
        Path(os.environ.get("SystemRoot", "C:/Windows")) / "System32/OpenSSH/ssh.exe"
    )
    args[0] = str(binary) if binary.is_file() else shutil.which("ssh")
    if not args[0]:
        raise ReaderError("ssh_missing")

    state = {}
    for candidate in (cfg.get("syncState"), cfg.get("sync_state"), sync_state):
        if isinstance(candidate, dict):
            state.update(candidate)
    prior_known = state.get("known") if isinstance(state.get("known"), dict) else {}
    prior_since_ms = state.get("since_ms")
    if prior_since_ms is None:
        prior_since_ms = cfg.get("since_ms", cfg.get("sinceMs"))
    prior_resolved_dir = (
        state.get("resolved_dir")
        or cfg.get("resolved_dir")
        or cfg.get("resolvedDir")
    )
    prior_binding = state.get("binding") or cfg.get("binding")

    action = "scan" if probe else "sync"
    request = {"action": action, "codex_dir": codex_dir}
    if isinstance(prior_resolved_dir, str) and prior_resolved_dir:
        request["resolved_dir"] = prior_resolved_dir
    if isinstance(prior_binding, str) and prior_binding:
        request["binding"] = prior_binding
    if not probe:
        if prior_known:
            request["known"] = prior_known
        if isinstance(prior_since_ms, (int, float)) and not isinstance(prior_since_ms, bool):
            request["since_ms"] = int(prior_since_ms)

    program = (
        Path(codex_reader.__file__).read_text("utf-8")
        + "\nrequest=json.loads("
        + repr(json.dumps(request))
        + ")\n"
        + """try:
    print(json.dumps(run(request)))
except Exception as exc:
    code=str(exc)
    print(json.dumps({"error":code if re.fullmatch("[a-z_]+",code) else "remote_reader_failed"}))
"""
    )
    try:
        result = subprocess.run(
            args,
            input=program.encode("utf-8"),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=300,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        raise ReaderError("ssh_offline") from None
    if result.returncode:
        stderr = result.stderr or b""
        if result.returncode == 255 and any(
            mark in stderr
            for mark in (
                b"REMOTE HOST IDENTIFICATION HAS CHANGED",
                b"Host key verification failed",
            )
        ):
            raise ReaderError("host_identity_changed")
        raise ReaderError(
            "ssh_offline" if result.returncode == 255 else "remote_reader_failed"
        )
    data = json.loads(result.stdout.decode("utf-8"))
    if "error" in data:
        raise ReaderError(data["error"])
    last_ok = datetime.now(UTC).isoformat(timespec="microseconds")
    server_id = _sanitize_server_id(
        merged.get("serverId") or merged.get("server_id") or host,
        data["binding"],
    )
    resolved_dir = data.get("resolved_dir") or codex_dir
    threads = [t for t in (data.get("threads") or []) if isinstance(t, dict) and isinstance(t.get("id"), str)]
    thread_map = {t["id"]: t for t in threads}
    messages = data.get("messages") or []
    checked = data.get("checked") if isinstance(data.get("checked"), dict) else {}

    emitted_keys = set()
    msg_hashes = {}
    for entry in messages:
        uid = entry.get("thread_id")
        ordinal = entry.get("ordinal")
        if uid is None or ordinal is None:
            continue
        emitted_keys.add(f"{uid}/{ordinal}")
        content_hash = entry.get("content_hash") or codex_reader.digest(
            json.dumps([entry.get("role"), entry.get("at_ms"), entry.get("text")], ensure_ascii=False)
        )
        msg_hashes.setdefault(uid, {})[str(ordinal)] = content_hash

    next_known = {}
    for uid, t in thread_map.items():
        prev_entry = prior_known.get(uid) if isinstance(prior_known.get(uid), dict) else {}
        prev_hashes = (
            dict(prev_entry.get("hashes"))
            if isinstance(prev_entry.get("hashes"), dict)
            else {}
        )
        if uid in checked and isinstance(checked[uid], list):
            valid_ordinals = {str(n) for n in checked[uid]}
            prev_hashes = {k: v for k, v in prev_hashes.items() if k in valid_ordinals}
        if uid in msg_hashes:
            prev_hashes.update(msg_hashes[uid])
        entry_state = {
            "updated": int(t.get("updated") or 0),
            "bytes": int(t.get("bytes") or 0),
            "hashes": prev_hashes,
        }
        if t.get("mtime_ns") is not None:
            entry_state["mtime_ns"] = int(t["mtime_ns"])
        elif prev_entry.get("mtime_ns") is not None and uid not in checked:
            entry_state["mtime_ns"] = int(prev_entry["mtime_ns"])
        next_known[uid] = entry_state

    prev_cursor_ms = int(state.get("cursor_ms") or 0)
    cursor_ms = max(
        [prev_cursor_ms]
        + [int(t.get("updated") or 0) for t in threads]
        + [int(m.get("at_ms") or 0) for m in messages if isinstance(m, dict)]
    )
    next_state = {
        "resolved_dir": resolved_dir,
        "binding": data["binding"],
        "cursor_ms": cursor_ms,
        "since_ms": max(0, cursor_ms - 120000) if cursor_ms > 0 else 0,
        "known": next_known,
    }

    extra_done = {
        "last_ok": last_ok,
        "resolved_dir": resolved_dir,
        "binding": data["binding"],
        "server_id": server_id,
        "threads": len(threads),
        "files": len(data.get("files") or []),
    }
    if not probe:
        extra_done["sync_state"] = next_state
    if probe:
        return data["binding"], iter(()), extra_done
    if data.get("unavailable") and not messages and not prior_known:
        raise ReaderError("partial")

    cached_keys = set(cached or ())

    def entries():
        if cached_keys:
            for uid, entry_state in next_known.items():
                updated = entry_state.get("updated") or 0
                for ord_key in (entry_state.get("hashes") or {}).keys():
                    ck = f"{uid}/{ord_key}"
                    if ck not in emitted_keys and ck in cached_keys:
                        yield CachedItem(ck, updated)
        for entry in messages:
            uid = entry["thread_id"]
            ck = f"{uid}/{entry['ordinal']}"
            yield row(
                ck,
                entry["at_ms"],
                "Codex · " + host,
                entry["text"],
                entry["role"] == "user",
                entry["role"],
                session=uid,
                serverId=server_id,
                cacheKey=ck,
            )
        for file in data.get("files") or []:
            remote_path = file["remote_path"]
            ref_id = file["ref_id"]
            uri = file.get("uri") or f"jarvis-remote://{server_id}/{ref_id}"
            mime = (
                file.get("mime")
                or mimetypes.guess_type(remote_path)[0]
                or "application/octet-stream"
            )
            size = file.get("bytes", 0)
            yield row(
                "file/" + ref_id,
                file["mtime_ms"],
                Path(remote_path).name,
                "",
                url=uri,
                uri=uri,
                refId=ref_id,
                serverId=server_id,
                remotePath=remote_path,
                path=remote_path,
                host=host,
                size=size,
                bytes=size,
                mime=mime,
                provider=file.get("provider", "codex"),
                threadId=file.get("thread_id"),
            )

    return data["binding"], entries(), extra_done


def agent_logs(kind, path):
    helper = leaf("local_agents", "sources")
    if kind == "claude":
        for file in files(path, {".jsonl"}):
            sid = file.stem
            if "subagents" in file.parts or sid.startswith("agent-"):
                continue
            for n, role, ts, text in helper.claude_messages(
                file, sid, -1, {"oversize": 0, "malformed": 0}
            ):
                yield row(
                    f"{sid}/{n}",
                    ts or file.stat().st_mtime,
                    "Claude Code",
                    text,
                    role == "user",
                    role,
                    session=sid,
                )
    elif kind == "orca":
        with ro(path) as db:
            for sid, uid, provider in db.execute(
                "SELECT session_id,adopted_native_id,json_extract(record_json,'$.provider') FROM agent_session_records"
            ):
                for n, role, ts, text in helper.orca_messages(
                    path, sid, provider, uid, -1
                ):
                    yield row(
                        f"{sid}/{n}",
                        ts or path.stat().st_mtime,
                        "Orca · " + str(provider),
                        text,
                        role == "user",
                        role,
                        session=sid,
                    )
    elif kind == "antigravity":
        with ro(path) as db:
            for uid, ts in db.execute(
                "SELECT conversation_id,last_modified_time FROM conversation_summaries"
            ):
                for pos, role, _, text in helper.ag_messages(path, uid, -1):
                    yield row(
                        f"{uid}/{pos}",
                        ts,
                        "Antigravity",
                        text,
                        role == "user",
                        role,
                        session=uid,
                        approximate=True,
                    )


def calendar(file, todos=False):
    # RFC 5545 date, local date-time, explicit UTC, and TZID identifiers.
    from zoneinfo import ZoneInfo

    fields = {}
    active = False
    nested = 0
    group = file.stem
    for line in re.sub(r"\r?\n[ \t]", "", read(file)).splitlines():
        if line == "BEGIN:VCALENDAR":
            group = file.stem
            continue
        if line.startswith("X-WR-CALNAME:") and not active:
            group = line.partition(":")[2].strip() or file.stem
            continue
        if line in ("BEGIN:VEVENT", "BEGIN:VTODO"):
            active = (line == "BEGIN:VTODO") == todos
            fields = {}
            nested = 0
            continue
        if not active:
            continue
        # Alarm descriptions and trigger times belong to a nested component.
        if line.startswith("BEGIN:"):
            nested += 1
            continue
        if nested:
            if line.startswith("END:"):
                nested -= 1
            continue
        if line in ("END:VEVENT", "END:VTODO"):
            active = False
            key = "DUE" if todos and "DUE" in fields else "DTSTART"
            key = next(
                (k for k in (key, "DTSTART", "CREATED", "DTSTAMP") if fields.get(k)),
                key,
            )
            when = fields.get(key)
            if not when or fields.get("STATUS") == "CANCELLED":
                continue
            ts = datetime.fromisoformat(when)
            if fields.get(key + "_zone") and not ts.tzinfo:
                ts = ts.replace(tzinfo=ZoneInfo(fields[key + "_zone"]))
            title = fields.get("SUMMARY", "")
            yield row(
                fingerprint(
                    group,
                    fields.get("UID") or fingerprint(title, when),
                    fields.get("RECURRENCE-ID"),
                )
                if fields.get("RECURRENCE-ID")
                else fields.get("UID") or fingerprint(group, title, when),
                ts.isoformat(),
                title,
                "\n".join(
                    [fields.get("LOCATION", ""), fields.get("DESCRIPTION", "")]
                ).strip(),
                private=fields.get("CLASS") in ("PRIVATE", "CONFIDENTIAL"),
                status=fields.get("STATUS", ""),
                recurrence=fields.get("RRULE"),
                calendar=group,
            )
            continue
        name, _, value = line.partition(":")
        key = name.partition(";")[0].upper()
        fields[key] = re.sub(
            r"\\([nN,;\\])", lambda m: "\n" if m[1] in ("N", "n") else m[1], value
        )
        for option in name.split(";")[1:]:
            if option.startswith("TZID="):
                fields[key + "_zone"] = option[5:].strip('"')


def whatsapp(file, owner, date_order):
    if file.suffix.lower() in (".json", ".jsonl", ".csv"):
        yield from (from_tuple(x) for x in extra.archive(file))
        return
    text = read(file)
    pattern = re.compile(
        r"(?m)^[\u200e\u200f]*\[?(\d{1,4}[/.-]\d{1,2}[/.-]\d{1,4}),?\s+(\d{1,2}:\d\d(?::\d\d)?)(?:\s*([aApP][mM]))?\]?(?: -)?\s+([^:\n]+):[ \t]+"
    )
    matches = list(pattern.finditer(text))
    if not matches:
        raise ReaderError("format")
    for i, m in enumerate(matches):
        bits = re.split(r"[/.-]", m[1])
        order = "YMD" if len(bits[0]) == 4 else date_order
        vals = dict(zip(order, map(int, bits)))
        hh, mm, *ss = map(int, m[2].split(":"))
        if m[3]:
            hh = hh % 12 + (12 if m[3].lower() == "pm" else 0)
        when = datetime(
            vals["Y"] if vals["Y"] >= 100 else vals["Y"] + 2000,
            vals["M"],
            vals["D"],
            hh,
            mm,
            ss[0] if ss else 0,
        )
        message = text[
            m.end() : matches[i + 1].start() if i + 1 < len(matches) else len(text)
        ].strip()
        actor = m[4].strip()
        yield row(
            i,
            when.isoformat(),
            file.stem,
            message,
            actor == owner if owner else None,
            actor,
        )


def x_archive(file):
    from jarvis_connectors.x import archive, engine

    def parse(data, kind):
        for entry in data:
            x = entry.get(kind) or entry
            post = kind == "tweet"
            body = x.get("full_text") or x.get("text") or x.get("fullText") or ""
            if post and body.startswith("RT @"):
                continue
            key = str(
                x.get("id_str") or x.get("id") or x.get("tweetId") or x.get("tweet_id")
            )
            if not engine.ID.fullmatch(key):
                continue
            action = (
                (
                    "reply"
                    if x.get("in_reply_to_status_id_str")
                    or x.get("in_reply_to_status_id")
                    else "post"
                )
                if post
                else kind
            )
            ts = engine.timestamp(x.get("created_at")) if post else None
            yield row(
                action + "/" + key,
                ts or file.stat().st_mtime,
                "X · " + action,
                engine.clean(body),
                True,
                action=action,
                approximate=not ts,
                partial=not post or bool(x.get("truncated")),
            )

    if file.suffix.lower() == ".zip":
        with archive.dataset(file) as (names, read_dataset):
            selected = [
                name
                for name in names
                if archive.ALLOWED.fullmatch(name)[1] != "account"
            ]
            if not selected:
                raise ReaderError("format")
            for name in sorted(selected):
                yield from parse(
                    read_dataset(name), archive.ALLOWED.fullmatch(name)[1].rstrip("s")
                )
    else:
        yield from parse(archive.decode(read(file).encode("utf-8")), "tweet")


def activity_export(file):
    text = read(file)
    if file.suffix.lower() == ".csv":
        events = csv.DictReader(io.StringIO(text))
    elif file.suffix.lower() == ".jsonl":
        events = [json.loads(x) for x in text.splitlines() if x.strip()]
    else:
        values = json.loads(text)
        events = (
            values
            if isinstance(values, list)
            else values.get("records") or values.get("events") or []
        )
    for n, x in enumerate(events):
        when = x.get("updated") or x.get("timestamp") or x.get("time") or x.get("at")
        title = x.get("title") or x.get("app") or x.get("summary") or x.get("name")
        if not when or not title:
            raise ReaderError("format")
        mine = x.get("mine")
        yield row(
            x.get("id") or n,
            when,
            title,
            x.get("body") or x.get("text") or "",
            mine if type(mine) is bool else None,
            x.get("actor", ""),
            private=x.get("isPrivate") is True,
        )


def github_entry(module, api, account, repo, kind, item, parent=None, title=None):
    if kind == "releases" and (item.get("isDraft") or not item.get("publishedAt")):
        return
    if kind == "review" and not item.get("submittedAt"):
        return
    key = item.get("id") or item["oid"]
    title = item.get("title") or item.get("name") or title or repo["nameWithOwner"]
    uid = repo["id"] + "/" + key

    def event(label, ts, author, text="", suffix=""):
        who = (author or {}).get("user") or author or {}
        result = row(
            uid + suffix,
            ts,
            repo["nameWithOwner"] + " · " + label + " · " + title,
            text,
            who["id"] == account if who.get("id") else None,
            who.get("login"),
            item.get("url"),
            private=repo["isPrivate"],
            kind=label,
            parent=parent,
        )
        result["at"] = result["updated"]
        if item.get("updatedAt") and not suffix:
            result["updated"] = stamp(item["updatedAt"])
        return result

    if kind != "threads":
        ts = (
            item.get("committedDate")
            or item.get("submittedAt")
            or item.get("publishedAt")
            or item.get("createdAt")
            or item.get("updatedAt")
        )
        yield event(
            kind,
            ts,
            item.get("author"),
            item.get("message")
            or item.get("bodyText")
            or item.get("description")
            or "",
        )
        if item.get("mergedAt"):
            yield event(
                "merge", item["mergedAt"], item.get("mergedBy"), suffix=":merge"
            )
        elif item.get("closedAt"):
            yield event("closed", item["closedAt"], None, suffix=":closed")
    for child in module.CHILDREN.get(kind, []):
        nested = item[module.CONNECTIONS[child][1]]
        for sub in api.nodes(child, key, first=nested):
            yield from github_entry(
                module,
                api,
                account,
                repo,
                child,
                sub,
                parent if kind == "threads" else key,
                title,
            )


def feishu_body(data):
    def plain(obj):
        if isinstance(obj, str):
            return obj
        if isinstance(obj, list):
            return "".join(map(plain, obj))
        if not isinstance(obj, dict):
            return ""
        if obj.get("tag") == "at":
            return "@" + str(obj.get("user_name") or obj.get("user_id") or "")
        if obj.get("tag") in ("img", "media", "emotion"):
            return "[" + obj["tag"] + "]"
        if "text" in obj:
            return plain(obj["text"]) + (
                " " + str(obj["href"]) if obj.get("href") else ""
            )
        if isinstance(obj.get("content"), list):
            return "\n".join(
                filter(
                    None,
                    [plain(obj.get("title"))]
                    + [plain(line) for line in obj["content"]],
                )
            )
        return str(obj.get("file_name") or obj.get("title") or obj.get("summary") or "")

    content = (data.get("body") or {}).get("content", "")
    try:
        content = json.loads(content)
    except (ValueError, TypeError):
        pass
    text = plain(content) or "[" + data.get("msg_type", "message") + "]"
    for mention in sorted(
        data.get("mentions") or [], key=lambda m: -len(m.get("key", ""))
    ):
        if mention.get("key") and mention.get("name"):
            text = text.replace(mention["key"], "@" + mention["name"])
    return text


def pages(transport, endpoint, **params):
    seen = set()
    while True:
        data = transport.get(endpoint, **params)
        yield from data.get("items") or []
        if not data.get("has_more"):
            break
        token = data.get("page_token")
        if not token or token in seen:
            raise ReaderError("pagination")
        seen.add(token)
        params["page_token"] = token


def zoom_text(text):
    text = re.sub(r"(?i)(?:https?://|zoommtg://)\S+", "[链接]", str(text or ""))
    text = re.sub(
        r"(?i)(?:pwd|password|passcode|密码|口令|验证码)\s*[:：=]?\s*\S+",
        "[已遮盖]",
        text,
    )
    return re.sub(r"(?<!\d)(?:\d[ -]?){9,11}(?!\d)", "[号码]", text).strip()


def zoom_cloud(client, who, chat):
    from datetime import timedelta

    def query(endpoint, field, **params):
        params["page_size"] = 50
        seen = set()
        for _ in range(100):
            page = client.request(endpoint, params=params)
            yield from page[field]
            token = page.get("next_page_token")
            if not token:
                return
            if token in seen:
                raise ReaderError("pagination")
            seen.add(token)
            params["next_page_token"] = token
        raise ReaderError("pagination")

    now = datetime.now(UTC)
    for mode, days in [("upcoming_meetings", 30), ("previous_meetings", -30)]:
        start, end = sorted(
            [now.date().isoformat(), (now + timedelta(days=days)).date().isoformat()]
        )
        for meeting in query(
            "/users/me/meetings", "meetings", type=mode, **{"from": start, "to": end}
        ):
            when = meeting.get("start_time")
            if not when:
                continue
            yield row(
                fingerprint(meeting["id"], when),
                when,
                zoom_text(meeting.get("topic")),
                "",
                attendance_verified=False,
                duration=meeting.get("duration"),
            )
    if not chat:
        return
    span = {
        "from": (now - timedelta(days=30)).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "to": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    for session in query("/chat/users/me/sessions", "sessions", **span):
        group = session["type"] == "groupchat"
        peer = (
            session.get("channel_id")
            if group
            else session.get("peer_contact_user_id")
            or session.get("peer_contact_member_id")
            or session.get("peer_contact_email")
        )
        if not peer:
            raise ReaderError("partial")
        params = {**span, ("to_channel" if group else "to_contact"): peer}
        for msg in query("/chat/users/me/messages", "messages", **params):
            if (
                msg.get("is_deleted")
                or msg.get("status") == "Deleted"
                or msg.get("type") in ("deleted", "delete")
            ):
                continue
            actor = msg.get("sender_id")
            yield row(
                fingerprint(peer, msg["id"]),
                msg["date_time"],
                zoom_text(session.get("name")),
                zoom_text(msg.get("message")),
                actor == who["id"] if actor else None,
            )


class CachedItem:
    """Opaque reference to an approved row. Its body never enters this reader."""

    def __init__(self, key, updated):
        self.key = key
        self.updated = updated
        self.meta = {}


class Previous:
    def __init__(self, identity, versions):
        self.identity = identity
        self.versions = versions

    def key(self, uid):
        return fingerprint(self.identity, uid)

    def __contains__(self, uid):
        return self.key(uid) in self.versions

    def __getitem__(self, uid):
        key = self.key(uid)
        return CachedItem(key, self.versions[key])

    def get(self, uid):
        try:
            return self[uid]
        except KeyError:
            return None


def cloud_items(kind, cfg, secrets, auth, versions=None):
    if kind == "github":
        module = leaf("github", "api")
        api = module.API(
            module.UserTokenHTTP(lambda: secrets["token"])
            if secrets.get("token")
            else module.OfficialCLI()
        )
        actor, repos = api.discover()
        selected = {x.strip().casefold() for x in cfg["scope"].split(",") if x.strip()}
        choices = [
            r
            for r in repos.values()
            if r["nameWithOwner"].casefold() in selected or "*" in selected
        ]
        if not choices or ("*" not in selected and len(choices) != len(selected)):
            raise ReaderError("scope")

        def activity():
            for repo in choices:
                for resource in ("commits", "issues", "prs", "releases", "discussions"):
                    ref = repo.get("defaultBranchRef") or {}
                    oid = (ref.get("target") or {}).get("oid")
                    if (resource == "commits" and not oid) or (
                        resource == "discussions"
                        and not repo.get("hasDiscussionsEnabled")
                    ):
                        continue
                    for item in api.nodes(
                        resource, repo["id"], oid=oid if resource == "commits" else None
                    ):
                        yield from github_entry(
                            module, api, actor["id"], repo, resource, item
                        )

        return actor["id"], actor["login"], activity()
    if kind == "feishu":
        module = leaf("feishu", "transport")
        token = oauth_access(kind, cfg, secrets, auth, module.SCOPES)
        transport = module.UserTokenHTTP(cfg["appId"], lambda: token)
        app, me, name = transport.identity()

        def activity():
            requested = dict.fromkeys(x.strip() for x in cfg["scope"].split(","))
            wildcard = "*" in requested
            rooms = {} if wildcard else dict(requested)
            # Same chat metadata endpoint and read scope used by the picker.
            # An explicit selection still syncs if only message access works.
            remaining = set(requested)
            try:
                for chat in pages(
                    transport,
                    "chats",
                    page_size=100,
                    user_id_type="open_id",
                    types="group,p2p",
                ):
                    room = chat.get("chat_id") if isinstance(chat, dict) else None
                    if not isinstance(room, str) or not room:
                        if wildcard:
                            raise ReaderError("format")
                        continue
                    if not wildcard and room not in requested:
                        continue
                    if (
                        chat.get("chat_mode") != "bot"
                        and chat.get("p2p_target_type") != "bot"
                    ):
                        rooms[room] = chat
                    remaining.discard(room)
                    if not wildcard and not remaining:
                        break
            except (module.Problem, ReaderError, ValueError, OSError):
                if wildcard:
                    raise
                rooms = dict(requested)
            for room, chat in rooms.items():
                if not re.fullmatch(r"[\w-]{2,160}", room):
                    raise ReaderError("scope")
                chat = chat or {}
                name_hint = chat.get("name")
                room_name = (
                    name_hint.strip() if isinstance(name_hint, str) else None
                ) or room
                direct = {}
                if (
                    chat.get("chat_mode") == "p2p"
                    and chat.get("chat_status", "normal") == "normal"
                    and room_name != room
                ):
                    direct = {
                        "chat_mode": "p2p",
                        "chat_key": fingerprint("feishu", room),
                    }
                for m in pages(
                    transport,
                    "messages",
                    container_id_type="chat",
                    container_id=room,
                    page_size=50,
                    sort_type="ByCreateTimeDesc",
                ):
                    if m.get("deleted") or m.get("msg_type") == "system":
                        continue
                    actor = m.get("sender", {}).get("id", "")
                    record = row(
                        m["message_id"],
                        m["create_time"],
                        room_name,
                        feishu_body(m),
                        actor == me if actor else None,
                        actor,
                        parent=m.get("parent_id"),
                        thread=m.get("thread_id"),
                        type=m.get("msg_type"),
                        **direct,
                    )
                    if m.get("update_time"):
                        record["at"] = record["updated"]
                        record["updated"] = stamp(m["update_time"])
                    yield record

        return app + "/" + me, name, activity()
    if kind == "zoom":
        client = Http("https://api.zoom.us/v2", oauth_access(kind, cfg, secrets, auth))
        who = client.request("/users/me")
        return (
            who["id"],
            who.get("display_name", ""),
            zoom_cloud(client, who, cfg.get("scope") == "chat"),
        )
    if kind == "notion":
        source = notion.Notion(secrets["token"])
    elif kind == "imap":
        source = mail.Imap(
            cfg["host"],
            cfg["user"],
            secrets["password"],
            int(cfg.get("port") or 993),
            cfg.get("folder") or "INBOX",
        )
    elif kind == "gmail" and cfg.get("auth") != "oauth":
        source = gmail.GmailImap(cfg["user"], secrets["password"])
    elif kind in extra.CLOUD or kind == "gmail":
        provider = "google-workspace" if kind == "gmail" else kind
        scope = "gmail" if kind == "gmail" else cfg.get("scope", "")
        credential = secrets.get("token") or ""
        if cfg.get("auth") == "oauth" and not credential:
            authdata = extra.oauth_login(
                provider,
                {
                    "scope": scope,
                    "client_id": cfg.get("appId"),
                    "client_json": cfg.get("clientFile"),
                    "client_secret": secrets.get("clientSecret"),
                    "tenant": cfg.get("tenant"),
                },
                open_browser=auth,
            )
            credential = authdata["secret"]
            secrets["token"] = credential
        if kind != "gmail":
            rows, renewed = extra.collect(provider, credential, scope)
            if renewed:
                secrets["token"] = renewed
            return fingerprint(provider, scope), provider, map(from_tuple, rows)
        access, renewed = extra.renew(provider, credential, extra.fetch)
        if renewed:
            secrets["token"] = renewed
        source = gmail.Gmail(access)
    else:
        raise ReaderError("source")
    who = source.identity()
    previous = Previous(who, versions or {})

    def events():
        for item in source.items(int(cfg.get("limit") or 1000), previous):
            if isinstance(item, CachedItem):
                yield item
                continue
            record = from_item(item)
            if not item.meta.get("partial") and len(item.updated or "") <= 64:
                record["meta"].update(
                    cacheKey=previous.key(item.id), cacheVersion=item.updated or ""
                )
            yield record

    return who, who, events()


def path_items(kind, path, cfg, session=None):
    if kind == "eml":
        yield from map(
            from_item, mail.Eml(path).items(int(cfg.get("limit") or 50000), {})
        )
    elif kind == "browser":
        yield from browser(path, cfg.get("excluded", ""))
    elif kind == "codex":
        yield from codex(path)
    elif kind in ("claude", "antigravity", "orca"):
        yield from agent_logs(kind, path)
    elif kind in ("messages", "wechat-export"):
        yield from map(from_tuple, extra.archive(path))
    elif kind == "whatsapp":
        yield from whatsapp(path, cfg.get("user"), cfg.get("dateOrder") or "DMY")
    elif kind in ("calendar", "apple-reminders"):
        yield from calendar(path, kind == "apple-reminders")
    elif kind == "apple-notes":
        for f in files(path, {".md", ".txt", ".html", ".htm"}):
            text = read(f)
            if f.suffix.lower().startswith(".ht"):
                parser = extra.Plain()
                parser.feed(text)
                text = "".join(parser.parts)
            yield row(str(f), f.stat().st_mtime, f.stem, text, private=True)
    elif kind == "tencent-meeting" and path.suffix.lower() == ".xlsx":
        yield from map(from_item, Reports([path], cfg.get("user", "")).items(5000, {}))
    elif kind == "x":
        allowed = set(cfg.get("scope", "post,reply,like,bookmark").split(","))
        if not allowed or not allowed.issubset({"post", "reply", "like", "bookmark"}):
            raise ReaderError("scope")
        yield from (
            entry for entry in x_archive(path) if entry["meta"]["action"] in allowed
        )
    elif kind in ("zoom", "tencent-meeting", "just-press-record"):
        if path.suffix.lower() in {".csv", ".json", ".jsonl"}:
            yield from activity_export(path)
        else:
            for f in files(
                path,
                {
                    ".vtt",
                    ".srt",
                    ".txt",
                    ".m4a",
                    ".mp3",
                    ".wav",
                    ".mp4",
                    ".aac",
                    ".flac",
                    ".ogg",
                    ".webm",
                    ".wma",
                    ".mov",
                },
            ):
                if f.suffix.lower() in {".txt", ".vtt", ".srt"}:
                    yield row(
                        str(f),
                        f.stat().st_mtime,
                        f.stem,
                        read(f),
                        private=kind == "just-press-record",
                    )
                elif kind == "just-press-record":
                    from transcribe import segments

                    key = fingerprint(str(f), f.stat().st_size, f.stat().st_mtime_ns)
                    if key in session["cached"]:
                        session["emit"]({"reuse": key})
                        continue
                    for idx, body in segments(
                        f, cfg, leaf("just_press_record", "listener"), session
                    ):
                        yield row(
                            f"{f}#{idx}",
                            f.stat().st_mtime,
                            f.stem,
                            body,
                            private=True,
                            offset=idx,
                            audioKey=key,
                        )
                else:
                    yield row(str(f), f.stat().st_mtime, f.name, "", recording=True)
    elif kind == "usage":
        yield from activity_export(path)
    else:
        raise ReaderError("source")


def _wecom_search_dirs():
    home = os.environ.get("USERPROFILE") or os.environ.get("HOME") or str(Path.home())
    raw = [
        *(
            p.strip().strip('"')
            for p in (os.environ.get("PATH") or os.environ.get("Path") or "").split(
                os.pathsep
            )
            if p.strip()
        ),
        os.path.join(os.environ["APPDATA"], "npm") if os.environ.get("APPDATA") else "",
        os.path.join(os.environ["LOCALAPPDATA"], "pnpm")
        if os.environ.get("LOCALAPPDATA")
        else "",
        os.path.join(home, ".local", "bin"),
        os.path.join(home, ".volta", "bin"),
        os.path.join(home, ".bun", "bin"),
        os.path.join(os.environ["ProgramFiles"], "nodejs")
        if os.environ.get("ProgramFiles")
        else "",
    ]
    seen = set()
    dirs = []
    for entry in raw:
        if entry and os.path.isabs(entry) and entry not in seen:
            seen.add(entry)
            dirs.append(Path(entry))
    return dirs


def _find_node_binary(extra_dirs=()):
    names = ("node.exe", "node") if os.name == "nt" else ("node", "node.exe")
    for directory in [*extra_dirs, *_wecom_search_dirs()]:
        for name in names:
            candidate = directory / name
            if (
                candidate.is_file()
                and candidate.suffix.lower() not in (".cmd", ".bat", ".ps1")
                and (os.name == "nt" or os.access(candidate, os.X_OK))
            ):
                return str(candidate)
    for name in names:
        found = shutil.which(name)
        if found and Path(found).suffix.lower() not in (".cmd", ".bat", ".ps1"):
            return found
    return None


def _resolve_npm_wecom_entry(base_dir, cli_name="wecom-cli"):
    nm = Path(base_dir) / "node_modules"
    if not nm.is_dir():
        return None
    candidates = [
        nm / "wecom-cli",
        nm / "@wecom" / "wecom-cli",
        nm / "@wecom" / "cli",
        nm / "@tencent" / "wecom-cli",
    ]
    seen = {p for p in candidates}
    try:
        for entry in nm.iterdir():
            if entry.name.startswith("@") and entry.is_dir():
                for scoped in entry.iterdir():
                    if scoped not in seen and "wecom" in scoped.name.lower():
                        seen.add(scoped)
                        candidates.append(scoped)
            elif entry not in seen and "wecom" in entry.name.lower():
                seen.add(entry)
                candidates.append(entry)
    except OSError:
        pass
    for pkg_root in candidates:
        pkg_json = pkg_root / "package.json"
        if not pkg_json.is_file():
            continue
        try:
            meta = json.loads(pkg_json.read_text("utf-8"))
        except (OSError, ValueError):
            continue
        bin_field = meta.get("bin")
        rel = (
            bin_field
            if isinstance(bin_field, str)
            else bin_field.get(cli_name)
            if isinstance(bin_field, dict)
            else None
        )
        if not isinstance(rel, str) or not rel.strip():
            continue
        try:
            resolved_root = pkg_root.resolve()
            script = (resolved_root / rel.replace("\\", "/")).resolve()
            script.relative_to(resolved_root)
        except (OSError, ValueError):
            continue
        if not script.is_file():
            continue
        suffix = script.suffix.lower()
        if suffix == ".exe":
            return [str(script)]
        if suffix in (".js", ".mjs", ".cjs"):
            node = _find_node_binary([Path(base_dir)])
            if node:
                return [node, str(script)]
    return None


def _resolve_wecom_shim(shim_path):
    path = Path(shim_path)
    base_dir = path.parent
    try:
        st = path.stat()
        if not stat.S_ISREG(st.st_mode) or st.st_size > 65536:
            return None
        text = path.read_text("utf-8", errors="replace")
    except OSError:
        return None
    patterns = [
        r'"(?:%~?dp0|\$basedir)[\\/]+([^"\r\n]+\.(?:[cm]?js|exe))"',
        r'(?:%~?dp0|\$basedir)[\\/]+([^\s"\'\r\n]+\.(?:[cm]?js|exe))',
    ]
    for pattern in patterns:
        for match in re.finditer(pattern, text, flags=re.IGNORECASE):
            raw_rel = match.group(1).replace("\\", "/").lstrip("/")
            if "\x00" in raw_rel:
                continue
            target = (base_dir / raw_rel).resolve()
            if not target.is_file():
                continue
            suffix = target.suffix.lower()
            if suffix == ".exe":
                return [str(target)]
            if suffix in (".js", ".mjs", ".cjs"):
                node = _find_node_binary([base_dir])
                if node:
                    return [node, str(target)]
    return _resolve_npm_wecom_entry(base_dir)


def _resolve_wecom_command():
    exe = shutil.which("wecom-cli.exe")
    if exe and Path(exe).suffix.lower() == ".exe" and Path(exe).is_file():
        return [exe]
    found = shutil.which("wecom-cli")
    if found:
        p = Path(found)
        suffix = p.suffix.lower()
        if suffix == ".exe" and p.is_file():
            return [str(p)]
        if suffix in (".cmd", ".bat"):
            cmd = _resolve_wecom_shim(p)
            if cmd:
                return cmd
        elif suffix == ".ps1":
            sibling_cmd = p.with_suffix(".cmd")
            cmd = (
                _resolve_wecom_shim(sibling_cmd)
                if sibling_cmd.is_file()
                else _resolve_npm_wecom_entry(p.parent)
            )
            if cmd:
                return cmd
        elif p.is_file():
            try:
                head = p.read_bytes()[:2]
            except OSError:
                head = b""
            if os.name == "nt" and head == b"#!":
                cmd = _resolve_wecom_shim(p)
                if cmd:
                    return cmd
                sibling_cmd = p.with_suffix(".cmd")
                if sibling_cmd.is_file():
                    cmd = _resolve_wecom_shim(sibling_cmd)
                    if cmd:
                        return cmd
            elif os.name != "nt" and os.access(p, os.X_OK):
                return [str(p)]
    for directory in _wecom_search_dirs():
        exe_candidate = directory / "wecom-cli.exe"
        if exe_candidate.is_file():
            return [str(exe_candidate)]
        for ext in (".cmd", ".bat"):
            shim_candidate = directory / ("wecom-cli" + ext)
            if shim_candidate.is_file():
                cmd = _resolve_wecom_shim(shim_candidate)
                if cmd:
                    return cmd
        npm_cmd = _resolve_npm_wecom_entry(directory)
        if npm_cmd:
            return npm_cmd
    raise ReaderError("wecom_missing")


def _classify_wecom_error(stderr_text, stdout_text=""):
    combined = f"{stderr_text}\n{stdout_text}".lower()
    if any(
        tok in combined
        for tok in (
            "rate limit",
            "ratelimit",
            "too many requests",
            "429",
            "freq",
            "throttl",
        )
    ):
        return "rate"
    if any(
        tok in combined
        for tok in (
            "scope",
            "permission",
            "forbidden",
            "access denied",
            "not permitted",
            "403",
        )
    ):
        return "wecom_scope"
    if any(
        tok in combined
        for tok in (
            "network",
            "timeout",
            "timed out",
            "econn",
            "enotfound",
            "dns",
            "connection refused",
            "connection reset",
            "unreachable",
            "tls",
            "ssl",
            "socket",
            "proxy",
        )
    ):
        return "network"
    return "wecom_auth"


def wecom(cfg):
    base_cmd = _resolve_wecom_command()

    class Client:
        def call(self, method, payload=None):
            if method not in (WECOM_AUTH, WECOM_ME, *WECOM_METHODS.values()):
                raise ReaderError("scope")
            command = [*base_cmd, *method]
            raw = None
            if payload:
                raw = json.dumps(payload, ensure_ascii=False)
                command.extend(["--json", raw])
            try:
                p = subprocess.run(
                    command, capture_output=True, timeout=45, check=False, shell=False
                )
            except subprocess.TimeoutExpired:
                raise ReaderError("network") from None
            except OSError:
                raise ReaderError("wecom_missing") from None
            stdout_text = (p.stdout or b"").decode("utf-8", errors="replace")
            stderr_text = (p.stderr or b"").decode("utf-8", errors="replace")
            if p.returncode:
                raise ReaderError(_classify_wecom_error(stderr_text, stdout_text))
            if method == WECOM_AUTH:
                authorized = re.search(r"(?m)^Status:\s*authorized\s*$", stdout_text)
                match = re.search(r"(?m)^Bot ID:\s*([^\s]{1,256})\s*$", stdout_text)
                if not authorized or not match:
                    raise ReaderError("wecom_auth")
                return wecom_digest(match[1])
            try:
                data = json.loads(stdout_text)
            except ValueError:
                raise ReaderError("format") from None
            if not isinstance(data, dict):
                raise ReaderError("format")
            for key in ("tool_result", "result", "data"):
                if data.get("error") or data.get("errcode"):
                    err_text = json.dumps(data, ensure_ascii=False)
                    classified = _classify_wecom_error(err_text)
                    raise ReaderError("wecom_scope" if classified == "wecom_auth" else classified)
                if isinstance(data.get(key), dict):
                    data = data[key]
            if data.get("error") or data.get("errcode"):
                err_text = json.dumps(data, ensure_ascii=False)
                classified = _classify_wecom_error(err_text)
                raise ReaderError("wecom_scope" if classified == "wecom_auth" else classified)
            return data

    rows, who = wecom_collect(Client(), cfg.get("scope") or "todo,calendar,meeting")
    return who, map(from_tuple, rows)


def inventory(kind, cfg, secrets, auth):
    """Read only names and immutable selection IDs after a user action."""
    if kind == "github":
        module = leaf("github", "api")
        api = module.API(
            module.UserTokenHTTP(lambda: secrets["token"])
            if secrets.get("token")
            else module.OfficialCLI()
        )
        actor, repos = api.discover()
        return (
            actor["id"],
            actor["login"],
            (
                {
                    "id": repo["nameWithOwner"],
                    "title": repo["nameWithOwner"],
                    "private": bool(repo.get("isPrivate")),
                }
                for repo in repos.values()
            ),
        )
    if kind == "feishu":
        module = leaf("feishu", "transport")
        token = oauth_access(kind, cfg, secrets, auth, module.SCOPES)
        transport = module.UserTokenHTTP(cfg["appId"], lambda: token)
        app, me, name = transport.identity()
        return (
            app + "/" + me,
            name,
            (
                {"id": chat["chat_id"], "title": chat.get("name") or chat["chat_id"]}
                for chat in pages(
                    transport, "chats", page_size=100, user_id_type="open_id"
                )
                if chat.get("chat_mode") != "bot"
            ),
        )
    raise ReaderError("source")


LOCAL_GROUPS = {"messages", "wechat-export", "whatsapp", "calendar", "apple-reminders"}


def scoped_local(kind, rows, scope, inventory_only):
    """Only scope names leave this process during local inventory."""
    if scope == "*" and not inventory_only:
        yield from rows
        return
    selected = set(scope.split(","))
    if not inventory_only and (not selected or "" in selected):
        raise ReaderError("scope")
    names = {}
    for item in rows:
        name = item["meta"].get("calendar") or item["title"]
        key = names.get(name)
        if not key:
            key = fingerprint(kind, name)[:32]
            names[name] = key
            if inventory_only:
                yield {"id": key, "title": name}
        if not inventory_only and key in selected:
            yield item
    if not inventory_only and selected.difference(names.values()):
        raise ReaderError("missing_scope")


def execute(req, emit):
    kind, cfg, secrets = req["source"], req["config"], req.get("secrets", {})
    identity = kind
    label = ""
    extra_done = {}
    if kind in (*extra.CLOUD, "github", "gmail", "notion", "feishu", "imap") or (
        kind == "zoom" and cfg.get("auth") == "oauth"
    ):

        def auth(uri):
            emit({"oauth": uri})
            return True

        if req.get("inventory"):
            identity, label, rows = inventory(kind, cfg, secrets, auth)
        else:
            identity, label, rows = cloud_items(
                kind, cfg, secrets, auth, req.get("versions")
            )
    elif kind == "codex-remote":
        identity, rows, extra_done = remote_codex(
            cfg,
            probe=req.get("probe") is True,
            hosts=req.get("hosts"),
            sync_state=req.get("sync_state"),
            cached=req.get("cached"),
        )
    elif kind == "apple-weather":
        rows = map(from_tuple, extra.weather_city(cfg["city"]))
    elif kind == "wecom":
        identity, rows = wecom(cfg)
    else:
        path = safe_path(cfg.get("path"), Path(cfg.get("path") or "").is_dir())
        identity = str(path)

        def invoke(name, args):
            emit({"tool": name, "args": args})
            raw = sys.stdin.buffer.readline(1048577)
            if not raw or len(raw) > 1048576:
                raise ReaderError("memory_unavailable")
            return json.loads(raw)

        session = {
            "tools": req.get("tools", []),
            "emit": emit,
            "invoke": invoke,
            "cached": set(req.get("cached", [])),
        }
        rows = path_items(kind, path, cfg, session)
        if kind in LOCAL_GROUPS:
            rows = scoped_local(
                kind, rows, cfg.get("scope", "*"), req.get("inventory", False)
            )
            if req.get("inventory"):
                label = path.name
    count = 0
    for record in rows:
        if isinstance(record, CachedItem):
            emit({"reuse": record.key})
            continue
        emit({"record": record})
        count += 1
        if cfg.get("limit") and count >= int(cfg["limit"]):
            break
    emit(
        {
            "done": True,
            "count": count,
            "identity": fingerprint(kind, identity),
            "label": label,
            "renewed": secrets.get("token"),
            **extra_done,
        }
    )


def main():
    def send(obj):
        sys.stdout.buffer.write(
            json.dumps(obj, ensure_ascii=False, allow_nan=False).encode("utf-8") + b"\n"
        )
        sys.stdout.buffer.flush()

    try:
        execute(json.loads(sys.stdin.buffer.readline(1048577)), send)
    except Exception as err:  # noqa: BLE001 - boundary redacts all provider errors
        code = str(err)
        if not re.fullmatch(r"[a-z][a-z_0-9]{1,48}", code):
            code = (
                "permission"
                if isinstance(err, PermissionError)
                else "format"
                if isinstance(err, (ValueError, KeyError, TypeError))
                else "network"
                if isinstance(err, OSError)
                else "sync_failed"
            )
        send({"error": code})
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
