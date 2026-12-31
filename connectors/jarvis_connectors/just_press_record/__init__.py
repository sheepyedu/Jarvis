"""iCloud Just Press Record archive and resumable native listening."""

import argparse
import contextlib
import fcntl
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import tempfile
import time
import uuid
from datetime import datetime
from pathlib import Path

from .. import filter_gate
from .listener import MODEL, WINDOWS, listen
from .memory import RecordingMemory, desktop

NAME = "just-press-record"
HOME = Path.home() / "Library/Application Support/Jarvis" / NAME
DEFAULT = (
    Path.home()
    / "Library/Mobile Documents/iCloud~com~openplanetsoftware~just-press-record/Documents"
)
TYPES = {".m4a", ".wav", ".aif", ".aiff", ".caf", ".mp3"}
WATCH_SIDECAR_SUFFIX = ".jarvis-audio.json"
SCHEMA = """
CREATE TABLE IF NOT EXISTS recordings(id TEXT PRIMARY KEY,source TEXT,archive TEXT,stamp INTEGER,basis TEXT,duration REAL,progress REAL DEFAULT 0,scene TEXT DEFAULT 'unknown',done INTEGER DEFAULT 0);
CREATE TABLE IF NOT EXISTS chunks(recording TEXT,start REAL,end REAL,scene TEXT,rate REAL,model TEXT,PRIMARY KEY(recording,start));
CREATE TABLE IF NOT EXISTS lines(id TEXT PRIMARY KEY,recording TEXT,ts INTEGER,end_ts INTEGER,start REAL,end REAL,speaker TEXT,kind TEXT,body TEXT);
CREATE INDEX IF NOT EXISTS lines_by_time ON lines(ts);
CREATE TABLE IF NOT EXISTS memory_queue(token TEXT PRIMARY KEY,line TEXT NOT NULL,change TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS origins(path TEXT PRIMARY KEY,size INTEGER,mtime INTEGER,sha TEXT);
"""


def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        file = Path(tmp) / "new"
        file.write_text(json.dumps(value, ensure_ascii=False))
        file.chmod(0o600)
        os.replace(file, path)


def read(path):
    return json.loads(path.read_bytes()) if path.is_file() else {}


def native(*args):
    bundle = next(
        (p for p in Path(__file__).resolve().parents if p.suffix == ".app"), None
    )
    if not bundle:
        raise RuntimeError("app_required")
    r = subprocess.run(
        [
            bundle / "Contents/MacOS/MemoraX Work",
            "--connector",
            "recording-media",
            *map(str, args),
        ],
        timeout=300,
        capture_output=True,
        check=False,
    )
    if r.returncode:
        raise RuntimeError("media_unavailable")
    return json.loads(r.stdout)


def clock(path, meta):
    # Just Press Record's folder and filename represent local recording start.
    value = path.parent.name + " " + path.stem
    match = re.fullmatch(
        r"(\d{4}[-.]\d{2}[-.]\d{2}) (\d{2}[-.:]\d{2}[-.:]\d{2})(?:[ _].*)?", value
    )
    if match:
        try:
            return datetime.strptime(
                re.sub("[.:]", "-", match[1] + " " + match[2]), "%Y-%m-%d %H-%M-%S"
            ).timestamp(), "filename"
        except ValueError:
            pass
    if meta.get("created") and meta["created"] > 946684800:
        return meta["created"] - meta["duration"], "estimated_end_minus_duration"
    return None, "unknown"


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def watch_sidecar_path(audio_path):
    return audio_path.with_name(audio_path.stem + WATCH_SIDECAR_SUFFIX)


def read_watch_sidecar(audio_path):
    sidecar = watch_sidecar_path(audio_path)
    if not sidecar.is_file() or sidecar.is_symlink():
        return None
    try:
        if sidecar.stat().st_size > 2 * 1024 * 1024:
            return None
        obj = json.loads(sidecar.read_bytes())
    except (OSError, ValueError):
        return None
    if not isinstance(obj, dict) or obj.get("version") != 1:
        return None
    if not isinstance(obj.get("startedAtMs"), (int, float)):
        return None
    return obj


