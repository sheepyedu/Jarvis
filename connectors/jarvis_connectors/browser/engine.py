"""Local history only. No browser automation, network requests or credential stores."""

import fcntl
import hashlib
import ipaddress
import json
import os
import re
import sqlite3
import stat
import tempfile
import time
import unicodedata
from collections import Counter
from contextlib import closing, contextmanager
from pathlib import Path
from urllib.parse import unquote, urlsplit

from .. import filter_gate

LIBRARY = Path.home() / "Library"
HOME = LIBRARY / "Application Support/Jarvis/browser"
FAMILIES = {
    "chrome": "Google/Chrome",
    "edge": "Microsoft Edge",
    "brave": "BraveSoftware/Brave-Browser",
}
MAX_SNAPSHOT = 256 * 1024 * 1024


class Problem(Exception):
    pass


def write(path, data):
    fd, tmp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(data, f)
        os.replace(tmp, path)
    finally:
        Path(tmp).unlink(missing_ok=True)


def fingerprint(s):
    return hashlib.sha256(s.encode()).hexdigest()


def profiles(library=LIBRARY, denied=None):
    # Listing a configuration does not imply the history database can be
    # opened. Never inspect history contents while listing available profiles.
    result = {}
    if denied is None:
        denied = set()

    def check_history(key, history):
        try:
            if stat.S_ISREG(history.lstat().st_mode):
                result[key] = history
        except PermissionError:
            denied.add(key)
        except OSError:
            pass

    for family, sub in FAMILIES.items():
        root = library / "Application Support" / sub
        try:
            for folder in root.iterdir():
                if (
                    re.fullmatch(r"Default|Profile [0-9]+", folder.name)
                    and not folder.is_symlink()
                ):
                    check_history(family + ":" + folder.name, folder / "History")
        except PermissionError:
            denied.add(family)
        except OSError:
            pass
    root = library / "Safari"
    check_history("safari:Default", root / "History.db")
    try:
        for folder in (root / "Profiles").iterdir():
            if (
                re.fullmatch(r"[0-9a-fA-F-]{32,36}", folder.name)
                and not folder.is_symlink()
            ):
                check_history("safari:" + folder.name, folder / "History.db")
    except PermissionError:
        denied.add("safari")
    except OSError:
        pass
    return result


def selected_path(paths, denied, profile):
    if profile in paths:
        return paths[profile]
    if profile in denied or profile.partition(":")[0] in denied:
        raise Problem("history_permission")
    raise Problem("history_unavailable")


def ready(path):
    try:
        if not stat.S_ISREG(path.lstat().st_mode):
            raise Problem("history_unavailable")
        with path.open("rb") as f:
            if f.read(16) != b"SQLite format 3\0":
                raise Problem("invalid_history")
    except PermissionError:
        raise Problem("history_permission") from None
    except OSError:
        raise Problem("history_unavailable") from None


def stable_bytes(path):
    # Refuse to ignore active journals. Only allow a quiescent rollback DB.
    for suffix in ("-wal", "-journal"):
        side = Path(str(path) + suffix)
        try:
            with side.open("rb") as f:
                if any(f.read(8)):
                    raise Problem("busy_journal")
        except FileNotFoundError:
            pass
    st = path.stat()
    if st.st_size > MAX_SNAPSHOT:
        raise Problem("snapshot_too_large")
    with path.open("rb") as f:
        raw = f.read(st.st_size + 1)
    if len(raw) != st.st_size or raw[18:20] != b"\x01\x01":
        raise Problem("busy_journal")
    return (st.st_ino, st.st_mtime_ns, raw)


def snapshot(path):
    if not hasattr(sqlite3.Connection, "deserialize"):
        raise Problem("deserialize_unavailable")
    for attempt in range(3):
        try:
            a = stable_bytes(path)
            time.sleep(0.04)
            if a != stable_bytes(path):
                raise Problem("history_changing")
            db = sqlite3.connect(":memory:")
            try:
                db.deserialize(a[2])
                db.execute("pragma trusted_schema=off")
                db.execute("pragma query_only=on")
                if db.execute("pragma quick_check(1)").fetchone() != ("ok",):
                    raise Problem("invalid_snapshot")
                return db
            except Exception:
                db.close()
                raise
        except Problem as exc:
            if attempt == 2 or str(exc) == "snapshot_too_large":
                raise
            time.sleep(0.15 * (attempt + 1))


