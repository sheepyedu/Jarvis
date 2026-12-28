"""Read explicit WeChat exports or query an authorized, read-only local reader."""

import argparse
import io
import json
import re
import sys
from datetime import UTC, datetime
from pathlib import Path, PurePosixPath
from zipfile import ZipFile
from zoneinfo import ZoneInfo

MAX_TEXT = 32 * 1024 * 1024
HEADER = re.compile(
    r"^·([^\n]+)\n(\d{4}年\d{1,2}月\d{1,2}日 \d{2}:\d{2})\n", re.MULTILINE
)
DESCRIPTOR = {
    "auth": "local_archive",
    "command": ["oddot-connect", "wechat"],
    "fields": [{"name": "path", "control": "file"}],
    "formats": ["zip", "txt", "json", "jsonl"],
    "live": False,
    "local_reader": {
        "transport": "mcp_stdio",
        "actions": ["status", "sync", "resolve", "recent", "search"],
        "send_scope": "disabled",
        "manual_sync": True,
        "stores_messages": False,
    },
    "database": {
        "action": "db",
        "format": "ChatLab SQLite",
        "private_only": True,
        "requires": ["path", "peer"],
    },
}


def member_name(name):
    if (
        not name
        or name.startswith(("/", "\\"))
        or "\\" in name
        or ".." in name.split("/")
    ):
        raise ValueError("unsafe_member")
    return str(PurePosixPath(name))


def unpack(stream):
    # Select a single transcript. Never extract files or execute attachment data.
    with ZipFile(stream) as z:
        if len(z.infolist()) > 5000:
            raise ValueError("too_many_files")
        names = set()
        options = []
        for item in z.infolist():
            name = member_name(item.filename)
            if item.is_dir() or name.startswith("__MACOSX/"):
                continue
            if name in names:
                raise ValueError("duplicate_member")
            names.add(name)
            if name.lower().endswith(".txt"):
                options.append((name, item))
        exact = [
            v
            for v in options
            if PurePosixPath(v[0]).name
            in ("聊天记录.txt", "聊天記錄.txt", "Chat History.txt")
        ]
        options = exact or options
        if len(options) != 1:
            raise ValueError("ambiguous_transcript")
        name, item = options[0]
        if (
            item.flag_bits & 1
            or item.file_size > MAX_TEXT
            or item.compress_type not in (0, 8)
        ):
            raise ValueError("unsupported_transcript")
        if item.file_size > max(4096, item.compress_size * 200):
            raise ValueError("compression_limit")
        with z.open(item) as src:
            data = src.read(MAX_TEXT + 1)
        parent = PurePosixPath(name).parent
        return data, {
            str(PurePosixPath(k).relative_to(parent))
            for k in names
            if k != name and PurePosixPath(k).is_relative_to(parent)
        }


def native(text, media, zone):
    text = text.replace("\r\n", "\n")
    matches = list(HEADER.finditer(text))
    if not matches or matches[0].start():
        raise ValueError("unknown_transcript")
    for index, m in enumerate(matches):
        end = matches[index + 1].start() if index + 1 < len(matches) else len(text)
        body = text[m.end() : end].rstrip("\n")
        date = datetime.strptime(m[2], "%Y年%m月%d日 %H:%M").replace(tzinfo=zone)
        if not m[1].strip():
            raise ValueError("missing_sender")
        yield {
            "sender": m[1],
            "time": date.isoformat(timespec="minutes"),
            "precision": "minute",
            "body": body,
            "mine": None,
            "attachment": body if body in media else None,
        }


def chatlab(text, lines, zone):
    if lines:
        objects = (json.loads(line) for line in io.StringIO(text) if line.strip())
        header = next(objects, None)
        if not isinstance(header, dict) or header.get("_type") != "header":
            raise ValueError("missing_header")

        def records():
            for obj in objects:
                if obj["_type"] == "message":
                    yield obj
                elif obj["_type"] != "member":
                    raise ValueError("bad_record")

        messages = records()
    else:
        header = json.loads(text)
        messages = header["messages"]
        if not isinstance(messages, list):
            raise ValueError("bad_messages")
    meta = header["meta"]
    if not header["chatlab"]["version"] or meta["platform"].lower() not in (
        "weixin",
        "wechat",
        "微信",
    ):
        raise ValueError("wrong_platform")
    owner = meta.get("ownerId")
    for obj in messages:
        ts = obj["timestamp"]
        if type(ts) is not int or not 0 <= ts < 10**10:
            raise ValueError("expected_epoch_seconds")
        if (
            not isinstance(obj["sender"], str)
            or not obj["sender"]
            or not isinstance(obj["accountName"], str)
            or type(obj["type"]) is not int
            or not isinstance(obj["content"], (str, type(None)))
        ):
            raise ValueError("bad_message")
        yield {
            "sender": obj["accountName"],
            "sender_id": obj["sender"],
            "group_name": meta.get("name"),
            "group_id": meta.get("groupId"),
            "time": datetime.fromtimestamp(ts, UTC)
            .astimezone(zone)
            .isoformat(timespec="seconds"),
            "precision": "second",
            "body": obj["content"],
            "type": obj["type"],
            "mine": obj["sender"] == owner
            if isinstance(owner, str) and owner
            else None,
            "id": obj.get("platformMessageId"),
            "reply_to": obj.get("replyToMessageId"),
        }


