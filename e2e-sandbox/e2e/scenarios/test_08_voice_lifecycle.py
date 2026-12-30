"""Manual Local Pulse drains and native transcript replay. No audio devices or external RPCs."""

import ast
import json
from uuid import uuid4

from e2e.ax_driver import APP, ControlError

SCENARIO_ID = "08"
SCENARIO_NAME = "Voice lifecycle, manual playback, native interruptions and permissions"
WORLD_PRESET = "daily-rich"
PCM = "AAA="  # One silent signed PCM16 frame, never sent to a device.


def transcript_protocol(bridge):
    """Select fixtures from the shipped producer, never from whether a test failed."""
    events = set()
    for node in ast.walk(ast.parse(bridge)):
        if (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "emit"
            and node.args
            and isinstance(node.args[0], ast.Constant)
            and node.args[0].value in ("partial", "final")
        ):
            events.add((node.args[0].value, frozenset(k.arg for k in node.keywords)))
    if {kind for kind, _ in events} == {"partial", "final"}:
        if any("playback_id" in keys for _, keys in events):
            return "playback_id"
        if all(keys == {"text"} for _, keys in events):
            return "text"
    raise ValueError("Unrecognized local voice transcript protocol")


def _send(ctx, kind, **fields):
    return ctx.voice_event("injectFixture", {"type": kind, **fields})


def _transcript(ctx, role, text, *, done=True):
    return _send(
        ctx,
        "rpc",
        method="thread/realtime/transcript/" + ("done" if done else "delta"),
        params={"role": role, "text" if done else "delta": text},
    )


def _reject(ctx, name, status, action="injectFixture", **event):
    before = ctx.state()
    try:
        ctx.voice_event(action, event)
    except ControlError as exc:
        ctx.check(name, exc.status == status, exc.status)
    else:
        ctx.check(name, False, "event was accepted")
    after = ctx.state()
    keys = (
        "chatId",
        "voiceActive",
        "voiceMuted",
        "voiceEngine",
        "voicePhase",
        "voiceTurnId",
        "pending",
        "chatEntryCount",
    )
    ctx.check(f"No session mutation • {name}", all(before[k] == after[k] for k in keys))


def _rows(ctx, chat):
    # Inspect only this synthetic world's saved chat. Never stream its body to the report.
    file = ctx.support / "desktop/desk-v1.json"
    if file.resolve() != file or file.stat().st_nlink != 1:
        raise ValueError("Unexpected desk path")
    chats = json.loads(file.read_bytes())["chats"]
    return next((x["entries"] for x in chats if x["id"] == chat), [])


