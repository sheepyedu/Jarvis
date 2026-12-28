"""Read allowlisted datasets from an X archive without executing JS or extracting files."""

import json
import re
from contextlib import contextmanager
from pathlib import Path
from zipfile import ZipFile

from .engine import ID, Problem, handle

ALLOWED = re.compile(
    r"(?:data/)?(account|tweets?|like|bookmarks?)(?:-part[0-9]+)?\.(?:js|json)"
)
MAX = 64 * 1024 * 1024


def decode(raw):
    text = raw.decode("utf-8-sig").strip()
    if text.startswith("window.YTD."):
        text = re.sub(r"^window\.YTD\.[\w]+\.part\d+\s*=\s*", "", text)
    records = json.loads(text.removesuffix(";"))
    if not isinstance(records, list):
        raise Problem("archive_format")
    return records


@contextmanager
def dataset(path):
    root = Path(path).expanduser()
    if root.is_dir():
        folder = root / "data" if (root / "data").is_dir() else root
        if folder.is_symlink():
            raise Problem("archive_path")
        files = {
            f.name: f
            for f in folder.iterdir()
            if f.is_file() and not f.is_symlink() and ALLOWED.fullmatch(f.name)
        }

        def local(name):
            if files[name].stat().st_size > MAX:
                raise Problem("archive_too_large")
            return decode(files[name].read_bytes())

        yield files, local
    else:
        with ZipFile(root) as z:
            files = {}
            total = 0
            for i in z.infolist():
                name = i.filename
                if not ALLOWED.fullmatch(name):
                    parts = name.split("/")
                    if len(parts) != 3 or parts[0] in ("", ".", "..") or parts[1] != "data":
                        continue
                    name = "/".join(parts[1:])
                if not ALLOWED.fullmatch(name):
                    continue
                if name in files or i.flag_bits & 1:
                    raise Problem("archive_format")
                total += i.file_size
                if i.file_size > MAX or total > 512 * 1024 * 1024:
                    raise Problem("archive_too_large")
                files[name] = i

            def zipped(name):
                if files[name].file_size > MAX:
                    raise Problem("archive_too_large")
                return decode(z.read(files[name]))

            yield files, zipped


def ingest(c, path):
    cfg = c.settings()
    user = cfg["account"]
    report = {"observed": 0, "new": 0, "skipped": 0, "files": 0}
    with dataset(path) as (files, read):
        accounts = [name for name in files if ALLOWED.fullmatch(name)[1] == "account"]
        if len(accounts) != 1:
            raise Problem("missing_archive_account")
        rows = read(accounts[0])
        if len(rows) != 1 or handle(rows[0]["account"]["username"]) != user:
            raise Problem("account_changed")
        account_id = str(rows[0]["account"].get("accountId", ""))
        if not ID.fullmatch(account_id):
            raise Problem("invalid_archive_account")
        c.verify_archive_id(account_id)
        for filename in sorted(files):
            kind = ALLOWED.fullmatch(filename)[1].rstrip("s")
            if kind == "account":
                continue
            scopes = {"post", "reply"} if kind == "tweet" else {kind}
            if not scopes.intersection(cfg["kinds"]):
                continue
            report["files"] += 1
            batch = {k: [] for k in scopes}

            def flush(k, groups=batch):
                if not groups[k]:
                    return
                r = c.accept(user, k, groups[k], origin="archive")
                for field in ["new", "observed"]:
                    report[field] += r[field]
                groups[k].clear()

            for record in read(filename):
                fields = record.get(kind, record)
                if kind == "tweet":
                    text = fields.get("full_text") or fields.get("text") or ""
                    if text.startswith("RT @"):
                        report["skipped"] += 1
                        continue
                    k = (
                        "reply"
                        if (
                            fields.get("in_reply_to_status_id_str")
                            or fields.get("in_reply_to_status_id")
                        )
                        else "post"
                    )
                    entry = {
                        "id": fields.get("id_str") or fields.get("id"),
                        "kind": k,
                        "author": user,
                        "text": text,
                        "published": fields.get("created_at"),
                        "partial": bool(fields.get("truncated")),
                    }
                else:
                    k = kind
                    entry = {
                        "id": fields.get("tweetId") or fields.get("tweet_id"),
                        "kind": k,
                        "text": fields.get("fullText", ""),
                        "partial": True,
                    }
                if k not in cfg["kinds"] or not ID.fullmatch(str(entry["id"])):
                    report["skipped"] += 1
                    continue
                batch[k].append(entry)
                if len(batch[k]) >= 500:
                    flush(k)
            for k in batch:
                flush(k)
    return report
