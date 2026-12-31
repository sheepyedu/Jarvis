"""Deterministic duplex timing tests. No devices, model, network or audio files."""
from array import array
import importlib.util
from pathlib import Path
from math import pi, sin
import runpy

src = Path(__file__).resolve().parents[1] / "Resources/JarvisVoice/codex_webrtc.py"
spec = importlib.util.spec_from_file_location("bridge", src)
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)
# A repeatable voiced packet at 24 kHz. An alternating +/- sample is a
# Nyquist-frequency tone, now explicitly tested as a negative control.
pcm = array("h", (round(1500*sin(i*pi/60) + 700*sin(i*pi/20)) for i in range(480))).tobytes()
events = []
bridge.emit = lambda kind, **fields: events.append((kind, fields))


def turn(key, role, text):
    return {"type": "turn.created", "turn": {"role": role, "id": key, "transcript": text}}


def run():
    gate = bridge.DuplexGate()
    gate.playing = True
    for i in range(4):
        gate.listen(pcm, i * .02)
    assert not events
    gate.mute()
    gate.listen(bytes(960), .10)
    assert not events
    print("PASS short taps and mute reset")
    gate = bridge.DuplexGate()
    for i in range(20):
        gate.playing = i >= 10
        gate.listen(pcm, i * .02)
    assert [e[0] for e in events] == ["speech", "barge"]
    gate.remote(turn("u2", "user", "改说"))
    gate.remote(dict(type="output_transcript.added"))
    assert gate.discard(True, .42) and gate.discard(True, .53)
    assert not gate.discard(True, .65)
    assert events[-1][0] == "resumed"
    print("PASS user starts before model, stale RTP rejected despite early data marker")
    gate = bridge.DuplexGate()
    gate.remote(turn("u1", "user", "第一句"))
    gate.silence(1)
    assert gate.discard(True, 1.5)
    assert gate.discard(True, 1.9)
    gate.remote(turn("u2", "user", "第二句"))
    assert gate.discard(True, 2.05)
    assert not gate.discard(True, 2.5)
    gate.silence(3)
    assert not gate.discard(False, 4)
    gate.silence(5)
    for frame in range(1, 501):
        assert gate.discard(True, 5 + frame * .02), "long prior answer restarted"
    gate.remote(turn("u3", "user", "继续"))
    gate.remote(turn("a3", "assistant", "好"))
    assert not gate.discard(True, 15.02)
    print("PASS old phrase with pauses, fresh response and no-transcript recovery")
    events.clear()
    relay = bridge.Bridge({})
    relay.deferred.append(("thread/realtime/transcript/delta", {"delta": "duplicate"}))
    for idx, role in enumerate(["user", "assistant", "user", "assistant"]):
        packet = turn(str(idx), role, "你")
        relay.transcript(packet)
        relay.transcript(packet)
        relay.transcript(dict(type="turn.delta", turn_id="stale", delta="wrong"))
        relay.transcript(dict(type="turn.delta", turn_id=str(idx), delta="好"))
        packet["type"] = "turn.done"
        packet["turn"]["transcript"] = " 你好 "
        relay.transcript(packet)
        relay.transcript(packet)
    relay.stdio_fallback()
    assert len(events) == 12
    for i, (_, event) in enumerate(events):
        assert event["params"]["mediaTurnId"] == str(i // 3)
        assert event["params"].get("delta", event["params"].get("text")) == ["你", "好", "你好"][i % 3]
    print("PASS ordered media transcripts, stale deltas and duplicate stdio/done discarded")
    events.clear()
    relay = bridge.Bridge({})
    relay.deferred.append(("thread/realtime/transcript/done", {"text": "fallback"}))
    relay.stdio_fallback()
    relay.transcript(turn("u1", "user", "duplicate"))
    assert len(events) == 1 and events[0][1]["params"]["text"] == "fallback"
    print("PASS alternate transport has one source of transcripts")
    events.clear()
    relay.tools[1] = "current"
    relay.gate.playing = True
    for _ in range(6):
        relay.input_pcm(pcm)
    assert relay.mic == pcm * 6 and relay.tools == {1: "current"} and relay.gate.closed
    print("PASS interruption keeps microphone RTP, current turn and outstanding tools")


if __name__ == "__main__":
    run()
    gate = Path(__file__).with_name("check-voice-gate.py")
    if gate.is_file():
        runpy.run_path(str(gate), run_name="__main__")
