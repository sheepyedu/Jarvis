"""Offline 24 kHz playback-gate regression checks. No microphone or installed models."""

from array import array
import importlib.util
from math import pi, sin
from pathlib import Path
from random import Random


def run():
    source = Path(__file__).resolve().parents[1] / "Resources/JarvisVoice/codex_webrtc.py"
    spec = importlib.util.spec_from_file_location("voice_gate", source)
    bridge = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(bridge)
    events = []
    bridge.emit = lambda kind, **fields: events.append(kind)

    def play(data, samples):
        events.clear()
        gate = bridge.DuplexGate()
        gate.playing = True
        for offset in range(0, len(data), 2 * samples):
            packet = data[offset:offset + 2 * samples]
            gate.listen(packet, (offset + len(packet)) / 48000)
        return gate

    rng = Random(103)
    for frame in (
        [0] * 480,
        [1500] * 480,
        [600, -610] * 240,
        [round(4000 * sin(2 * pi * 1000 * i / 24000)) for i in range(480)],
        [0] * 239 + [30000] + [0] * 240,
        [rng.randint(-3000, 3000) for _ in range(480)],
    ):
        gate = play(array("h", frame).tobytes() * 12, 480)
        assert not events and not gate.closed
    print("PASS silence, DC, Nyquist, beep, impulse and broadband noise")

    voice = array("h", (round(1500 * sin(i * pi / 60) + 700 * sin(i * pi / 20))
                        for i in range(480))).tobytes()
    for size in (64, 149, 240, 480, 1344, 2400):
        gate = play(voice * 5, size)
        assert not events and not gate.closed
        gate = play(voice * 12, size)
        assert events == ["speech", "barge"] and gate.closed and not gate.partial
    gate = play(voice * 5 + bytes(960 * 18) + voice * 5, 2400)
    assert not events and not gate.closed
    print("PASS packet-size independent interruption, one barge per turn and pause reset")


if __name__ == "__main__":
    run()