def map_audio_offset_to_wall_ms(sidecar, stamp_ms, offset_sec):
    """Map an audio offset inside a speech-filtered Watch clip back to exact wall-clock ms."""
    clamped = max(0.0, float(offset_sec))
    segments = sidecar.get("segments") if isinstance(sidecar, dict) else None
    if isinstance(segments, list) and segments:
        for seg in segments:
            if not isinstance(seg, dict):
                continue
            try:
                a_start = float(seg["audioStart"])
                a_end = float(seg["audioEnd"])
                w_start = int(seg["wallStartMs"])
                w_end = int(seg["wallEndMs"])
            except (KeyError, TypeError, ValueError):
                continue
            if clamped <= a_end + 0.001:
                span = max(0.001, a_end - a_start)
                ratio = min(1.0, max(0.0, clamped - a_start) / span)
                return w_start + round(ratio * max(0, w_end - w_start))
        last = segments[-1]
        if isinstance(last, dict) and "audioEnd" in last and "wallEndMs" in last:
            try:
                extra = max(0.0, clamped - float(last["audioEnd"]))
                return int(last["wallEndMs"]) + round(extra * 1000.0)
            except (TypeError, ValueError):
                pass
    if stamp_ms is None:
        return None
    return int(stamp_ms) + round(1000.0 * clamped)


def files(folder):
    if not folder.is_absolute() or folder.is_symlink() or not folder.is_dir():
        raise RuntimeError("icloud_unavailable")
    if folder.resolve() in (Path.home().resolve(), Path("/")):
        raise RuntimeError("icloud_unavailable")
    for entry in sorted(folder.iterdir()):
        if entry.is_symlink():
            continue
        if entry.is_dir():
            if not re.fullmatch(r"\d{4}[-.]\d{2}[-.]\d{2}", entry.name):
                continue
            group = sorted(entry.iterdir())
        else:
            group = [entry]
        for f in group:
            if (
                f.is_file()
                and not f.is_symlink()
                and (
                    (not f.name.startswith(".") and f.suffix.lower() in TYPES)
                    or (
                        f.name.startswith(".")
                        and f.suffix == ".icloud"
                        and Path(f.stem).suffix.lower() in TYPES
                    )
                )
            ):
                yield f


def first_dream_started(home):
    folder = home.parent / "dreaming"
    try:
        status = read(folder / "initial-v1.json").get("status")
        return status == "completed" or (
            status in ("running", "waiting", "partial")
            and read(folder / "setup-v1.json").get("stage") == "authorized"
        )
    except (OSError, ValueError, AttributeError):
        return False


def memory_hints(home, query):
    """Only explicitly enabled, currently saved public terminology is available."""
    if not isinstance(query, str) or not 2 <= len(query.strip()) <= 80:
        return []
    path = home.parent / "memory/library-v1.json"
    try:
        if (
            not first_dream_started(home)
            or stopped(home)
            or not read(home / "settings.json").get("memoryHints")
            or path.is_symlink()
            or path.parent.is_symlink()
            or path.stat().st_size > 32 * 1024 * 1024
        ):
            return []
        rows = read(path)
        if not isinstance(rows, list):
            return []
    except (OSError, ValueError, AttributeError):
        return []
    needle = query.strip().casefold()
    hits = []
    for row in rows:
        if not isinstance(row, dict) or row.get("isPrivate") is not False:
            continue
        if (
            row.get("frozenAt")
            or row.get("archivedInto")
            or row.get("category") not in ("people", "projects", "knowledge", "tasks")
        ):
            continue
        title = str(row.get("title", ""))[:120]
        body = str(row.get("body", ""))[:240]
        if needle in title.casefold() or needle in body.casefold():
            hits.append(
                (needle not in title.casefold(), {"title": title, "hint": body})
            )
    hits.sort(key=lambda item: item[0])
    return [row for _, row in hits[:4]]


def configure(folder=DEFAULT, home=HOME, notes="", memory=False, full_memory=False):
    if not folder.is_absolute() or not folder.is_dir() or folder.is_symlink():
        raise RuntimeError("icloud_unavailable")
    if folder.resolve() in (Path.home().resolve(), Path("/")):
        raise RuntimeError("invalid_folder")
    write(
        home / "settings.json",
        {
            "folder": str(folder.resolve()),
            "notes": notes[:1500],
            "memoryHints": memory and not full_memory,
            "memoryAccess": "full" if full_memory else "off",
            "memoryGrant": str(uuid.uuid4()),
        },
    )
    return {"configured": True}