def _local(ctx):
    _reject(ctx, "Call required before fixture input", 409, engine="local", type="speech")
    _reject(ctx, "Mute requires an active call", 409, "toggleMute")
    _reject(ctx, "No implicit fallback for an unknown engine", 400, "start", engine="other")
    _reject(ctx, "Manual playback requires a Boolean", 400, "start", engine="local", manualPlayback="yes")
    state = ctx.voice_event("start", {"engine": "local", "manualPlayback": True})
    chat = state["chatId"]
    ctx.check(
        "Manual Local Pulse starts empty",
        bool(chat)
        and state["voiceEngine"] == "local"
        and state["voicePhase"] == "listening"
        and state["chatEntryCount"] == 0,
    )
    _reject(ctx, "Active engine cannot be swapped in place", 409, "start", engine="codex")
    _reject(ctx, "Malformed base64 is refused", 400, type="pcm", pcm="invalid!")
    _reject(ctx, "Odd PCM byte count is refused", 400, type="pcm", pcm="AA==")
    _reject(ctx, "No local playback without an owning turn", 409, type="pcm", pcm=PCM)
    _reject(ctx, "Missing final transcript is refused", 400, type="final")
    _reject(ctx, "Native-only barge cannot enter Local Pulse", 409, type="barge")
    _send(ctx, "partial", text="请检查")
    ctx.voice_event("toggleMute")
    muted = _send(ctx, "final", text="不应保留的片段")
    ctx.check(
        "Muted local final creates no user row",
        muted["voiceMuted"]
        and muted["pending"] is None
        and muted["voiceTurnId"] is None
        and muted["chatEntryCount"] == 0,
    )
    ctx.voice_event("toggleMute")
    bridge = APP.parents[1] / "Resources/JarvisVoice/local_voice.py"
    protocol = transcript_protocol(bridge.read_text(encoding="utf-8"))
    ctx.metrics["local_transcript_protocol"] = protocol
    earlier = str(uuid4()).upper()
    for index, text in enumerate(("请读一下今天的日程", "请核对一下明天的会议"), 1):
        turn = _send(ctx, "final", text=text)["voiceTurnId"]
        ctx.check(f"Separate local playback token {index}", bool(turn) and turn != earlier)
        ctx.eventually(
            f"Local reply {index} awaits a player callback",
            lambda: ctx.state()["voiceReplyReady"],
            timeout=15,
        )
        stale = _send(ctx, "pcm", pcm=PCM, id=earlier)
        ctx.check(
            f"Late PCM cannot start answer {index}",
            stale["voiceTurnId"] == turn and stale["voicePhase"] != "speaking" and stale["pending"] == chat,
        )
        _send(ctx, "pcm", pcm=PCM, id=turn)
        _send(ctx, "finished", id=turn)
        _reject(ctx, "Numeric drain cannot complete a turn", 400, type="drained", id=0)
        _reject(ctx, "Empty playback ID rejected", 400, type="partial", text="暂停", playback_id=" ")
        _reject(
            ctx, "Numeric interruption cannot act as true", 400, type="final", text="停", interruption=1
        )
        _send(ctx, "drained", id=earlier)
        _send(ctx, "finished", id=earlier)
        if protocol == "playback_id":
            _send(ctx, "partial", text="请暂停", playback_id=earlier)
            _send(ctx, "final", text="停一下", playback_id=earlier, interruption=True)
        held = _send(ctx, "partial", text="嗯")
        ctx.check(
            f"Only current playback can finish answer {index}",
            held["voicePhase"] == "speaking" and held["voiceTurnId"] == turn and held["pending"] == chat,
        )
        if index == 1:
            ctx.screenshot("01-manual-playback", surface="main")
            _send(ctx, "drained", id=turn)
        elif protocol == "text":
            # This bridge emits untagged partial/final text. Its spoken stop
            # goes through bargeIn and an asynchronous return to listening.
            _send(ctx, "partial", text="请暂")
            stopped = _send(ctx, "final", text="停一下")
            ctx.check(
                "Untagged spoken stop interrupts active playback",
                stopped["voicePhase"] == "interrupted" and stopped["pending"] is None,
            )
            ctx.eventually(
                "Untagged stop settles back to listening", lambda: ctx.state()["voicePhase"] == "listening"
            )
        else:
            # A partial can interrupt a completed answer even if no drain arrives.
            _send(ctx, "partial", text="请暂", playback_id=turn)
            _send(ctx, "partial", text="")
            _send(ctx, "final", text="停一下", playback_id=turn, interruption=True)
        after = ctx.state()
        ctx.check(
            f"Playback {index} seals a single pair",
            after["pending"] is None
            and after["voiceTurnId"] is None
            and after["voicePhase"] == "listening"
            and after["chatEntryCount"] == 2 * index
            and after["lastEntryRole"] == "assistant",
        )
        earlier = turn
    ctx.set_permissions(microphone=False)
    state = ctx.state()
    ctx.check("Revocation releases Local Pulse", not state["voiceActive"] and state["voicePhase"] == "idle")
    _reject(ctx, "Revoked microphone rejects buffered input", 403, engine="local", type="speech")
    ctx.set_permissions(microphone=True)
    return chat