@contextmanager
def source(path, safari=False):
    ready(path)
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=0.35)
    mode = "readonly"
    try:
        try:
            db.execute("PRAGMA query_only=ON")
            db.execute("PRAGMA trusted_schema=OFF")
            db.execute("BEGIN")
            db.execute("SELECT count(*) FROM sqlite_master").fetchone()
        except sqlite3.OperationalError as exc:
            if safari or getattr(exc, "sqlite_errorcode", 0) & 255 not in (5, 6):
                raise
            db.close()
            db = snapshot(path)
            mode = "memory_snapshot"
        db.execute("PRAGMA temp_store=MEMORY")
        db.row_factory = sqlite3.Row
        db.text_factory = lambda x: x.decode("utf-8", "replace")
        yield db, mode
    finally:
        db.close()


def select(db, safari):
    visit, item = ("history_visits", "history_items") if safari else ("visits", "urls")
    v = {row[1] for row in db.execute("pragma table_info(" + visit + ")")}
    u = {row[1] for row in db.execute("pragma table_info(" + item + ")")}
    key = "history_item" if safari else "url"
    if not {"id", key, "visit_time"} <= v or not {"id", "url"} <= u:
        raise Problem("unsupported_schema")

    def col(name, default="NULL"):
        return "v." + name if name in v else default

    title = col("title") if safari else ("u.title" if "title" in u else "NULL")
    if safari:
        extra = [
            col("load_successful", "1"),
            col("http_non_get", "0"),
            col("synthesized", "0"),
            col("redirect_destination"),
            "0",
            "NULL",
            "0",
        ]
    else:
        extra = [
            "1",
            "0",
            "0",
            "NULL",
            "u.hidden" if "hidden" in u else "0",
            col("transition"),
            col("visit_duration", "0"),
        ]
    synced = (
        "length(v.originator_cache_guid)>0"
        if not safari and "originator_cache_guid" in v
        else "NULL"
    )
    sql = f"SELECT v.id,v.visit_time,u.url,{title},{','.join(extra)},{synced} FROM {visit} v JOIN {item} u ON v.{key}=u.id"
    return sql


AUTH = re.compile(
    r"(?:^|[./_-])(?:oauth2?|sso|sign[-_]?in|sign[-_]?up|log[-_]?in|logout|auth(?:enticate|orize|entication)?|account[s]?|passwords?|reset|recover|verify|verification|token|callback|checkout|payment|pay|wallet|banking|captcha|redirect|invite|magic-link|consent|authorize|session|mfa|2fa)(?:$|[./_-])",
    re.IGNORECASE,
)
SECRET = re.compile(
    r"验证码|校验码|登录|登陆|授权|口令|密码|付款|支付|银行卡|账单|\bsign in\b|log in|one.time|passcode|password|otp\b|(?:^|[^a-z])(?:access_token|secret|token|api.key|bearer|id_token|sessionid|signature|authcode|code_verifier|samlresponse|x-amz-credential|x-goog-signature|code)\s*[:=]|\b(?:sk-|ghp_|github_pat_)[\w-]{10,}",
    re.IGNORECASE,
)
SEARCH = re.compile(
    r"(?:^|/)(?:search|results|s|scholar|websearch|query|search_result)(?:/|$)",
    re.IGNORECASE,
)
QUERY = re.compile(
    r"(?:^|[?&#])(?:q|query|wd|keyword|search|search_query|words|text|p|keys|key|ticket|sid|sig|email|state|jwt|access_token|token|code|auth|password)=",
    re.IGNORECASE,
)
SEARCH_TITLE = re.compile(
    r"Google (?:Search|搜索|搜尋)|百度搜索|_百度一下|Bing 搜索| - Search$|搜索结果|Search results|DuckDuckGo|搜狗搜索",
    re.IGNORECASE,
)
INTERNAL = (
    "localhost",
    "local",
    "internal",
    "lan",
    "home",
    "onion",
    "test",
    "invalid",
    "localdomain",
)