def incomplete_container(path):
    """Only classify a rejected M4A with a broken or missing top-level atom.

    Seek past media data. No searching the payload for strings, no rewriting
    the original and no masking decoder errors on well-formed containers.
    """
    if path.suffix.lower() != ".m4a":
        return False
    length = path.stat().st_size
    with path.open("rb") as stream:
        offset = 0
        found = set()
        while offset < length:
            stream.seek(offset)
            header = stream.read(8)
            if len(header) != 8:
                return offset > 0
            size = int.from_bytes(header[:4], "big")
            kind = header[4:]
            if offset == 0 and kind != b"ftyp":
                return False
            minimum = 8
            if size == 1:
                large = stream.read(8)
                if len(large) != 8:
                    return True
                size = int.from_bytes(large, "big")
                minimum = 16
            elif size == 0:
                size = length - offset
            if size < minimum or offset + size > length:
                return True
            if kind in (b"moov", b"mdat"):
                found.add(kind)
            offset += size
        return offset > 0 and not {b"moov", b"mdat"}.issubset(found)


def source_version(src):
    st = src.stat()
    signature = (
        str(src),
        st.st_dev,
        st.st_ino,
        st.st_size,
        st.st_mtime_ns,
        st.st_ctime_ns,
    )
    return hashlib.sha256(repr(signature).encode()).hexdigest()


def stage(db, home, src, media):
    if src.suffix == ".icloud":
        media("download", src.with_name(src.stem[1:]))
        return "waiting"
    st = src.stat()
    sidecar_file = watch_sidecar_path(src)
    sidecar_stub = sidecar_file.with_name("." + sidecar_file.name + ".icloud")
    if not sidecar_file.is_file() and sidecar_stub.is_file():
        media("download", sidecar_file)
        return "waiting"
    sidecar = read_watch_sidecar(src)
    # Watch clips are atomically finalized before moving into iCloud Drive, so a valid
    # sidecar + intact M4A container only needs a brief settle window instead of 120s.
    settle_seconds = 5 if (sidecar is not None and not incomplete_container(src)) else 120
    if st.st_size <= 0 or time.time() - st.st_mtime < settle_seconds:
        return "waiting"
    previous = db.execute(
        "SELECT sha FROM origins WHERE path=? AND size=? AND mtime=?",
        (str(src), st.st_size, st.st_mtime_ns),
    ).fetchone()
    if previous:
        record = db.execute(
            "SELECT archive FROM recordings WHERE id=?", previous
        ).fetchone()
        if (
            record
            and not Path(record[0]).is_symlink()
            and Path(record[0]).is_file()
            and Path(record[0]).stat().st_size == st.st_size
        ):
            return "known"
    archive = home / "originals"
    archive.mkdir(mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=archive) as tmp:
        copy = Path(tmp) / ("original" + src.suffix.lower())
        shutil.copyfile(src, copy)
        copy.chmod(0o600)
        sha = digest(copy)
        if (
            digest(src) != sha
            or src.stat().st_mtime_ns != st.st_mtime_ns
            or src.stat().st_size != st.st_size
        ):
            return "waiting"
        try:
            meta = media(copy)
        except RuntimeError as exc:
            if str(exc) == "media_unavailable" and incomplete_container(copy):
                return "incomplete"
            raise
        duration = float(meta["duration"])
        if not 0 < duration < 86400 * 7:
            raise RuntimeError("bad_duration")
        if sidecar is not None and float(sidecar["startedAtMs"]) > 946684800_000:
            start = float(sidecar["startedAtMs"]) / 1000.0
            basis = "watch_manifest"
        else:
            start, basis = clock(src, meta)
        dst = archive / (sha + src.suffix.lower())
        if not dst.exists():
            os.link(copy, dst)
        if dst.is_symlink() or digest(dst) != sha:
            raise RuntimeError("archive_mismatch")
        if sidecar is not None:
            dst_sidecar = archive / (sha + WATCH_SIDECAR_SUFFIX)
            write(dst_sidecar, sidecar)
        with db:
            db.execute(
                "INSERT INTO recordings(id,source,archive,stamp,basis,duration) VALUES (?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET archive=excluded.archive",
                (
                    sha,
                    str(src),
                    str(dst),
                    round(start * 1000) if start else None,
                    basis,
                    duration,
                ),
            )
            db.execute(
                "INSERT OR REPLACE INTO origins VALUES(?,?,?,?)",
                (str(src), st.st_size, st.st_mtime_ns, sha),
            )
    return "added"


