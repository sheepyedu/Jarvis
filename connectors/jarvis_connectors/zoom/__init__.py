"""Read-only Zoom sources. No conference links, participant lists or raw recordings."""

import json
import re
from datetime import UTC, datetime, timedelta
from pathlib import Path

from ..core import Http, Item, Store, digest, utc
from ..mac import bounds, local
from .oauth import CHAT


def clean(s):
    s = re.sub(r"(?i)(?:https?://|zoommtg://)\S+", "[链接]", str(s or ""))
    s = re.sub(
        r"(?i)(?:pwd|password|passcode|密码|口令|验证码)\s*[:：=]?\s*\S+", "[已遮盖]", s
    )
    return re.sub(r"(?<!\d)(?:\d[ -]?){9,11}(?!\d)", "[号码]", s).strip()


def stamp(value):
    d = datetime.fromisoformat(value)
    if d.tzinfo is None:
        raise RuntimeError("zoom_unknown_timezone")
    return utc(d.timestamp())


class Zoom(Http):
    def __init__(self, creds, days=30, chat=False):
        super().__init__("https://api.zoom.us/v2", creds["access"])
        self.scopes = set(creds["scopes"])
        self.days = days
        self.chat = chat
        self.user = None
        self.email = ""
        self.counts = {}

    def identity(self):
        if not self.user:
            profile = self.request("/users/me")
            self.user = profile["id"]
            self.email = (profile.get("email") or "").casefold()
        if not self.user:
            raise RuntimeError("zoom_missing_user")
        return self.user

    def pages(self, path, field, **params):
        seen = set()
        params["page_size"] = 50
        for _ in range(100):
            result = self.request(path, params=params)
            if not isinstance(result.get(field), list):
                raise TypeError("zoom_invalid_page")
            yield from result[field]
            token = result.get("next_page_token")
            if not token:
                return
            if token in seen:
                raise RuntimeError("invalid_cursor")
            seen.add(token)
            params["next_page_token"] = token
        raise RuntimeError("zoom_page_limit")

    def meetings(self, now):
        for kind in ("upcoming_meetings", "previous_meetings"):
            edge = now + timedelta(
                days=self.days if kind == "upcoming_meetings" else -self.days
            )
            dates = sorted((now.date().isoformat(), edge.date().isoformat()))
            self.counts[kind] = 0
            for m in self.pages(
                "/users/me/meetings",
                "meetings",
                type=kind,
                **{"from": dates[0], "to": dates[1]},
            ):
                start = m.get("start_time")
                key = digest(f"{m['id']}|{start or m.get('uuid', '')}")
                self.counts[kind] += 1
                yield Item(
                    "meeting-" + key,
                    stamp(start) if start else "",
                    clean(m.get("topic")),
                    "",
                    meta={
                        "kind": "host_schedule",
                        "bucket": kind,
                        "duration_minutes": m.get("duration"),
                        "timezone": m.get("timezone"),
                        "meeting_type": m.get("type"),
                        "attendance_verified": False,
                        "partial": not start,
                    },
                )

    def messages(self, now):
        if not CHAT <= self.scopes:
            raise RuntimeError("zoom_chat_scope")
        params = {
            "from": (now - timedelta(days=self.days)).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "to": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        }
        self.counts.update(sessions=0, messages=0)
        for s in self.pages("/chat/users/me/sessions", "sessions", **params):
            if s["type"] == "groupchat":
                peer, field = s.get("channel_id"), "to_channel"
            else:
                peer, field = (
                    s.get("peer_contact_user_id")
                    or s.get("peer_contact_member_id")
                    or s.get("peer_contact_email"),
                    "to_contact",
                )
            if not peer:
                raise RuntimeError("zoom_incomplete_session")
            self.counts["sessions"] += 1
            for m in self.pages(
                "/chat/users/me/messages", "messages", **params, **{field: peer}
            ):
                if (
                    m.get("is_deleted")
                    or m.get("status") == "Deleted"
                    or m.get("type") in ("deleted", "delete")
                ):
                    continue
                mid = m["id"]
                email = (m.get("sender") or "").casefold()
                sender = m.get("sender_id") or email or m.get("member_id")
                mine = None
                if m.get("sender_id"):
                    mine = m["sender_id"] == self.identity()
                elif email and self.email:
                    mine = email == self.email
                body = clean(m.get("message"))
                self.counts["messages"] += 1
                yield Item(
                    "message-" + digest(f"{peer}|{mid}"),
                    stamp(m["date_time"]),
                    clean(s.get("name")),
                    body,
                    actor=digest(sender) if sender else "",
                    meta={
                        "kind": "team_chat",
                        "conversation": digest(peer),
                        "mine": mine,
                        "partial": not body,
                        "chat_type": s["type"],
                    },
                )

    def items(self, limit, previous):
        if not 1 <= self.days <= 30:
            raise ValueError("days")
        self.counts.clear()
        now = datetime.now(UTC)
        streams = [self.meetings(now)]
        if self.chat:
            streams.append(self.messages(now))
        n = 0
        for stream in streams:
            for item in stream:
                n += 1
                if n > limit:
                    raise RuntimeError("zoom_narrow_range")
                yield item