def clean(raw, title, excluded):
    if not isinstance(raw, str) or len(raw) > 32768 or any(ord(c) < 32 for c in raw):
        return "invalid"
    try:
        p = urlsplit(raw)
        if (
            p.scheme not in ("http", "https")
            or p.username is not None
            or p.password is not None
            or p.port not in (None, 80, 443)
        ):
            return "private"
        host = (p.hostname or "").lower().rstrip(".").encode("idna").decode()
        if (
            "." not in host
            or not re.fullmatch(r"[a-z0-9.-]+", host)
            or host.split(".")[-1] in INTERNAL
            or host.split(".")[-1].isdigit()
        ):
            return "private"
        try:
            ipaddress.ip_address(host)
        except ValueError:
            pass
        else:
            return "private"
    except (ValueError, UnicodeError):
        return "invalid"
    if any(host == s or host.endswith("." + s) for s in excluded):
        return "excluded"
    title = unicodedata.normalize("NFKC", title or "")
    title = " ".join(
        "".join(ch for ch in title if unicodedata.category(ch) != "Cf").split()
    )
    path = unquote(p.path)
    if (
        AUTH.search(host + path)
        or SECRET.search(title)
        or SECRET.search(unquote(raw))
        or QUERY.search(unquote(raw))
    ):
        return "sensitive"
    if SEARCH.search(path) or SEARCH_TITLE.search(title) or host.startswith("search."):
        return "search"
    if re.search(r"(?i)https?://|[\w.+-]+@[\w.-]+|\d{10,}|[\w-]{40,}", title):
        title = ""
    # Preserve only recognisable public reference paths. Never store other raw paths.
    safe = ""
    category = "web"
    if host in ("arxiv.org", "www.arxiv.org", "export.arxiv.org"):
        m = re.fullmatch(
            r"/(?:abs|pdf|html)/(\d{4}\.\d{4,5}(?:v\d+)?)(?:\.pdf)?/?", path
        )
        if m:
            safe = "/abs/" + m[1]
            category = "paper"
    elif host == "doi.org" and re.fullmatch(
        r"/10\.\d{4,9}/[A-Za-z0-9._()-]{1,100}", path
    ):
        safe = path
        category = "paper"
    elif host == "github.com":
        m = re.fullmatch(r"/([\w.-]{1,39}/[\w.-]{1,100})(?:/.*)?", path, re.ASCII)
        if (
            m
            and not re.search(
                r"(?:^|/)(?:settings|notifications|orgs|marketplace|features|apps|users|billing|security)(?:/|$)",
                path,
            )
            and not re.search(r"[\w-]{36,}", m[1])
        ):
            safe = "/" + m[1]
            category = "code"
    elif host in (
        "openreview.net",
        "aclanthology.org",
        "proceedings.mlr.press",
        "semanticscholar.org",
        "www.semanticscholar.org",
    ):
        category = "research"
    elif host.startswith(("docs.", "developer.")) or host.endswith(
        (".feishu.cn", ".notion.so")
    ):
        category = "docs"
    if not title and not safe:
        return "untitled"
    target = p.scheme + "://" + host + safe
    page = fingerprint(host + "\0" + path + "\0" + (title if not safe else ""))
    return (host, title[:400] or safe, target, category, page)


def normalize(row, safari, excluded):
    (
        vid,
        t,
        raw,
        title,
        success,
        post,
        synth,
        redirect,
        hidden,
        transition,
        duration,
        remote,
    ) = row
    if not success or post or synth or redirect or hidden:
        return "navigation"
    if (
        (title is not None and not isinstance(title, str))
        or (transition is not None and not isinstance(transition, int))
        or (duration is not None and not isinstance(duration, (float, int)))
        or not isinstance(t, (float, int))
    ):
        return "invalid"
    if transition is not None and (
        (transition & 255) in (3, 4, 7) or (transition & 0x30000000) == 0x10000000
    ):
        return "navigation"
    if not t:
        return "invalid"
    ts = round((t + 978307200) * 1000) if safari else int(t) // 1000 - 11644473600000
    if not 0 < ts < 32503680000000:
        return "invalid"
    info = clean(raw, title, excluded)
    if isinstance(info, str):
        return info
    host, name, target, kind, page = info
    return (
        fingerprint(str(vid) + "|" + str(t) + "|" + page),
        ts,
        host,
        name,
        target,
        kind,
        page,
        int(duration) // 1000 if duration and duration > 0 else None,
        remote,
    )