def norm(text):
    return re.sub(r"[^\w]", "", text.casefold())


def stopped(home, automatic=False, name=NAME):
    if automatic:
        from ..jarvis.timing import DEFAULT_MINUTES, preference

        cfg = preference(home.parent, name)
        if not cfg.get("enabled", True) or cfg.get("minutes", DEFAULT_MINUTES) == 0:
            return True
    return (home / "paused").exists() or (home / "disabled").exists()


def update_counts(db, state, home=None):
    state.update(
        files=db.execute("SELECT count(*) FROM recordings").fetchone()[0],
        completed=db.execute(
            "SELECT count(*) FROM recordings WHERE done=1"
        ).fetchone()[0],
        segments=db.execute("SELECT count(*) FROM chunks").fetchone()[0],
        lines=db.execute("SELECT count(*) FROM lines").fetchone()[0],
        undated=db.execute(
            "SELECT count(*) FROM recordings WHERE stamp IS NULL"
        ).fetchone()[0],
    )
    if home is not None:
        archive = home / "originals"
        if archive.is_dir():
            watch_clips = 0
            watch_monitored = 0.0
            watch_kept = 0.0
            for meta_file in archive.glob("*" + WATCH_SIDECAR_SUFFIX):
                try:
                    obj = json.loads(meta_file.read_bytes())
                except (OSError, ValueError):
                    continue
                filt = obj.get("filter") if isinstance(obj, dict) else None
                if isinstance(filt, dict):
                    watch_clips += 1
                    watch_monitored += float(filt.get("monitoredDurationSec") or obj.get("audioDurationSec") or 0.0)
                    watch_kept += float(filt.get("keptDurationSec") or obj.get("audioDurationSec") or 0.0)
            if watch_clips:
                state["watch_clips"] = watch_clips
                state["watch_monitored_sec"] = round(watch_monitored, 2)
                state["watch_kept_sec"] = round(watch_kept, 2)


def approve_lines(home, uid, rows, name=NAME):
    return filter_gate.filter_tuples(
        home, name, rows, "id recording ts end_ts start end speaker kind body",
        scope=uid, record_type="line", rev=3,
    )


def withdraw_lines(db, keys):
    db.executemany("DELETE FROM memory_queue WHERE line=?", ((k,) for k in keys))
    db.executemany("DELETE FROM lines WHERE id=?", ((k,) for k in keys))


def review_transcripts(home, db, name=NAME, title="Just Press Record"):
    # Completed recordings aren't transcribed twice. Recheck stored lines before
    # replaying the memory outbox or rebuilding a missing Markdown transcript.
    if not filter_gate.enabled(filter_gate.root_for(home), name):
        return
    for (uid,) in db.execute("SELECT DISTINCT recording FROM lines").fetchall():
        rows = db.execute("SELECT * FROM lines WHERE recording=?", (uid,)).fetchall()
        kept, dropped = approve_lines(home, uid, rows, name=name)
        if not dropped and kept == rows:
            continue
        with db:
            withdraw_lines(db, dropped)
            db.executemany("INSERT OR REPLACE INTO lines VALUES(?,?,?,?,?,?,?,?,?)", kept)
            # Remove a stale copy before committing. A missing file is recoverable.
            (home / "transcripts" / (uid + ".md")).unlink(missing_ok=True)
        transcript(home, db, uid, title=title)