def read(path, timezone="Asia/Shanghai"):
    if path.is_symlink() or not path.is_file():
        raise ValueError("file_required")
    ext = path.suffix.lower()
    media = set()
    with path.open("rb") as file:
        if ext == ".zip":
            data, media = unpack(file)
        elif ext in {".txt", ".json", ".jsonl"}:
            data = file.read(MAX_TEXT + 1)
        else:
            raise ValueError("unsupported_file")
    if len(data) > MAX_TEXT:
        raise ValueError("text_too_large")
    text = data.decode("utf-8-sig")
    zone = ZoneInfo(timezone)
    stream = (
        native(text, media, zone)
        if ext in (".zip", ".txt")
        else chatlab(text, ext == ".jsonl", zone)
    )
    for seq, msg in enumerate(stream, 1):
        yield {"sequence": seq, **msg}


def inspect_file(
    path, *, timezone="Asia/Shanghai", keyword="", limit=20, offset=0, show=False
):
    total = matched = attachments = known = 0
    output = []
    for row in read(path, timezone):
        total += 1
        attachments += int(bool(row.get("attachment")))
        known += int(row["mine"] is not None)
        if keyword.casefold() not in (row["body"] or "").casefold():
            continue
        matched += 1
        if show and matched > offset and len(output) < limit:
            output.append(row)
    if not total:
        raise ValueError("empty_transcript")
    result = {
        "messages": total,
        "matched": matched,
        "matched_attachments": attachments,
        "known_direction": known,
        "timezone": timezone,
    }
    if show:
        result["rows"] = output
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(prog="oddot-connect wechat")

    actions = parser.add_subparsers(dest="action", required=True)
    actions.add_parser(
        "status", help="Check the read-only reader and last successful sync"
    )
    actions.add_parser(
        "sync", help="Refresh authorized core snapshots, report aggregate counts"
    )
    for op in ("resolve", "recent", "search"):
        search = actions.add_parser(
            op,
            help={
                "resolve": "List candidate chats by name without reading messages",
                "recent": "Read recent text after resolving one chat",
                "search": "Find text by keyword across local chats",
            }[op],
        )
        scope = search.add_mutually_exclusive_group(required=True)
        scope.add_argument(
            "--stdin", action="store_true", help="Read one query from stdin"
        )
        scope.add_argument("--keyword" if op == "search" else "--peer", dest="query")
        if op == "search":
            search.add_argument(
                "--cached",
                action="store_true",
                help="Read the last local snapshot without refreshing",
            )
        if op != "resolve":
            search.add_argument(
                "--limit", type=int, default=10, help="1 to 20, default 10"
            )
        if op == "recent":
            search.add_argument(
                "--choice", help="Use a user-confirmed candidate from resolve"
            )
    archive = argparse.ArgumentParser(add_help=False)
    archive.add_argument("path", type=Path)
    archive.add_argument("--timezone", default="Asia/Shanghai")
    archive.add_argument("--keyword", default="")
    archive.add_argument("--limit", type=int, default=20)
    archive.add_argument("--offset", type=int, default=0)
    archive.add_argument(
        "--peer",
        action="append",
        help="db: peer platform ID, name or alias (repeat for alternatives)",
    )
    archive.add_argument(
        "--owner-id", help="db: owner platform ID if missing from the snapshot"
    )
    archive.add_argument("--date", help="db: local YYYY-MM-DD, default all days")
    archive.add_argument(
        "--show", action="store_true", help="db: include private message bodies"
    )
    actions.add_parser("probe", parents=[archive], help="Validate a local archive")
    actions.add_parser("read", parents=[archive], help="Read a local archive")
    actions.add_parser("db", parents=[archive], help="Inspect a ChatLab SQLite file")
    a = parser.parse_args(argv)
    # The desktop archive probe ships without the optional reader module.
    if a.action not in ("probe", "read", "db"):
        from . import wechat_local

        return wechat_local.run(a)
    if a.action == "db" and a.keyword:
        parser.error("--keyword is only supported by probe/read")
    if a.action == "db" and not a.peer:
        parser.error("db requires --peer")
    if a.action != "db" and (a.peer or a.date or a.owner_id or a.show):
        parser.error("--peer/--date/--owner-id/--show require db")
    if not 1 <= a.limit <= 1000 or a.offset < 0:
        parser.error("limit 1..1000, offset >= 0")
    if a.action == "db":
        from .wechat_db import daily

        try:
            result = daily(
                a.path,
                peers=a.peer,
                owner_id=a.owner_id,
                day=a.date,
                timezone=a.timezone,
                show=a.show,
                limit=a.limit,
                offset=a.offset,
            )
        except Exception as exc:  # noqa: BLE001 - never expose database content
            reason = (
                str(exc)
                if type(exc) is ValueError
                and str(exc).isidentifier()
                and str(exc).isascii()
                else "unreadable_snapshot"
            )
            print(
                json.dumps({"error": "chatlab_db", "reason": reason}), file=sys.stderr
            )
            return 1
        print(json.dumps(result, ensure_ascii=False))
        return 0
    try:
        result = inspect_file(
            a.path,
            timezone=a.timezone,
            keyword=a.keyword,
            limit=a.limit,
            offset=a.offset,
            show=a.action == "read",
        )
        print(json.dumps(result, ensure_ascii=False))
        return 0
    except Exception as exc:  # noqa: BLE001 - do not disclose file contents or paths
        print(
            json.dumps({"error": "unreadable_archive", "reason": type(exc).__name__}),
            file=sys.stderr,
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