class Local:
    def __init__(self, root=None, usage=False, calendar=False, *, store=None):
        folder = Path(root).expanduser() if root else Path.home() / "Documents/Zoom"
        if folder.is_symlink() or folder.resolve() in (
            Path.home().resolve(),
            Path("/"),
        ):
            raise RuntimeError("zoom_folder_unavailable")
        self.root = folder.resolve()
        self.calendar = calendar
        self.usage = usage
        self.counts = {}
        self.store = store
        self.usage_snapshot = {}

    def usage_items(self):
        """Use one consistent Jarvis snapshot. Never fall back to macOS history."""
        store = self.store or Store()
        bundle = "us.zoom.xos"
        start, end = bounds("usage")
        with store.open() as db:
            db.execute("BEGIN")
            state = db.execute(
                """SELECT last_ok,last_error,options FROM state
                   LEFT JOIN snapshot_options USING(source)
                   WHERE source='usage:default'"""
            ).fetchone()
            if not state or not state[0] or state[1] or not state[2]:
                raise RuntimeError("zoom_usage_unavailable")
            try:
                opts = json.loads(state[2])
                if bundle in opts.get("exclude", []):
                    raise RuntimeError("zoom_usage_excluded")
                synced, first, last = (
                    datetime.fromisoformat(value)
                    for value in (state[0], opts["start"], opts["end"])
                )
                if not all(t.tzinfo for t in (synced, first, last)) or first >= last:
                    raise ValueError
            except (KeyError, ValueError, TypeError, AttributeError) as exc:
                raise RuntimeError("zoom_usage_unavailable") from exc
            start = max(start, first.timestamp())
            end = min(end, last.timestamp(), synced.timestamp())
            if start >= end:
                raise RuntimeError("zoom_usage_stale")
            self.usage_snapshot.update(
                as_of=state[0], start=local(start), end=local(end)
            )
            for (payload,) in db.execute(
                """SELECT payload FROM records WHERE source='usage:default'
                   AND json_extract(payload, '$.meta.bundle_id')=?""",
                (bundle,),
            ):
                row = json.loads(payload)
                meta = row["meta"]
                a, b = max(start, meta["start"]), min(end, meta["end"])
                if a >= b:
                    continue
                yield Item(
                    "usage-" + row["id"],
                    utc(a),
                    "Zoom Workplace",
                    "",
                    meta={
                        **meta,
                        "start": a,
                        "end": b,
                        "start_local": local(a),
                        "end_local": local(b),
                        "seconds": round(b - a, 3),
                        "kind": "app_usage",
                        "attendance_verified": False,
                    },
                )

    def identity(self):
        return "zoom-local:" + str(self.root)

    def files(self):
        if not self.root.is_dir():
            raise RuntimeError("zoom_folder_unavailable")
        for path in self.root.rglob("*"):
            if (
                path.is_symlink()
                or any(
                    part.startswith(".") for part in path.relative_to(self.root).parts
                )
                or not path.is_file()
                or not path.resolve().is_relative_to(self.root)
            ):
                continue
            kind = {
                ".vtt": "captions",
                ".srt": "captions",
                ".mp4": "recording",
                ".m4a": "recording",
                ".zoom": "unconverted",
            }.get(path.suffix.lower())
            if path.name.lower() in (
                "meeting_saved_chat.txt",
                "chat.txt",
                "zoom_chat.txt",
            ):
                kind = "meeting_chat"
            if kind:
                yield path, kind

    def items(self, limit, previous):
        n = 0
        self.counts.clear()
        self.usage_snapshot.clear()
        for path, kind in self.files():
            n += 1
            if n > limit:
                raise RuntimeError("zoom_narrow_range")
            stat = path.stat()
            text = ""
            if kind in ("captions", "meeting_chat"):
                if stat.st_size > 8 * 1024 * 1024:
                    raise RuntimeError("zoom_text_too_large")
                text = clean(path.read_text(encoding="utf-8-sig", errors="replace"))
            self.counts[kind] = self.counts.get(kind, 0) + 1
            yield Item(
                "file-" + digest(str(path.relative_to(self.root))),
                utc(stat.st_mtime),
                clean(path.parent.name + " / " + path.name),
                text,
                meta={
                    "kind": kind,
                    "size": stat.st_size,
                    "time_basis": "file_mtime",
                    "partial": not text,
                    "attendance_verified": False,
                },
            )
        if self.calendar:
            cache = self.store or Store()
            self.counts["calendar_invite"] = 0
            if not any(
                r["source"] == "calendar:default" and r["last_ok"]
                for r in cache.status()
            ):
                raise RuntimeError("zoom_calendar_unavailable")
            for event in cache.search("calendar:default", "zoom", limit=10000):
                if not re.search(
                    r"(?i)(?<![a-z])zoom(?:\.us|\.com|会议|會議|\b)",
                    event["title"] + " " + event["body"],
                ):
                    continue
                n += 1
                if n > limit:
                    raise RuntimeError("zoom_narrow_range")
                self.counts["calendar_invite"] += 1
                yield Item(
                    "invite-" + digest(event["id"]),
                    event["updated"],
                    clean(event["title"]),
                    "",
                    meta={
                        "kind": "calendar_invite",
                        "end": event["meta"]["end"],
                        "attendance_verified": False,
                    },
                )
        if self.usage:
            self.counts["app_usage"] = 0
            for item in self.usage_items():
                n += 1
                if n > limit:
                    raise RuntimeError("zoom_narrow_range")
                self.counts["app_usage"] += 1
                yield item