def _native(ctx):
    ctx.navigate("jarvis", "chat", newChat=True)
    start = ctx.voice_event("start", {"engine": "codex", "manualPlayback": True})
    chat = start["chatId"]
    ctx.check(
        "Native fixture starts without a backing request",
        start["voiceEngine"] == "codex"
        and start["voicePhase"] == "listening"
        and start["pending"] is None
        and bool(chat),
    )
    _reject(ctx, "Local ASR cannot enter a native call", 409, type="final", text="忽略")
    _reject(
        ctx, "Transcript input cannot invoke tools", 400, type="rpc", method="item/tool/call", params={}
    )
    _reject(
        ctx,
        "Transcript rejects an invalid role",
        400,
        type="rpc",
        method="thread/realtime/transcript/done",
        params={"role": "other", "text": "ignored"},
    )
    _transcript(ctx, "user", "先别", done=False)
    ctx.voice_event("toggleMute")
    muted = _transcript(ctx, "user", "忽略静音期间的转录")
    ctx.check(
        "Muted native transcript leaves the conversation empty",
        muted["voiceMuted"] and muted["chatEntryCount"] == 0 and muted["pending"] is None,
    )
    ctx.voice_event("toggleMute")
    first = _transcript(ctx, "user", "数到三十")["voiceTurnId"]
    _transcript(ctx, "assistant", "一，二", done=False)
    _send(ctx, "pcm", pcm=PCM)
    ctx.voice_event("toggleMute")
    held = _send(ctx, "barge")
    ctx.check("Muted speech cannot barge in", held["voicePhase"] == "speaking" and held["voiceMuted"])
    ctx.voice_event("toggleMute")
    heard = _send(ctx, "speech")
    ctx.check(
        "Raw voice activity does not cancel native playback",
        heard["voicePhase"] == "speaking" and heard["pending"] == chat and bool(first),
    )
    _send(ctx, "barge")
    _send(ctx, "pcm", pcm=PCM)
    fenced = _send(ctx, "finished")
    ctx.check(
        "Barge-in blocks late PCM and completion",
        fenced["voicePhase"] == "listening"
        and fenced["voiceTurnId"] == first
        and fenced["pending"] == chat,
    )
    _transcript(ctx, "user", "改说", done=False)
    _transcript(ctx, "assistant", "一，二，三")
    _send(ctx, "resumed")
    _send(ctx, "pcm", pcm=PCM)
    _transcript(ctx, "assistant", "今天", done=False)
    resumed = _transcript(ctx, "user", "改说今天天气不错")
    second = resumed["voiceTurnId"]
    ctx.check(
        "Late user final preserves the resumed playback",
        resumed["voicePhase"] == "speaking"
        and bool(second)
        and second != first
        and resumed["pending"] == chat,
    )
    _transcript(ctx, "assistant", "今天天气不错")
    _send(ctx, "finished")
    _send(ctx, "finishFixturePlayback", id=second)
    ctx.eventually(
        "Native follow-up returns to listening",
        lambda: ctx.state()["pending"] is None and ctx.state()["voicePhase"] == "listening",
    )
    rows = ctx.eventually(
        "Two native voice pairs persisted exactly once",
        lambda: rows if len(rows := _rows(ctx, chat)) == 4 else None,
    )
    ctx.check(
        "No interrupted transcript bleeds into the next turn",
        [r["text"] for r in rows] == ["数到三十", "一，二", "改说今天天气不错", "今天天气不错"]
        and [r["user"] for r in rows] == [True, False, True, False]
        and rows[1].get("interrupted") is True
        and not rows[3].get("interrupted"),
    )
    ctx.screenshot("02-native-resumed", surface="main", different_from="01-manual-playback")
    _transcript(ctx, "user", "请开始下一段")
    _send(ctx, "pcm", pcm=PCM)
    ctx.set_permissions(microphone=False)
    revoked = ctx.state()
    ctx.check(
        "Revoking the microphone during playback cancels its owning turn",
        not revoked["voiceActive"]
        and not revoked["voiceMuted"]
        and revoked["voicePhase"] == "idle"
        and revoked["pending"] is None
        and revoked["voiceTurnId"] is None,
    )
    _reject(ctx, "Denied native calls cannot resume", 403, "start", engine="codex")
    ctx.set_permissions(microphone=True)
    listening = ctx.voice_event("start", {"engine": "codex"})
    ctx.check(
        "Re-grant starts a clean call in the same chat",
        listening["voicePhase"] == "listening"
        and listening["chatId"] == chat
        and listening["voiceTurnId"] is None,
        {"phase": listening["voicePhase"], "sameChat": listening["chatId"] == chat,
         "hasTurn": listening["voiceTurnId"] is not None},
    )
    ctx.voice_event("stop")
    _reject(
        ctx,
        "Old native stream cannot create a question after hangup",
        409,
        engine="codex",
        type="rpc",
        method="thread/realtime/transcript/done",
        params={"role": "user", "text": "延时输入"},
    )
    return chat


