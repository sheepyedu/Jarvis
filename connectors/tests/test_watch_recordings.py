"""Tests for Apple Watch speech-filtered recordings and exact timeline sidecar ingestion."""

import json
import os
import sqlite3
import time
from pathlib import Path

from oddot_connectors import just_press_record as jpr


def _make_valid_m4a(path: Path) -> None:
    """Minimal structurally valid MP4/M4A top-level atoms (ftyp + moov + mdat)."""
    def atom(kind: bytes, payload: bytes) -> bytes:
        return (len(payload) + 8).to_bytes(4, "big") + kind + payload

    data = atom(b"ftyp", b"M4A \x00\x00\x00\x00M4A isom") + atom(b"moov", b"\x00" * 16) + atom(b"mdat", b"\x11" * 64)
    path.write_bytes(data)


def test_pulse_default_uses_the_configured_watch_container(tmp_path, monkeypatch, capsys):
    from oddot_connectors import oddot_pulse as pulse

    monkeypatch.setenv("HOME", str(tmp_path))
    root = tmp_path / "Library/Application Support/Oddot"
    monkeypatch.setattr(pulse, "HOME", root / "oddot-pulse")
    settings = root / "watch/config-v1.json"
    jpr.write(settings, {"containerID": "iCloud.com.example.oddot.pulse"})
    clips = tmp_path / "Library/Mobile Documents/iCloud~com~example~oddot~pulse/Documents/Recordings"
    clips.mkdir(parents=True)
    _make_valid_m4a(clips / "clip.m4a")
    assert pulse.main(["probe"]) == 0
    assert json.loads(capsys.readouterr().out)["available"] == 1
    assert pulse.main(["connect", "--confirm-audio"]) == 0
    assert jpr.read(pulse.HOME / "settings.json")["folder"] == str(clips.resolve())
    local = tmp_path / "selected" / "Recordings"
    local.mkdir(parents=True)
    jpr.write(settings, {"customDocumentsPath": str(local.parent)})
    assert pulse.recording_folder(pulse.HOME) == local
    assert pulse.main(["connect", "--confirm-audio", "--folder", str(clips)]) == 0
    assert jpr.read(pulse.HOME / "settings.json")["folder"] == str(clips.resolve())


def test_watch_sidecar_exact_timeline_and_savings(tmp_path):
    """Watch speech clips map compacted audio offsets back to exact wall-clock ms via sidecar."""
    folder = tmp_path / "icloud" / "Recordings"
    day = folder / "2026-12-27"
    day.mkdir(parents=True)
    home = tmp_path / "oddot" / "just-press-record"
    home.mkdir(parents=True)
    dreaming = tmp_path / "oddot" / "dreaming"
    dreaming.mkdir(parents=True)
    (dreaming / "initial-v1.json").write_text(json.dumps({"status": "completed"}))

    audio = day / "14-00-00.m4a"
    _make_valid_m4a(audio)
    # Only 10s old (far under legacy 120s wait), should still stage immediately because Watch sidecar + valid M4A exist!
    now = time.time()
    os.utime(audio, (now - 10, now - 10))

    # Scenario: 14:00:00 conversation (0..10s in clip), then 35-minute silence discarded on Watch,
    # then 14:35:00 conversation (10..20s in clip).
    t1_ms = 1_766_815_200_000  # 14:00:00
    t2_ms = t1_ms + 35 * 60 * 1000  # 14:35:00
    sidecar = {
        "version": 1,
        "source": "oddot-watch",
        "sessionId": "watch-sess-1",
        "clipIndex": 1,
        "audioFile": "14-00-00.m4a",
        "startedAtMs": t1_ms,
        "endedAtMs": t2_ms + 10_000,
        "timeZoneIdentifier": "Asia/Shanghai",
        "audioDurationSec": 20.0,
        "segments": [
            {
                "audioStart": 0.0,
                "audioEnd": 10.0,
                "wallStartMs": t1_ms,
                "wallEndMs": t1_ms + 10_000,
                "peakSpeechScore": 0.92,
            },
            {
                "audioStart": 10.0,
                "audioEnd": 20.0,
                "wallStartMs": t2_ms,
                "wallEndMs": t2_ms + 10_000,
                "peakSpeechScore": 0.89,
            },
        ],
        "filter": {
            "mode": "all_clear_speech",
            "sensitivity": "standard",
            "sampleRate": 16000,
            "codec": "aac",
            "monitoredDurationSec": 2110.0,
            "keptDurationSec": 20.0,
            "rejectedSilenceSec": 1800.0,
            "rejectedNoiseSec": 290.0,
            "interruptionCount": 1,
            "routeChangeCount": 0,
        },
    }
    (day / "14-00-00.oddot-audio.json").write_text(json.dumps(sidecar))

    jpr.configure(folder=folder, home=home)

    def fake_media(*args):
        if len(args) == 1:
            return {"duration": 20.0, "created": t2_ms / 1000.0 + 10.0}
        _src, start, end, speed, dst = args
        Path(dst).write_bytes(b"clip")
        return {"rendered": (end - start) / speed}

    def fake_listener(clip, seconds, context, notes, **extra):
        # Playback is 1.5x, so playback 2.0..4.0s => original 3.0..6.0s (segment 1)
        # and playback 8.0..10.0s => original 12.0..15.0s (segment 2, 35 min later!)
        return "dialogue", [
            {"s": 2.0, "e": 4.0, "speaker": "我", "kind": "关键", "text": "我们先定下第一版接口"},
            {"s": 8.0, "e": 10.0, "speaker": "未知1", "kind": "任务", "text": "半小时后发你测试结果"},
        ]

    state = jpr.sync(home=home, media=fake_media, listener=fake_listener)
    assert not state["errors"], state
    assert state["files"] == 1
    assert state["completed"] == 1
    assert state["lines"] == 2
    assert state["watch_clips"] == 1
    assert state["watch_monitored_sec"] == 2110.0
    assert state["watch_kept_sec"] == 20.0

    with sqlite3.connect(home / "events.sqlite3") as db:
        basis = db.execute("SELECT basis FROM recordings").fetchone()[0]
        assert basis == "watch_manifest"
        rows = db.execute("SELECT ts, end_ts, body FROM lines ORDER BY start").fetchall()

    # Line 1: 3.0..6.0s in segment 1 -> t1 + 3000 .. t1 + 6000
    assert rows[0][0] == t1_ms + 3_000
    assert rows[0][1] == t1_ms + 6_000
    # Line 2: 12.0..15.0s -> 2.0..5.0s inside segment 2 -> t2 + 2000 .. t2 + 5000 (NOT t1 + 12000!)
    assert rows[1][0] == t2_ms + 2_000
    assert rows[1][1] == t2_ms + 5_000