def process(
    db, home, row, media, listener, config, automatic=False, service=None, state=None,
    name=NAME, title="Just Press Record",
):
    uid, file, stamp, duration, progress, scene = row
    file = Path(file)
    if not file.is_file() or file.is_symlink() or digest(file) != uid:
        raise RuntimeError("archive_mismatch")
    sidecar = read_watch_sidecar(file)
    while progress < duration:
        if stopped(home, automatic, name=name):
            raise RuntimeError("paused")
        start = max(0, progress - 60)
        end = min(duration, start + (WINDOWS[scene] if progress else 600))
        if end <= progress:
            raise RuntimeError("bad_window")
        context = [
            {"speaker": speaker, "text": body[:250]}
            for speaker, body in db.execute(
                "SELECT speaker,body FROM lines WHERE recording=? ORDER BY ts DESC LIMIT 12",
                (uid,),
            )
        ][::-1]
        with tempfile.TemporaryDirectory(dir=home) as tmp:
            clip = Path(tmp) / "clip.m4a"
            speed = 1.5
            rendered = media(file, start, end, speed, clip)["rendered"]
            if abs(rendered - (end - start) / speed) > 0.3:
                raise RuntimeError("render_range")
            for attempt in range(3):
                if stopped(home, automatic, name=name):
                    raise RuntimeError("paused")
                try:
                    extra = {}
                    if service is not None:
                        service.begin()
                        extra["service"] = service
                    elif listener is listen and config.get("memoryHints"):
                        extra["lookup"] = lambda query: memory_hints(home, query)
                    next_scene, rows = listener(
                        clip, rendered, context, config.get("notes", ""), **extra
                    )
                    break
                except (
                    ValueError,
                    TypeError,
                    KeyError,
                    AttributeError,
                    RuntimeError,
                ) as exc:
                    if attempt == 2 or str(exc) in {
                        "codex_missing",
                        "wrong_model",
                        "astra_unavailable",
                        "audio_timeout",
                        "memory_offline",
                        "memory_revoked",
                    }:
                        raise
        if stopped(home, automatic, name=name):
            raise RuntimeError("paused")
        if service is not None and not service.allowed():
            raise RuntimeError("memory_revoked")
        accepted = []
        candidates = []
        with db:
            for line in rows:
                a = start + line["s"] * speed
                b = min(end, start + line["e"] * speed)
                if b <= progress or a >= b:
                    continue
                text = line["text"]
                if progress and a < progress + 4:
                    seen = db.execute(
                        "SELECT body FROM lines WHERE recording=? AND end>=? AND start<=?",
                        (uid, a - 2, b + 2),
                    )
                    if any(norm(text) == norm(t[0]) for t in seen):
                        continue
                key = hashlib.sha256(
                    f"{uid}/{a}/{b}/{text}/{line['speaker']}".encode()
                ).hexdigest()
                wall_ts = map_audio_offset_to_wall_ms(sidecar, stamp, a) if (sidecar or stamp) else None
                wall_end_ts = map_audio_offset_to_wall_ms(sidecar, stamp, b) if (sidecar or stamp) else None
                candidates.append((
                    key, uid,
                    wall_ts,
                    wall_end_ts,
                    a, b, line["speaker"], line["kind"], text,
                ))
            kept, dropped = approve_lines(home, uid, candidates, name=name)
            if stopped(home, automatic, name=name):
                raise RuntimeError("paused")
            if service is not None and not service.allowed():
                raise RuntimeError("memory_revoked")
            if dropped:
                withdraw_lines(db, dropped)
                (home / "transcripts" / (uid + ".md")).unlink(missing_ok=True)
            for item in kept:
                inserted = db.execute(
                    "INSERT OR IGNORE INTO lines VALUES(?,?,?,?,?,?,?,?,?)", item,
                )
                if inserted.rowcount:
                    accepted.append((item[0], item[-1]))
            if service is not None:
                skipped = service.enqueue(db, accepted)
                state["memory_quote_mismatch"] = state.get("memory_quote_mismatch", 0) + skipped
                state["memory_skipped"] = state.get("memory_skipped", 0) + skipped
            db.execute(
                "INSERT INTO chunks VALUES(?,?,?,?,?,?)",
                (uid, start, end, next_scene, speed, MODEL),
            )
            db.execute(
                "UPDATE recordings SET progress=?,scene=?,done=? WHERE id=?",
                (end, next_scene, int(end >= duration), uid),
            )
        if service is not None:
            service.deliver(db, state)
        if state is not None:
            # Publish committed work only, even during long recordings.
            update_counts(db, state, home=home)
            write(home / "status.json", state)
        progress, scene = end, next_scene
    transcript(home, db, uid, title=title)


