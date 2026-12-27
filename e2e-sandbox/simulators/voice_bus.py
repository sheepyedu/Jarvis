"""Deterministic PCM stimuli and VoiceSession events. Tones carry no ASR claim."""

import base64
import io
import json
import math
import os
import selectors
import struct
import subprocess
import time
import uuid
import wave
from pathlib import Path

from . import ROOT, local_path, private_write

# Each pair is a start and audible length in milliseconds, followed by 1.2 s silence.
SEGMENTS = {
    "normal": [(0, 1200)],
    "mid_pause": [(0, 1000), (1900, 1000)],
    "noise_knock": [(0, 64)],
    "echo": [(0, 1200)],
    "stop_cmd": [(0, 384)],
    "steer_followup": [(0, 1056)],
}
TEXT = {
    "normal": "请查一下今天的安排",
    "mid_pause": "帮我查一下明天的日程",
    "stop_cmd": "停一下",
    "steer_followup": "补充一下，只看明天上午的安排",
}
RATES = (16000, 24000)


def pcm(scenario, rate):
    if type(rate) is not int or rate not in RATES or scenario not in SEGMENTS:
        raise ValueError("unsupported scenario or sample rate")
    segments = SEGMENTS[scenario]
    total_ms = sum(segments[-1]) + 1200
    samples = bytearray(total_ms * rate // 1000 * 2)
    for start, length in segments:
        first = start * rate // 1000
        for i in range(length * rate // 1000):
            t = i / rate
            if scenario == "noise_knock":
                amplitude = 0.91 * math.exp(-55 * t) * math.cos(math.tau * 837 * t)
            else:
                f = math.tau * 172 * t + 2.1 * math.sin(math.tau * 2.3 * t)
                envelope = min(1, 50 * t, 50 * (length / 1000 - t))
                envelope *= 0.76 + 0.24 * math.sin(math.tau * 4.1 * t)
                tone = math.sin(f) + 0.35 * math.sin(2 * f) + 0.19 * math.sin(5 * f)
                amplitude = envelope * tone * (0.004 if scenario == "echo" else 0.33)
            struct.pack_into("<h", samples, 2 * (first + i), round(amplitude * 32767))
    return bytes(samples)


def wav_bytes(data, rate):
    output = io.BytesIO()
    with wave.open(output, "wb") as audio:
        audio.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        audio.writeframes(data)
    return output.getvalue()


def mock_vad(data, rate, playback=False):
    """32 ms RMS onset and hysteresis, with a one-second endpoint hangover."""
    step = rate * 32 // 1000
    hits = quiet = 0
    active = False
    events = []
    for offset in range(0, len(data) - step * 2 + 1, step * 2):
        samples = struct.unpack_from(f"<{step}h", data, offset)
        level = math.sqrt(sum(x * x for x in samples) / step) / 32768
        ms = (offset // 2 + step) * 1000 // rate
        if not active:
            hits = hits + 1 if level > (0.025 if playback else 0.010) else 0
            if hits >= (6 if playback else 4):
                events.append({"type": "speech", "atMs": ms})
                active, quiet = True, 0
        else:
            quiet = quiet + 1 if level < 0.004 else 0
            if quiet >= 32:
                events.append({"type": "final", "atMs": ms})
                active, hits = False, 0
    return events


class VoiceBus:
    def __init__(self, world_dir):
        self.world = world_dir
        self.last = None

    def status(self):
        return {"scenarios": list(SEGMENTS), "sampleRates": list(RATES), "last": self.last}

    def clip(self, scenario, text="", sampleRate=16000):
        if (
            not isinstance(scenario, str)
            or scenario not in SEGMENTS
            or type(sampleRate) is not int
            or sampleRate not in RATES
            or not isinstance(text, str)
        ):
            raise ValueError("invalid clip")
        text = text or TEXT.get(scenario, "")
        key = uuid.uuid4().hex
        folder = local_path(self.world, "tmp", "voice", key)
        files = {}
        for rate in RATES:
            data = pcm(scenario, rate)
            path = folder / f"{scenario}-{rate}.wav"
            private_write(path, wav_bytes(data, rate))
            private_write(path.with_suffix(".pcm"), data)
            files[str(rate)] = {
                "path": str(path),
                "pcmPath": str(path.with_suffix(".pcm")),
                "sampleRate": rate,
                "frames": len(data) // 2,
            }
            if rate == sampleRate:
                selected = data
        playback = scenario in ("echo", "stop_cmd", "steer_followup")
        script = []
        for event in mock_vad(selected, sampleRate, playback):
            if event["type"] == "speech":
                script.extend(
                    [
                        event,
                        {
                            "type": "partial",
                            "atMs": event["atMs"] + 100,
                            "text": text[: max(1, len(text) // 2)],
                        },
                    ]
                )
            else:
                event["text"] = text
                if scenario == "stop_cmd":
                    # The clip UUID is not VoiceSession's live playback token.
                    event["interruption"] = True
                script.append(event)
        meta = dict(
            id=key,
            scenario=scenario,
            text=text,
            playback=playback,
            playback_id=key if playback else None,
            channels=1,
            bitsPerSample=16,
            durationSec=len(selected) / (2 * sampleRate),
            events=script,
            files=files,
            **files[str(sampleRate)],
        )
        self.last = {k: meta[k] for k in ("scenario", "sampleRate", "durationSec", "path")}
        return meta


def smoke_local_voice(clip, local_dir=None, timeout=30):
    """Feed fixture PCM into the installed JSONL bridge, never open an audio device."""
    folder = Path(local_dir) if local_dir else Path.home() / "Library/Application Support/Jarvis/voice/local"
    python, models = folder / "venv/bin/python", folder / "models"
    if not python.is_file() or not models.is_dir():
        return {"available": False}
    script = ROOT / "macOS/Resources/JarvisVoice/local_voice.py"
    data = Path(clip["files"]["16000"]["pcmPath"]).read_bytes()
    key = clip["id"]
    start = time.monotonic()
    command = [str(python), "-IBu", str(script), "--models-dir", str(models)]
    proc = subprocess.Popen(
        command,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        cwd=Path(clip["path"]).parent,
    )
    pending = bytearray()
    observed = []

    def send(op, **params):
        proc.stdin.write(json.dumps(dict(op=op, **params)).encode() + b"\n")
        proc.stdin.flush()

    def receive():
        while b"\n" not in pending:
            if not poll.select(max(0, timeout - (time.monotonic() - start))):
                raise TimeoutError("local_voice timed out")
            chunk = os.read(proc.stdout.fileno(), 65536)
            if not chunk:
                raise EOFError("local_voice closed stdout")
            pending.extend(chunk)
        end = pending.index(b"\n")
        obj = json.loads(pending[:end])
        del pending[: end + 1]
        observed.append(obj["type"])
        if obj["type"] == "error":
            raise RuntimeError(obj.get("reason", "voice error"))
        return obj

    with proc, selectors.DefaultSelector() as poll:
        try:
            poll.register(proc.stdout, selectors.EVENT_READ)
            if receive()["type"] != "ready":
                raise RuntimeError("expected ready")
            send("playback", active=clip["playback"], id=key)
            for i in range(0, len(data), 3200):
                send("mic", pcm=base64.b64encode(data[i : i + 3200]).decode())
            send("reset", ack=True)
            while receive()["type"] != "reset":
                pass
            send("playback", active=False)
            send("filler", id=key)
            send("finish", id=key)
            output = 0
            while True:
                packet = receive()
                if packet["type"] == "finished" and packet.get("id") == key:
                    break
                if packet["type"] == "pcm" and packet.get("id") == key:
                    output += len(base64.b64decode(packet["pcm"], validate=True))
            send("stop")
            if proc.wait(timeout=5) or not output:
                raise RuntimeError("speaker did not complete")
            return {
                "available": True,
                "events": observed,
                "mic16kBytes": len(data),
                "speaker24kBytes": output,
            }
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