SCHEMA = """CREATE TABLE IF NOT EXISTS visits(profile TEXT,id TEXT,ts INTEGER,host TEXT,title TEXT,url TEXT,kind TEXT,page TEXT,duration_ms INTEGER,remote INTEGER,PRIMARY KEY(profile,id));
CREATE INDEX IF NOT EXISTS by_ts ON visits(ts);
CREATE INDEX IF NOT EXISTS by_host ON visits(host);
CREATE INDEX IF NOT EXISTS by_page ON visits(page);
CREATE TABLE IF NOT EXISTS progress(profile TEXT PRIMARY KEY,last_ok INTEGER,last_attempt INTEGER,error TEXT,stats TEXT);"""


def failure(exc):
    if isinstance(exc, Problem):
        return str(exc)
    code = getattr(exc, "sqlite_errorcode", 0) & 255
    if isinstance(exc, PermissionError) or code in (
        sqlite3.SQLITE_AUTH,
        sqlite3.SQLITE_PERM,
    ):
        return "history_permission"
    if isinstance(exc, FileNotFoundError) or code == sqlite3.SQLITE_CANTOPEN:
        return "history_unavailable"
    if code in (sqlite3.SQLITE_LOCKED, sqlite3.SQLITE_BUSY):
        return "busy_journal"
    if code in (sqlite3.SQLITE_CORRUPT, sqlite3.SQLITE_NOTADB):
        return "invalid_history"
    if code == sqlite3.SQLITE_FULL:
        return "local_cache_full"
    return type(exc).__name__


def profile_failure(errors):
    # Only these public categories may leave the local browser reader.
    # Avoid forwarding profile names, statements, URLs or exception text.
    codes = [value for value in errors.values() if isinstance(value, str)]
    for code in (
        "history_permission",
        "busy_journal",
        "history_changing",
        "unsupported_schema",
        "invalid_history",
        "invalid_snapshot",
        "snapshot_too_large",
        "deserialize_unavailable",
        "local_cache_full",
        "history_unavailable",
    ):
        if code in codes:
            return code
    return "profile_failure"