def test_watch_sidecar_icloud_stub_waits_for_download(tmp_path):
    """If .oddot-audio.json is still an evicted .icloud stub, wait & request download instead of ignoring it."""
    folder = tmp_path / "icloud" / "Recordings"
    day = folder / "2026-12-27"
    day.mkdir(parents=True)
    home = tmp_path / "oddot" / "just-press-record"
    home.mkdir(parents=True)
    dreaming = tmp_path / "oddot" / "dreaming"
    dreaming.mkdir(parents=True)
    (dreaming / "initial-v1.json").write_text(json.dumps({"status": "completed"}))

    audio = day / "15-10-00.m4a"
    _make_valid_m4a(audio)
    old = time.time() - 300
    os.utime(audio, (old, old))
    # Sidecar not yet downloaded — only `.icloud` stub present
    (day / ".15-10-00.oddot-audio.json.icloud").write_bytes(b"placeholder")

    jpr.configure(folder=folder, home=home)
    downloads = []

    def fake_media(*args):
        if args[0] == "download":
            downloads.append(Path(args[1]))
            return {}
        return {"duration": 10.0}

    state = jpr.sync(home=home, media=fake_media, listener=lambda *a, **k: ("quiet", []))
    assert state["waiting"] == 1
    assert state["files"] == 0
    assert downloads == [day / "15-10-00.oddot-audio.json"]


def test_oddot_pulse_connector_module_end_to_end(tmp_path):
    """Dedicated oddot_pulse connector syncs Watch clips independently under oddot-pulse/."""
    from oddot_connectors import oddot_pulse as pulse

    folder = tmp_path / "icloud" / "Recordings"
    day = folder / "2026-12-27"
    day.mkdir(parents=True)
    home = tmp_path / "oddot" / "oddot-pulse"
    home.mkdir(parents=True)
    dreaming = tmp_path / "oddot" / "dreaming"
    dreaming.mkdir(parents=True)
    (dreaming / "initial-v1.json").write_text(json.dumps({"status": "completed"}))

    audio = day / "18-00-28.m4a"
    _make_valid_m4a(audio)
    now = time.time()
    os.utime(audio, (now - 12, now - 12))
    t0_ms = 1_798_365_628_000
    (day / "18-00-28.oddot-audio.json").write_text(json.dumps({
        "version": 1,
        "source": "oddot-pulse",
        "sessionId": "pulse-e2e",
        "clipIndex": 1,
        "audioFile": "18-00-28.m4a",
        "startedAtMs": t0_ms,
        "endedAtMs": t0_ms + 60_000,
        "audioDurationSec": 60.0,
        "segments": [{"audioStart": 0.0, "audioEnd": 60.0, "wallStartMs": t0_ms, "wallEndMs": t0_ms + 60_000, "peakSpeechScore": 0.94}],
        "filter": {"monitoredDurationSec": 300.0, "keptDurationSec": 60.0, "rejectedSilenceSec": 180.0, "rejectedNoiseSec": 60.0},
    }))

    pulse.configure(folder=folder, home=home)

    def fake_media(*args):
        if len(args) == 1:
            return {"duration": 60.0}
        _src, start, end, speed, dst = args
        Path(dst).write_bytes(b"clip")
        return {"rendered": (end - start) / speed}

    def fake_listener(clip, seconds, context, notes, **extra):
        return "dialogue", [{"s": 2.0, "e": 4.0, "speaker": "我", "kind": "任务", "text": "明天发版前核对一下手表录音"}]

    state = pulse.sync(home=home, media=fake_media, listener=fake_listener)
    assert not state["errors"], state
    assert state["completed"] == 1
    assert state["watch_clips"] == 1
    assert state["watch_monitored_sec"] == 300.0
    assert state["watch_kept_sec"] == 60.0
    md = list((home / "transcripts").glob("*.md"))
    assert len(md) == 1
    assert "# Oddot Pulse ·" in md[0].read_text()
