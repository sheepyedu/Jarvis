"""Local Pulse, injected ASR finals, real agent RPCs and concurrent Home chat."""

import struct
import subprocess
import time
import wave
from pathlib import Path

from e2e.ax_driver import ControlError

SCENARIO_ID = "04"
SCENARIO_NAME = "Voice landing, steering and parallel Home chat"
WORLD_PRESET = "daily-rich"


def _events(ctx):
    return ctx.sim.json("/v1/events")["events"]


def _after(ctx, cursor):
    return [row for row in _events(ctx) if row["id"] > cursor]


def _cursor(ctx):
    return max((row["id"] for row in _events(ctx)), default=0)


def _landing(ctx, shot):
    # Decode using macOS ImageIO through sips. Ignore the sidebar, title bar
    # and mic controls so a black chat pane cannot pass on chrome alone.
    thumbnail = ctx.tmp / "landing.bmp"
    subprocess.run(
        ["/usr/bin/sips", "-z", "128", "192", "-s", "format", "bmp", shot, "--out", thumbnail],
        cwd=ctx.tmp,
        env=ctx.env,
        check=True,
        capture_output=True,
        timeout=8,
    )
    raw = thumbnail.read_bytes()
    offset = struct.unpack_from("<I", raw, 10)[0]
    width, height, _, depth = struct.unpack_from("<iiHH", raw, 18)
    ctx.check(
        "Landing capture decodes to RGB pixels",
        raw[:2] == b"BM" and (width, abs(height)) == (192, 128) and depth in (24, 32),
    )
    shades = []
    for y in range(26, 98):
        for x in range(64, 180):
            i = offset + (y * width + x) * (depth // 8)
            shades.append(max(raw[i : i + 3]))
    shades.sort()
    contrast = shades[-20] - shades[20]
    ctx.metrics["landing_contrast"] = contrast
    ctx.check(
        "Empty voice chat has visible content in the central pane",
        contrast > 12 and shades[-20] > 45,
        contrast,
    )


def _start(ctx):
    ctx.voice_event("start", {"engine": "local"})

    def ready():
        state = ctx.state()
        return state if state["voiceActive"] and state["voicePhase"] == "listening" else None

    return ctx.eventually("Local Pulse is listening", ready)


def _speak(ctx, scenario, text):
    clip = ctx.voice_clip(scenario, text)
    for rate in (16000, 24000):
        fixture = clip["files"][str(rate)]
        path = Path(fixture["path"]).resolve()
        if not path.is_relative_to(ctx.tmp.resolve()):
            raise ValueError("Voice clip escaped the isolated tmp directory")
        with wave.open(str(path), "rb") as audio:
            ctx.check(
                f"{scenario} has a valid {rate} Hz mono PCM fixture",
                (audio.getframerate(), audio.getnchannels(), audio.getsampwidth()) == (rate, 1, 2)
                and audio.getnframes() == fixture["frames"] > 0,
            )
    if scenario in ("noise_knock", "echo"):
        ctx.check(f"{scenario} is rejected before ASR", not clip["events"])
        return ctx.state()
    # Replay the real fixture script. A synthesized final here would hide a missing
    # endpoint or duplicate transcript in the voice bus.
    events = clip["events"]
    ctx.check(
        f"{scenario} emits one ordered transcript",
        [e["type"] for e in events] == ["speech", "partial", "final"]
        and events[-1]["text"] == text
        and events[0]["atMs"] < events[1]["atMs"] < events[2]["atMs"],
    )
    if scenario == "mid_pause":
        ctx.check("The 900ms intra-sentence pause does not split the prompt", events[-1]["atMs"] >= 2900)
    for event in events:
        # Clip IDs identify generated files, not live playback turns.
        packet = dict(event)
        packet.pop("playback_id", None)
        state = ctx.voice_event("injectFixture", packet)
    return state


def _turn_running(state, chat):
    return (
        state["voiceActive"]
        and state["voicePhase"] in ("thinking", "speaking")
        and state["chatId"] == chat
        and state["pending"] == chat
    )


def run(ctx) -> dict:
    ctx.set_agent_mode(
        "sim", script=[{"type": "wait", "delayMs": 18000}, "Ready."], fault=None, steerAccept=True
    )
    ctx.navigate("jarvis", "chat", newChat=True)
    initial = ctx.state()
    ctx.check(
        "New chat has an empty landing",
        initial["section"] == "jarvis"
        and initial["mode"] == "chat"
        and initial["pending"] is None
        and not initial["voiceActive"]
        and initial["chatId"] is None
        and initial["hasConversationContent"] is False,
    )
    ctx.set_permissions(microphone=False)
    try:
        denied = ctx.voice_event("start", {"engine": "local"})
        refused = bool(denied.get("error")) or denied.get("voicePhase") == "error"
    except ControlError as exc:
        refused = exc.status == 403 and "microphone" in exc.body.lower()
    denied_state = ctx.state()
    ctx.check(
        "Denied microphone returns a clean refusal without opening a call",
        refused and not denied_state["voiceActive"] and not denied_state["permissions"]["microphone"],
    )
    ctx.set_permissions(microphone=True)
    listening = _start(ctx)
    chat = listening["chatId"]
    ctx.check(
        "Mic recovery keeps the empty chat in the landing view",
        bool(chat)
        and listening["permissions"]["microphone"]
        and listening["pending"] is None
        and listening["hasConversationContent"] is False
        and listening["chatCount"] <= initial["chatCount"] + 1,
    )
    _landing(ctx, ctx.screenshot("01-empty-voice"))
    cursor = _cursor(ctx)
    _speak(ctx, "normal", "请汇总今天的项目进度")
    ctx.eventually(
        "Voice owns an active agent turn",
        lambda: (
            _turn_running(ctx.state(), chat)
            and any(e.get("method") == "turn/start" for e in _after(ctx, cursor))
        ),
    )
    ctx.check("First voice transcript opens the conversation", ctx.state()["hasConversationContent"] is True)
    ctx.screenshot("02-active-voice")
    _speak(ctx, "noise_knock", "")
    _speak(ctx, "echo", "")
    # Simulate a false-positive ASR separately from VAD rejection.
    ctx.voice_event("injectFixture", {"type": "speech"})
    ctx.voice_event("injectFixture", {"type": "final", "text": "嗯"})
    time.sleep(0.25)
    ctx.check("Noise and filler preserve the same pending turn", _turn_running(ctx.state(), chat))
    followup = "重点看一下跨机器协作"
    _speak(ctx, "steer_followup", followup)
    accepted = ctx.eventually(
        "Mid-turn speech reaches turn/steer and is accepted",
        lambda: next(
            (
                e
                for e in _after(ctx, cursor)
                if e.get("kind") == "agent.steer"
                and e.get("accepted") is True
                and followup in e.get("text", "")
            ),
            None,
        ),
    )
    ctx.metrics["steer_accepted"] = accepted["accepted"]
    ctx.eventually(
        "The accepted steer is persisted as one additional user entry",
        lambda: ctx.state()["chatEntryCount"] == 2 and ctx.state()["lastEntryRole"] == "user",
    )
    stream = _after(ctx, cursor)
    ctx.check(
        "Steering does not interrupt or restart the turn",
        _turn_running(ctx.state(), chat)
        and sum(e.get("method") == "turn/start" for e in stream) == 1
        and not any(e.get("method") == "turn/interrupt" for e in stream),
    )
    stopped = _speak(ctx, "stop_cmd", "停一下")
    ctx.check(
        "Spoken stop interrupts the active answer",
        stopped["voicePhase"] == "interrupted" and stopped["pending"] is None and stopped["voiceActive"],
    )
    ctx.eventually("Voice returns to listening after stop", lambda: ctx.state()["voicePhase"] == "listening")
    ctx.voice_event("stop")
    ctx.eventually("Hang up releases the voice session", lambda: not ctx.state()["voiceActive"])

    background = ctx.send_chat("Keep the Home chat running for the parallel voice test.", new_chat=True)
    pending = background["pending"]
    ctx.check("A different Home chat is running", bool(pending) and pending != chat)
    ctx.navigate("jarvis", "chat", newChat=True)
    parallel = _start(ctx)
    ctx.check(
        "Voice unlocks in a new chat while Home is busy",
        parallel["chatId"] not in (None, pending) and parallel["pending"] == pending,
    )
    _speak(ctx, "mid_pause", "请核对一下明天的安排")
    state = ctx.state()
    ctx.check(
        "Concurrent voice and Home turns keep separate chat IDs",
        state["voiceActive"]
        and state["voicePhase"] in ("thinking", "speaking")
        and state["chatId"] == parallel["chatId"]
        and state["pending"] == pending,
    )
    ctx.screenshot("03-parallel-home")
    interrupted = ctx.voice_event("bargeIn")
    ctx.check(
        "Barge-in leaves the unrelated Home turn pending",
        interrupted["voicePhase"] == "interrupted"
        and interrupted["pending"] == pending
        and interrupted["voiceTurnId"] is None,
    )
    ctx.voice_event("stop")
    ctx.check("Hanging up leaves the Home turn intact", ctx.state()["pending"] == pending)
    return ctx.result()
