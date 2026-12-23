"""Audio tests run offline, with no user home, Codex account or audio service."""

import hashlib
import json
import os
import sqlite3
from datetime import datetime
from pathlib import Path

import pytest

from jarvis_connectors import just_press_record as audio
from jarvis_connectors.just_press_record.listener import parse


@pytest.fixture
def dirs(tmp_path):
    src = tmp_path / "recordings" / "2026-12-18" / "18-41-44.m4a"
    src.parent.mkdir(parents=True)
    src.write_bytes(b"original")
    os.utime(src, (1000, 1000))
    home = tmp_path / "data"
    audio.configure(src.parent.parent, home, "confirmed")
    audio.write(home.parent / "dreaming/initial-v1.json", {"status": "completed"})
    return home, src


def renderer(windows, duration):
    def media(file, *args):
        if not args:
            return {"duration": duration, "created": 946684900}
        a, b, rate, clip = args
        assert rate == 1.5
        windows.append((a, b))
        clip.write_bytes(b"clip")
        return {"rendered": (b - a) / rate}

    return media


def line(at, body):
    return {"s": at, "e": at + 1, "speaker": "未知1", "kind": "任务", "text": body}


def test_time_coverage_context_overlap_and_idempotence(dirs):
    home, src = dirs
    windows = []

    def hear(clip, duration, context, notes):
        assert clip.is_file() and notes == "confirmed"
        if not context:
            return "dialogue", [line(399, "交接")]
        assert context[0]["text"] == "交接"
        if len(context) == 1:
            return "meeting", [line(39, "交接"), line(41, "新内容")]
        return "quiet", []

    report = audio.sync(home, renderer(windows, 1234), hear)
    assert not report["errors"] and report["completed"] == 1 and report["lines"] == 2
    assert windows == [(0, 600), (540, 1020), (960, 1200), (1140, 1234)]
    with sqlite3.connect(home / "events.sqlite3") as db:
        stamp = int(datetime(2026, 12, 18, 18, 41, 44).timestamp() * 1000)
        assert db.execute("SELECT start,ts FROM lines ORDER BY start").fetchall() == [
            (598.5, stamp + 598500),
            (601.5, stamp + 601500),
        ]
        assert db.execute("SELECT DISTINCT model FROM chunks").fetchall() == [
            ("gpt-6.3-astra",)
        ]
    dest = next((home / "originals").iterdir())
    assert dest.read_bytes() == src.read_bytes()
    assert "新内容" in next((home / "transcripts").iterdir()).read_text()
    windows.clear()
    assert audio.sync(home, renderer(windows, 1234), hear)["lines"] == 2
    assert not windows


def test_resume_after_three_bad_responses_and_pause(dirs):
    home, _src = dirs
    attempts = []
    windows = []

    def fail(clip, duration, *args):
        if duration == 400:
            return "solo", []
        attempts.append(1)
        raise RuntimeError("incomplete_audio")

    result = audio.sync(home, renderer(windows, 1400), fail)
    assert result["completed"] == 0 and len(attempts) == 3
    assert result["errors"] == {"incomplete_audio": 1}
    assert audio.sync(home, renderer(windows, 1400), fail, automatic=True)[
        "errors"
    ] == {"manual_retry": 1}
    assert len(attempts) == 3
    (home / "disabled").touch()
    paused = audio.sync(home, renderer(windows, 1400), fail)
    assert paused["paused"] and not paused["errors"] and "last_ok" not in paused
    (home / "disabled").unlink()
    windows.clear()
    result = audio.sync(home, renderer(windows, 1400), lambda *a: ("quiet", []))
    assert (
        result["completed"] == 1
        and result["segments"] == 2
        and windows == [(540, 1400)]
    )


def test_scope_stability_and_unknown_time(dirs):
    home, src = dirs
    (src.parent / "linked.m4a").symlink_to(src)
    (src.parent.parent / "not-a-day").mkdir()
    (src.parent.parent / "not-a-day" / "hidden.wav").touch()
    (src.parent / "draft.wav").touch()
    assert audio.sync(home, renderer([], 5), lambda *a: ("quiet", []))["waiting"] == 1
    assert audio.clock(Path("renamed.m4a"), {}) == (None, "unknown")
    assert audio.clock(
        Path("renamed.m4a"), {"created": 1700000000, "duration": 30}
    ) == (1699999970, "estimated_end_minus_duration")
    assert audio.main(["connect"]) == 1


@pytest.mark.parametrize(
    "bad",
    [
        {"complete": False},
        {"complete": True, "scene": "meeting", "lines": [line(-1, "X")]},
        {"complete": True, "scene": "solo", "lines": [line(23, "X")]},
        {
            "complete": True,
            "scene": "unknown",
            "lines": [{**line(1, "X"), "speaker": ""}],
        },
    ],
)
def test_bad_replies(bad):
    with pytest.raises(RuntimeError):
        parse(json.dumps(bad), 20)