class Engine:
    def __init__(self, home=HOME, library=LIBRARY):
        self.home = Path(home).expanduser().absolute()
        self.library = Path(library).expanduser().absolute()
        self.db = self.home / "visits.sqlite3"
        self.settings = self.home / "settings.json"
        self.paused = self.home / "paused"

    @contextmanager
    def locked(self):
        self.home.mkdir(parents=True, mode=0o700, exist_ok=True)
        with (self.home / "sync.lock").open("a") as f:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Problem("sync_busy") from None
            yield

    @contextmanager
    def writer(self):
        self.db.touch(mode=0o600, exist_ok=True)
        with closing(sqlite3.connect(self.db, timeout=10)) as db:
            db.execute("pragma secure_delete=on")
            db.execute("pragma temp_store=memory")
            db.executescript(SCHEMA)
            yield db

    def discover(self):
        denied = set()
        found = profiles(self.library, denied)
        if denied and not found:
            raise Problem("history_permission")
        return sorted(found)

    def probe(self, profile):
        denied = set()
        path = selected_path(profiles(self.library, denied), denied, profile)
        safari = profile.startswith("safari:")
        try:
            with source(path, safari) as (db, mode):
                # Compile the same join as sync, without copying page content.
                db.execute(select(db, safari) + " LIMIT 0")
                total = db.execute(
                    "SELECT count(*) FROM " + ("history_visits" if safari else "visits")
                ).fetchone()[0]
                return {"profile": profile, "total": total, "mode": mode}
        except (OSError, sqlite3.Error) as exc:
            raise Problem(failure(exc)) from None

    def bind(self, include, exclude=()):
        with self.locked():
            selected = sorted(set(include))
            if not selected or not set(selected) <= set(self.discover()):
                raise Problem("invalid_selection")
            domains = sorted({d.lower().strip(".") for d in exclude})
            if any(not re.fullmatch(r"[a-z0-9.-]+", d) for d in domains):
                raise Problem("invalid_domain")
            with self.writer() as db, db:
                for table in ("visits", "progress"):
                    db.execute(
                        "DELETE FROM "
                        + table
                        + " WHERE profile NOT IN ("
                        + ",".join("?" for _ in selected)
                        + ")",
                        selected,
                    )
                for d in domains:
                    db.execute(
                        "DELETE FROM visits WHERE host=? OR host LIKE ?", (d, "%." + d)
                    )
            write(self.settings, {"profiles": selected, "exclude": domains})
            return {"profiles": selected, "exclusions": len(domains)}

    def _one(self, db, profile, path, excluded, now):
        if path is None:
            raise Problem("history_unavailable")
        safari = profile.startswith("safari:")
        counts = Counter()
        with source(path, safari) as (src, mode), db:
            db.execute("DROP TABLE IF EXISTS temp.stage")
            db.execute("CREATE TEMP TABLE stage AS SELECT * FROM visits LIMIT 0")
            for row in src.execute(select(src, safari)):
                counts["scanned"] += 1
                value = normalize(row, safari, excluded)
                if isinstance(value, str):
                    counts[value] += 1
                    continue
                counts["retained"] += 1
                db.execute(
                    "INSERT INTO stage VALUES(?,?,?,?,?,?,?,?,?,?)", (profile, *value)
                )
            db.execute("CREATE UNIQUE INDEX stage_pk ON stage(id)")
            revoked = filter_gate.filter_stage(
                db, "stage", self.home, "browser", profile, lambda r: r[1], 2, "visit",
            )
            if revoked:
                counts["retained"] -= revoked
                counts["filtered"] += revoked
            counts["removed"] = db.execute(
                "DELETE FROM visits WHERE profile=? AND NOT EXISTS(SELECT 1 FROM stage WHERE stage.id=visits.id)",
                (profile,),
            ).rowcount
            counts["changed_or_new"] = db.execute(
                "INSERT OR REPLACE INTO visits SELECT * FROM stage EXCEPT SELECT * FROM visits WHERE profile=?",
                (profile,),
            ).rowcount
            stats = {"mode": mode, **counts}
            db.execute(
                "INSERT OR REPLACE INTO progress VALUES(?,?,?,NULL,?)",
                (profile, now, now, json.dumps(stats)),
            )
        filter_gate.after_sync("browser", records=counts["retained"])
        return stats

    def sync(self, background=False):
        with self.locked():
            if self.paused.exists():
                return {"paused": True}
            if not self.settings.exists():
                raise Problem("not_bound")
            cfg = json.loads(self.settings.read_text())
            denied = set()
            available = profiles(self.library, denied)
            result = {"time": int(time.time()), "results": {}, "errors": {}}
            with self.writer() as db:
                for profile in cfg["profiles"]:
                    try:
                        path = selected_path(available, denied, profile)
                        for attempt in range(2):
                            try:
                                result["results"][profile] = self._one(
                                    db, profile, path, cfg["exclude"], result["time"]
                                )
                                break
                            except (Problem, sqlite3.Error) as exc:
                                if attempt or failure(exc) not in (
                                    "busy_journal",
                                    "history_changing",
                                ):
                                    raise
                                # Release the first transaction before retrying a live journal.
                                # Never skip the WAL or change the browser's locking mode.
                                time.sleep(0.15)
                    except (
                        Problem,
                        sqlite3.Error,
                        OSError,
                        ValueError,
                        OverflowError,
                    ) as exc:
                        code = failure(exc)
                        result["errors"][profile] = code
                        with db:
                            db.execute(
                                "INSERT INTO progress(profile,last_attempt,error) VALUES(?,?,?) ON CONFLICT(profile) DO UPDATE SET last_attempt=excluded.last_attempt,error=excluded.error",
                                (profile, result["time"], code),
                            )
            if background:
                write(self.home / "background.json", result)
            return result
