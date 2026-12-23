"""Read-only personal Tencent Meeting sources. No credentials or network."""

import os
import re
import struct
from collections import Counter
from datetime import datetime
from pathlib import Path

from ..core import Item, Store, digest, utc

ROOT = Path.home() / "Documents/TencentMeeting"
BUNDLE = "com.tencent.meeting"
MATCH = re.compile(
    r"腾讯会议|騰訊會議|\btencent\s*meeting\b|wemeet://|(?<![\w.-])meeting\.(?:qq|tencent)\.com(?=[/:?\s#]|$)",
    re.IGNORECASE,
)
KINDS = ("quick_record", "recording", "calendar_invite", "app_usage", "attendance")
DESCRIPTOR = {
    "auth": "local_files_and_optional_snapshots",
    "command": ["jarvis-connect", "tencent-meeting"],
    "fields": [
        {"name": "folder", "control": "directory"},
        {"name": "calendar", "control": "toggle", "default": False},
        {"name": "usage", "control": "toggle", "default": False},
        {"name": "report", "control": "file_multi_select"},
        {"name": "member", "control": "text", "when": "report"},
    ],
    "actions": ["probe", "sync", "search", "get", "status", "purge"],
    "permissions": ["read_selected_files", "optional_jarvis_calendar_usage_cache"],
    "scheduled": False,
}


class Problem(RuntimeError):
    pass


def clean(text):
    text = re.sub(
        r"(?i)(?:https?://|wemeet://|meeting\.(?:qq|tencent)\.com/)\S+", "[链接]", text
    )
    text = re.sub(
        r"(?i)(?:密码|口令|验证码|passcode|password|pwd)\s*[:：=]?\s*\S+",
        "[已隐藏]",
        text,
    )
    return re.sub(r"(?<!\d)\d(?:[ -]?\d){8,}(?!\d)", "[号码]", text).strip()[:300]


def boxes(f, start, stop):
    """Bound parsing to movie and movie-header metadata. Seek over media payloads."""
    for _ in range(4096):
        if start == stop:
            return
        if start + 8 > stop:
            raise Problem("invalid_mp4")
        f.seek(start)
        size, kind = struct.unpack(">I4s", f.read(8))
        if size == 1:
            size = struct.unpack(">Q", f.read(8))[0]
        elif size == 0:
            size = stop - start
        end = start + size
        if end < f.tell() or end > stop:
            raise Problem("invalid_mp4")
        yield kind, f.tell(), end
        start = end
    raise Problem("invalid_mp4")


def movie(f, size):
    try:
        for box, a, b in boxes(f, 0, size):
            if box != b"moov":
                continue
            for kind, x, y in boxes(f, a, b):
                if kind != b"mvhd":
                    continue
                f.seek(x)
                version = f.read(1)
                fmt = {b"\0": ">3xIIII", b"\1": ">3xQQIQ"}.get(version)
                if not fmt or y - x < 1 + struct.calcsize(fmt):
                    raise Problem("invalid_mp4")
                created, _, scale, duration = struct.unpack(
                    fmt, f.read(struct.calcsize(fmt))
                )
                if (
                    scale
                    and 0 < duration / scale < 60 * 60 * 24 * 31
                    and duration not in (0xFFFFFFFF, 0xFFFFFFFFFFFFFFFF)
                ):
                    ts = created - 2082844800
                    return ts if 946684800 <= ts < 4102444800 else None, round(
                        duration / scale, 3
                    )
    except struct.error:
        pass
    raise Problem("invalid_mp4")


def files(root):
    if root.is_symlink() or not root.is_dir():
        raise Problem("folder_unavailable")
    with os.scandir(root) as entries:
        for entry in entries:
            if entry.name.startswith(".") or entry.is_symlink():
                continue
            if entry.is_dir(follow_symlinks=False):
                yield from files(Path(entry.path))
            elif entry.name.lower().endswith(".mp4") and entry.is_file(
                follow_symlinks=False
            ):
                yield Path(entry.path)


def recording(path, root):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as stream:
        st = os.fstat(fd)
        ts, seconds = movie(stream, st.st_size)
        if os.fstat(fd).st_mtime_ns != st.st_mtime_ns:
            raise Problem("file_changing")
    basis = "mp4_creation"
    if ts is None:
        try:
            ts = datetime.strptime(path.parent.name, "%Y-%m-%d %H.%M.%S").timestamp()
            basis = "folder_local_time"
        except ValueError:
            ts, basis = st.st_mtime, "file_mtime"
    quick = path.stem.lower() == "meeting_quick_record"
    return Item(
        "file-" + digest(str(path.relative_to(root))),
        utc(ts),
        "腾讯会议 · 快速录制" if quick else "腾讯会议 · 本地录制",
        "",
        meta={
            "kind": "quick_record" if quick else "recording",
            "seconds": seconds,
            "time_basis": basis,
            "size": st.st_size,
            "attendance_verified": False,
            "partial": True,
        },
    )


class Local:
    def __init__(self, folder=None, *, calendar=False, usage=False, store=None):
        self.root = Path(folder or ROOT).expanduser().absolute()
        self.calendar = calendar
        self.usage = usage
        self.store = store
        self.counts = Counter()
        self.as_of = {}

    def identity(self):
        return "tencent-local:" + str(self.root.resolve())

    def read(self):
        for path in files(self.root):
            yield recording(path, self.root)
        if not (self.calendar or self.usage):
            return
        store = self.store or Store()
        states = {s["source"]: s for s in store.status()}
        for name, enabled in (
            ("calendar:default", self.calendar),
            ("usage:default", self.usage),
        ):
            if not enabled:
                continue
            state = states.get(name, {})
            if not state.get("last_ok") or state.get("last_error"):
                raise Problem("snapshot_unavailable")
            self.as_of[name] = state["last_ok"]
            if name.startswith("usage"):
                if BUNDLE in store.options(name).get("exclude", []):
                    raise Problem("usage_excluded")
                for row in store.search(name, BUNDLE, limit=100000):
                    info = row["meta"]
                    if info.get("bundle_id") == BUNDLE:
                        yield Item(
                            "usage-" + digest(row["id"]),
                            row["updated"],
                            "腾讯会议 · 前台活动",
                            "",
                            meta={
                                "kind": "app_usage",
                                "end": info["end"],
                                "seconds": info["seconds"],
                                "time_basis": "foreground",
                                "attendance_verified": False,
                            },
                        )
            else:
                for row in store.search(name, limit=10000):
                    if MATCH.search(row["title"] + " " + row["body"]):
                        yield Item(
                            "invite-" + digest(row["id"]),
                            row["updated"],
                            clean(row["title"]),
                            "",
                            meta={
                                "kind": "calendar_invite",
                                "end": row["meta"]["end"],
                                "time_basis": "scheduled",
                                "attendance_verified": False,
                            },
                        )

    def items(self, limit, previous):
        self.counts.clear()
        self.as_of.clear()
        seen = set()
        for item in self.read():
            if item.id in seen:
                continue
            seen.add(item.id)
            if len(seen) > limit:
                raise Problem("too_many_records")
            self.counts[item.meta["kind"]] += 1
            yield previous[item.id] if previous.get(item.id) == item else item