def test_skip_only_broken_container_and_retry_changed_file(dirs):
    home, src = dirs
    bad = src.with_name("20-03-00.m4a")
    bad.write_bytes(b"\x00\x00\x00\x0cftypM4A " + b"\x00\x00\x00\x10mdat12345678")
    os.utime(bad, (1000, 1000))
    rejected = []
    render = renderer([], 50)

    def media(file, *args):
        if not args and file.read_bytes()[4:8] == b"ftyp":
            rejected.append(1)
            raise RuntimeError("media_unavailable")
        return render(file, *args)

    def hear(*args):
        return "dialogue", [line(0, "ok")]

    before = bad.read_bytes()
    state = audio.sync(home, media, hear)
    assert state["completed"] == state["lines"] == 1
    assert state["incomplete"] == 1 and state["scanned"] == 2 and not state["errors"]
    assert "last_partial" in state and "last_ok" not in state
    assert state["incomplete_files"] == [hashlib.sha256(str(bad).encode()).hexdigest()]
    assert bad.name not in json.dumps(state) and bad.read_bytes() == before
    assert audio.sync(home, media, hear, automatic=True)["incomplete"] == 1
    assert len(rejected) == 1
    assert audio.sync(home, media, hear)["incomplete"] == 1
    assert len(rejected) == 2
    bad.write_bytes(b"restored original")
    os.utime(bad, (1000, 1000))
    fixed = audio.sync(home, media, hear, automatic=True)
    assert not fixed["errors"] and fixed["completed"] == 2 and not fixed["incomplete"]
    assert "last_ok" in fixed and "last_partial" not in fixed
    assert not fixed["incomplete_files"] and not fixed["incomplete_versions"]


def test_container_atoms_and_unrelated_decoder_errors(dirs):
    home, src = dirs
    ftyp = b"\x00\x00\x00\x0cftypM4A "
    large = b"\x00\x00\x00\x01moov" + (16).to_bytes(8, "big")
    src.write_bytes(ftyp + large + b"\x00\x00\x00\x00mdatdata")
    os.utime(src, (1000, 1000))
    assert not audio.incomplete_container(src)

    def reject(*args):
        raise RuntimeError("media_unavailable")

    report = audio.sync(home, reject, reject)
    assert report["errors"] == {"media_unavailable": 1} and not report["incomplete"]
    for suffix in (
        b"",
        large[:-2],
        b"\x00\x00\x00\x10mdatmoov",
        b"\x00\x00\x00\x07moov",
    ):
        src.write_bytes(ftyp + suffix)
        assert audio.incomplete_container(src)


def test_probe_explicit_binding_precedes_default(dirs, monkeypatch, capsys):
    home, src = dirs
    monkeypatch.setattr(audio, "HOME", home)
    monkeypatch.setattr(audio, "DEFAULT", src.parent.parent)
    custom = home / "custom"
    custom.mkdir()
    audio.configure(custom, home)
    assert audio.main(["probe"]) == 0
    assert json.loads(capsys.readouterr().out) == {"available": 0}
    custom.rmdir()
    assert audio.main(["probe"]) == 1
    assert not capsys.readouterr().out
    (home / "settings.json").unlink()
    assert audio.main(["probe"]) == 0
    assert json.loads(capsys.readouterr().out) == {"available": 1}


def test_gate_and_readonly_memory(dirs):
    home, _ = dirs
    progress = home.parent / "dreaming/initial-v1.json"
    progress.unlink()

    def unexpected(*args):
        pytest.fail("Media or model opened before First Dream")

    assert audio.sync(home, unexpected, unexpected) == {"waiting_for_first_dream": True}
    assert not (home / "events.sqlite3").exists()
    audio.write(progress, {"status": "running"})
    assert not audio.first_dream_started(home)
    audio.write(progress.parent / "setup-v1.json", {"stage": "authorized"})
    assert audio.first_dream_started(home)
    memory = home.parent / "memory/library-v1.json"
    row = {
        "title": "Project Astra",
        "body": "spelling hint",
        "category": "projects",
        "isPrivate": False,
    }
    audio.write(memory, [row, dict(row, isPrivate=True), dict(row, frozenAt=100)])
    assert audio.memory_hints(home, "Astra") == []
    audio.write(
        home / "settings.json",
        dict(audio.read(home / "settings.json"), memoryHints=True),
    )
    lookup = lambda term: audio.memory_hints(home, term)
    assert lookup("Astra") == [{"title": "Project Astra", "hint": "spelling hint"}]
    from jarvis_connectors.just_press_record.listener import tool_result

    args = {"threadId": "t", "tool": "memory_lookup", "arguments": {"query": "Astra"}}
    assert tool_result(args, lookup, "t")["success"]
    with pytest.raises(RuntimeError):
        tool_result(dict(args, tool="shell"), lookup, "t")
    with pytest.raises(RuntimeError):
        tool_result(args, lookup, "other")
    audio.write(memory, [])
    assert lookup("Astra") == []