def transcript(home, db, uid, title="Just Press Record"):
    name, stamp, basis, duration = db.execute(
        "SELECT source,stamp,basis,duration FROM recordings WHERE id=?", (uid,)
    ).fetchone()

    def fmt(value):
        return (
            datetime.fromtimestamp(value / 1000).strftime("%Y-%m-%d %H:%M:%S")
            if value
            else "时间未知"
        )

    rows = [
        f"# {title} · {fmt(stamp)}",
        f"来源 {Path(name).name} · {duration:.1f} 秒 · {basis}",
        f"本地原件 [打开录音](../originals/{uid}{Path(name).suffix.lower()})",
        "逐句时间为模型估计。暂停录音期间的时间可能无法还原。",
        "",
    ]
    for ts, a, b, who, k, text in db.execute(
        "SELECT ts,start,end,speaker,kind,body FROM lines WHERE recording=? ORDER BY start",
        (uid,),
    ):
        rows.append(f"- {fmt(ts)} · +{a:.1f}–{b:.1f}s · {who} · {k}　{text}")
    if len(rows) == 5:
        rows.append("未识别出可保留的沟通内容。")
    out = home / "transcripts"
    out.mkdir(mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        f = Path(tmp) / "report"
        f.write_text("\n\n".join(rows) + "\n")
        f.chmod(0o600)
        os.replace(f, out / (uid + ".md"))


def sync(
    home=HOME, media=native, listener=listen, automatic=False, bridge=None,
    name=NAME, title="Just Press Record",
):
    config = read(home / "settings.json")
    if not config:
        raise RuntimeError("not_bound")
    full = config.get("memoryAccess") == "full"
    if full and bridge is None:
        return {"errors": {"memory_offline": 1}}
    if not full and not first_dream_started(home):
        return {"waiting_for_first_dream": True}
    with (home / "sync.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("busy") from None
        state = read(home / "status.json")
        # Only memoize a failed decode while the exact same file is unchanged.
        # A manual sync always tests again, even when metadata was preserved.
        previous = set(state.get("incomplete_versions", [])) if automatic else set()
        state.update(
            time=int(time.time()),
            waiting=0,
            errors={},
            memory_created=0,
            memory_updated=0,
            memory_skipped=0,
            memory_quote_mismatch=0,
            running=True,
            paused=False,
            incomplete=0,
            incomplete_versions=[],
            incomplete_files=[],
            scanned=0,
        )
        write(home / "status.json", state)

        def error(exc):
            code = (
                str(exc)
                if type(exc) in (RuntimeError, filter_gate.FilterUnavailableError) and re.fullmatch("[a-z_]{1,48}", str(exc))
                else type(exc).__name__
            )
            if code == "paused":
                state["paused"] = True
                return
            state["errors"][code] = state["errors"].get(code, 0) + 1

        try:
            if stopped(home, automatic, name=name):
                raise RuntimeError("paused")
            with contextlib.closing(
                sqlite3.connect(home / "events.sqlite3", timeout=15)
            ) as db:
                db.execute("PRAGMA secure_delete=ON")
                db.executescript(SCHEMA)
                review_transcripts(home, db, name=name, title=title)
                service = None
                if full:

                    def allowed():
                        return (
                            not stopped(home, automatic, name=name)
                            and read(home / "settings.json") == config
                        )

                    service = RecordingMemory(
                        bridge, allowed, config.get("memoryGrant", "")
                    )
                    service.deliver(db, state)
                else:
                    # Revoked access must not leave proposals to apply on a later grant.
                    with db:
                        db.execute("DELETE FROM memory_queue")
                for f in files(Path(config["folder"])):
                    if stopped(home, automatic, name=name):
                        raise RuntimeError("paused")
                    try:
                        state["scanned"] += 1
                        version = source_version(f)
                        outcome = (
                            "incomplete"
                            if version in previous
                            else stage(db, home, f, media)
                        )
                        if outcome == "waiting":
                            state["waiting"] += 1
                        elif outcome == "incomplete":
                            if source_version(f) != version:
                                state["waiting"] += 1
                                continue
                            state["incomplete"] += 1
                            if len(state["incomplete_versions"]) < 256:
                                state["incomplete_versions"].append(version)
                                state["incomplete_files"].append(
                                    hashlib.sha256(str(f).encode()).hexdigest()
                                )
                    except (
                        OSError,
                        RuntimeError,
                        KeyError,
                        ValueError,
                        subprocess.SubprocessError,
                    ) as exc:
                        error(exc)
                # A malformed response cannot trigger a never-ending scheduled replay.
                db.execute(
                    "CREATE TABLE IF NOT EXISTS attention (recording TEXT PRIMARY KEY)"
                )
                if not automatic:
                    with db:
                        db.execute("DELETE FROM attention")
                pending = db.execute(
                    "SELECT id,archive,stamp,duration,progress,scene FROM recordings WHERE done=0 ORDER BY stamp"
                ).fetchall()
                update_counts(db, state, home=home)
                write(home / "status.json", state)
                for row in pending:
                    if db.execute(
                        "SELECT 1 FROM attention WHERE recording=?", (row[0],)
                    ).fetchone():
                        error(RuntimeError("manual_retry"))
                        continue
                    try:
                        process(
                            db,
                            home,
                            row,
                            media,
                            listener,
                            config,
                            automatic,
                            service,
                            state,
                            name=name,
                            title=title,
                        )
                    except filter_gate.FilterUnavailableError:
                        raise
                    except (
                        OSError,
                        RuntimeError,
                        ValueError,
                        TypeError,
                        KeyError,
                        AttributeError,
                        subprocess.SubprocessError,
                    ) as exc:
                        error(exc)
                        if str(exc) not in {
                            "paused",
                            "memory_revoked",
                            "memory_offline",
                            "codex_missing",
                            "astra_unavailable",
                            "wrong_model",
                        }:
                            with db:
                                db.execute(
                                    "INSERT OR IGNORE INTO attention VALUES(?)",
                                    (row[0],),
                                )
                        if str(exc) in {
                            "paused",
                            "memory_revoked",
                            "memory_offline",
                            "codex_missing",
                            "astra_unavailable",
                            "wrong_model",
                        }:
                            break
                for (uid,) in db.execute("SELECT id FROM recordings WHERE done=1"):
                    if not (home / "transcripts" / (uid + ".md")).exists():
                        transcript(home, db, uid, title=title)
                update_counts(db, state, home=home)
        except filter_gate.FilterUnavailableError as exc:
            error(exc)
            raise
        except Exception as exc:  # noqa: BLE001 - only a sanitized category is returned.
            error(exc)
        finally:
            state.update(running=False, time=int(time.time()))
            if (
                not state["paused"]
                and not state["errors"]
                and not state["waiting"]
                and state.get("completed") == state.get("files")
            ):
                # A partial pass must never claim complete coverage.
                if state["incomplete"]:
                    state["last_partial"] = state["time"]
                else:
                    state["last_ok"] = state["time"]
                    state.pop("last_partial", None)
            write(home / "status.json", state)
        if not state["errors"] and not state["paused"]:
            filter_gate.after_sync(name, records=state.get("lines", 0))
        return state


def main(argv, *, name=NAME, home=None, default_folder=None, title="Just Press Record"):
    home = HOME if home is None else home
    default_folder = DEFAULT if default_folder is None else default_folder
    parser = argparse.ArgumentParser(prog=f"jarvis-connect {name}")
    parser.add_argument("action", choices=["probe", "status", "sync", "connect"])
    parser.add_argument("--folder", type=Path)
    parser.add_argument("--confirm-audio", action="store_true")
    parser.add_argument("--automatic", action="store_true")
    parser.add_argument("--speaker-notes")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--memory-hints", action="store_true")
    mode.add_argument("--full-memory", action="store_true")
    parser.add_argument("--memory-service", action="store_true")
    a = parser.parse_args(argv)
    try:
        if a.action == "status":
            obj = read(home / "status.json")
        elif a.action == "probe":
            binding = home / "settings.json"
            target = a.folder or (
                Path(read(binding)["folder"]) if binding.exists() else default_folder
            )
            obj = {"available": sum(1 for _ in files(target))}
        elif a.action == "connect":
            if not a.confirm_audio:
                raise RuntimeError("confirmation_required")
            notes = a.speaker_notes
            if notes is None:
                notes = read(home / "settings.json").get("notes", "")
            obj = configure(
                a.folder or default_folder,
                home=home,
                notes=notes,
                memory=a.memory_hints,
                full_memory=a.full_memory,
            )
        else:
            obj = sync(
                home=home,
                automatic=a.automatic,
                bridge=desktop if a.memory_service else None,
                name=name,
                title=title,
            )
        print(json.dumps(obj))
        return int(bool(obj.get("errors")))
    except Exception as exc:  # noqa: BLE001
        print(json.dumps({"error": type(exc).__name__}), file=os.sys.stderr)
        return 1