def _rejected_steer_and_hangup(ctx):
    """Reject the follow-up in the CLI and require exactly one intact queued turn."""
    ctx.navigate("jarvis", "chat", newChat=True)
    ctx.set_agent_mode("sim", script=[{"type": "wait", "delayMs": 1800}, "已核对。"], steerAccept=False)
    chat = ctx.voice_event("start", {"engine": "local"})["chatId"]
    cursor = max((r["id"] for r in ctx.sim.json("/v1/events")["events"]), default=0)

    def events():
        return [r for r in ctx.sim.json("/v1/events")["events"] if r["id"] > cursor]

    first, follow = "请核对日程", "请同时核对下周安排"
    _send(ctx, "final", text=first)
    ctx.eventually(
        "Automatic playback owns a live CLI turn",
        lambda: any(e.get("method") == "turn/start" for e in events()),
    )
    _send(ctx, "final", text=follow)
    ctx.eventually(
        "The provider explicitly rejects the follow-up",
        lambda: any(
            e["kind"] == "agent.steer" and e.get("accepted") is False and follow in e.get("text", "")
            for e in events()
        ),
    )
    # The running simulator captured its first script at turn/start. Only later
    # turns should see the replacement, making a dropped or duplicate reply visible.
    ctx.set_agent_mode("sim", script=["下周已核对。"], steerAccept=False)
    ctx.eventually(
        "Automatic playback drains both attempts without external callbacks",
        lambda: ctx.state()["chatEntryCount"] == 4 and ctx.state()["pending"] is None,
        timeout=15,
    )
    entries = ctx.eventually(
        "The automatic pair and queued pair are saved",
        lambda: rows if len(rows := _rows(ctx, chat)) == 4 else None,
    )
    log = events()
    ctx.check(
        "A rejected steer neither drops nor duplicates the follow-up",
        [r["text"] for r in entries] == [first, "已核对。", follow, "下周已核对。"]
        and not any(r.get("interrupted") or r.get("guidance") for r in entries)
        and sum(e.get("method") == "turn/start" for e in log) == 2
        and not any(e.get("method") == "turn/interrupt" for e in log),
    )

    ctx.set_agent_mode("sim", script=[{"type": "wait", "delayMs": 900}, "挂断后的回复。"], steerAccept=True)
    _send(ctx, "final", text="挂断后继续处理")
    detached = ctx.voice_event("stop")
    ctx.check(
        "Hangup detaches rather than discarding a submitted request",
        not detached["voiceActive"] and detached["pending"] == chat,
    )
    ctx.navigate("jarvis", "chat", newChat=True)
    ctx.eventually(
        "The detached answer settles in its originating chat",
        lambda: ctx.state()["pending"] is None and len(_rows(ctx, chat)) == 6,
        timeout=15,
    )
    saved = _rows(ctx, chat)[-1]
    current = ctx.state()
    ctx.check(
        "No delayed reply leaks into the newly opened chat",
        current["chatId"] != chat
        and current["chatEntryCount"] == 0
        and not current["voiceActive"]
        and not saved["user"]
        and not saved.get("interrupted")
        and saved["text"] == "挂断后的回复。",
    )


def run(ctx):
    ctx.set_agent_mode("sim", script=["模拟答复完成。"], fault=None, steerAccept=True)
    ctx.navigate("jarvis", "chat", newChat=True)
    ctx.set_permissions(microphone=True)
    local = _local(ctx)
    native = _native(ctx)
    ctx.check("Local and native histories stay separate", local != native and len(_rows(ctx, local)) == 4)
    _rejected_steer_and_hangup(ctx)
    ctx.metrics.update(
        manual_local_pairs=2,
        automatic_local_pairs=3,
        native_voice_pairs=2,
        audio_path="synthetic PCM and transcript fixtures",
    )
    return ctx.result()