def memory_binding(home, source):
    audio.configure(source.parent.parent, home, full_memory=True)
    (home.parent / "dreaming/initial-v1.json").unlink()


def memory_bridge(request):
    if request["op"] == "tools":
        keys = ["memory_get", "memory_create", "memory_update"]
        return {"tools": [{"name": name} for name in keys]}
    if request["op"] == "validate":
        return {"ok": True}
    if request["op"] == "read":
        return {"id": "fixture", "revision": "origin"}
    return {"ok": True, "created": True, "changed": True}


def propose(service, title="摘要"):
    return service.invoke(
        "memory_create",
        {
            "title": title,
            "category": "projects",
            "body": "开始下一阶段。",
            "quote": "开始下一阶段",
        },
    )


def test_full_service_runs_independently_and_commits_after_transcription(dirs):
    home, source = dirs
    memory_binding(home, source)
    calls = []

    def bridge(request):
        if request["op"] == "commit":
            with sqlite3.connect(home / "events.sqlite3") as db:
                assert db.execute("SELECT count(*) FROM lines").fetchone()[0] == 1
                assert (
                    db.execute("SELECT count(*) FROM memory_queue").fetchone()[0] == 1
                )
            calls.append(request["token"])
        return memory_bridge(request)

    def hear(*args, service):
        assert propose(service)["status"] == "staged"
        assert propose(service)["status"] == "staged"
        assert not calls
        return "dialogue", [line(1, "开始下一阶段。")]

    result = audio.sync(home, renderer([], 18), hear, bridge=bridge)
    assert result["completed"] == result["memory_created"] == len(calls) == 1
    assert (
        audio.sync(home, renderer([], 18), hear, bridge=bridge)["memory_created"] == 0
    )
    assert len(calls) == 1


def test_clip_retry_unheard_content_and_pause_do_not_write(dirs):
    home, source = dirs
    memory_binding(home, source)
    sent, attempts = [], []

    def bridge(req):
        if req["op"] == "commit":
            sent.append(req)
        return memory_bridge(req)

    def hear(*args, service):
        attempts.append(1)
        if len(attempts) == 1:
            propose(service, "未完成")
            raise RuntimeError("incomplete_audio")
        service.invoke(
            "memory_create",
            {
                "category": "projects",
                "title": "错误",
                "body": "没有此事",
                "quote": "没有听到",
            },
        )
        return "solo", [line(1, "开始下一阶段。")]

    result = audio.sync(home, renderer([], 18), hear, bridge=bridge)
    assert not sent and len(attempts) == 2
    assert result["memory_skipped"] == 1 and result["completed"] == 1
    assert result["memory_quote_mismatch"] == 1
    (home / "disabled").touch()
    before = audio.read(home / "status.json")["last_ok"]
    paused = audio.sync(home, renderer([], 18), hear, bridge=bridge)
    assert paused["paused"] and not paused["errors"] and paused["last_ok"] == before


def test_memory_revocation_while_listening_stops_uncommitted_changes(dirs):
    home, source = dirs
    memory_binding(home, source)

    def hear(*args, service):
        propose(service)
        audio.configure(source.parent.parent, home)
        return "solo", [line(1, "开始下一阶段。")]

    result = audio.sync(home, renderer([], 18), hear, bridge=memory_bridge)
    assert result["errors"] == {"memory_revoked": 1}
    assert result["memory_created"] == result["completed"] == 0


def test_outbox_recovers_without_sending_audio_twice(dirs):
    home, source = dirs
    memory_binding(home, source)
    turns, tokens = [], []

    def hear(*args, service):
        turns.append(1)
        propose(service)
        return "solo", [line(1, "开始下一阶段。")]

    def bridge(req):
        if req["op"] == "commit":
            tokens.append(req["token"])
            if len(tokens) == 1:
                return {"error": "memory_offline"}
        return memory_bridge(req)

    result = audio.sync(home, renderer([], 18), hear, bridge=bridge)
    assert result["errors"] == {"memory_offline": 1}
    assert (
        audio.sync(home, renderer([], 18), hear, bridge=bridge)["memory_created"] == 1
    )
    assert len(tokens) == 2 and tokens[0] == tokens[1] and len(turns) == 1


def test_unapproved_host_and_malformed_requests(dirs):
    from jarvis_connectors.just_press_record.listener import tool_result
    from jarvis_connectors.just_press_record.memory import RecordingMemory

    home, source = dirs
    memory_binding(home, source)
    assert audio.sync(home, renderer([], 18))["errors"] == {"memory_offline": 1}
    service = RecordingMemory(memory_bridge, lambda: True)
    for thread, name in [
        ("other", "memory_get"),
        ("t", "shell"),
        ("t", "memory_delete"),
    ]:
        with pytest.raises(RuntimeError, match="unexpected_tool"):
            tool_result(
                {"threadId": thread, "tool": name, "arguments": {}}, None, "t", service
            )
    assert (
        service.invoke("memory_update", {"id": "fixture", "quote": "x"})["error"]
        == "read_first"
    )
    assert (
        service.invoke("memory_create", {"title": "title"})["error"] == "quote_required"
    )


def test_expired_grant_does_not_flush_old_queue(dirs):
    home, source = dirs
    memory_binding(home, source)
    committed = []

    def fail(req):
        if req["op"] == "commit":
            committed.append(req["token"])
            return {"error": "memory_offline"}
        return memory_bridge(req)

    def hear(*args, service):
        propose(service)
        return "solo", [line(1, "开始下一阶段。")]

    assert audio.sync(home, renderer([], 18), hear, bridge=fail)["errors"]
    audio.configure(source.parent.parent, home, full_memory=True)
    result = audio.sync(home, renderer([], 18), hear, bridge=fail)
    assert (
        result["memory_skipped"] == 1 and not result["errors"] and len(committed) == 1
    )


def test_app_server_wire_protocol_for_memory_grant(dirs, monkeypatch):
    from jarvis_connectors.just_press_record import listener

    home, source = dirs
    memory_binding(home, source)
    fake = home / "test-codex"
    fake.write_text("""#!/usr/bin/env python3
import json, sys
def take():
    return json.loads(sys.stdin.readline())
def give(**packet):
    print(json.dumps(packet),flush=True)
assert "features.shell_tool=false" in sys.argv
assert take()["method"]=="initialize"
give(id=1,result={})
assert take()["method"]=="initialized"
start=take()["params"]
assert start["ephemeral"] and start["sandbox"]=="read-only"
assert {t["name"] for t in start["dynamicTools"]}=={"memory_get","memory_create","memory_update"}
give(id=2,result={"model":"gpt-6.3-astra","thread":{"id":"t"}})
turn=take()["params"]
assert turn["input"][1]["type"]=="localAudio"
assert "memory_update" in turn["input"][0]["text"]
give(id=3,result={})
def call(tool,args):
    give(id=19,method="item/tool/call",params={"tool":tool,"threadId":"t","arguments":args})
    reply=take()
    assert reply["id"]==19 and reply["result"]["success"]
    return json.loads(reply["result"]["contentItems"][0]["text"])
assert call("memory_get", {"id":"fixture"})["revision"]=="origin"
assert call("memory_update",{"id":"fixture","appendBody":"核对新版","quote":"核对新版"})["status"]=="staged"
payload={"complete":True,"scene":"solo","lines":[{"s":0,"e":1,"text":"请核对新版。","speaker":"我","kind":"任务"}]}
give(method="item/completed",params={"threadId":"t","item":{"type":"agentMessage","text":json.dumps(payload)}})
give(method="turn/completed",params={"threadId":"t","turn":{"status":"completed"}})
""")
    fake.chmod(0o700)
    monkeypatch.setattr(listener, "codex", lambda: fake)

    def transport(request):
        if request["op"] == "commit":
            return {"ok": True, "created": False, "changed": True}
        return memory_bridge(request)

    state = audio.sync(home, renderer([], 18), bridge=transport)
    assert (
        not state["errors"] and state["completed"] == 1 and state["memory_updated"] == 1
    )


def test_live_checkpoint_pause_and_resume(dirs):
    home, _ = dirs
    windows = []

    def hear(*args):
        state = audio.read(home / "status.json")
        assert state["running"] and not state["paused"] and state["files"] == 1
        if len(windows) == 2:
            assert state["segments"] == 1 and state["lines"] == 1
            (home / "paused").touch()
        return "solo", [line(0, "checkpoint")]

    paused = audio.sync(home, renderer(windows, 1400), hear, automatic=True)
    assert paused["paused"] and not paused["running"] and not paused["errors"]
    assert paused["segments"] == 1 and "last_ok" not in paused
    (home / "paused").unlink()
    windows.clear()
    resumed = audio.sync(home, renderer(windows, 1400), lambda *args: ("solo", []), automatic=True)
    assert not resumed["paused"] and resumed["completed"] == 1
    assert resumed["segments"] == 2 and resumed["last_ok"] and not resumed["errors"]
    assert windows == [(540, 1400)]
