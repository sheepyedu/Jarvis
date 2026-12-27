"""Offline Mandarin endpoint regression with opt-in, locally supplied AS-70 samples.

The public Zenodo sample ZIP must be supplied separately. Only anonymous scores
are written to stdout. This test does not contact a server or open a microphone.
"""
import argparse
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import wave
import zipfile

import numpy as np
import sherpa_onnx


# Official AS-70 sample ZIP (https://doi.org/10.5281/zenodo.12738201).
SHA256 = "ca97c759594735fd9242325442ea4b2f5e53c673c2e977b9c9e3934356e80526"
# File, silence insertion point, original gap (estimated by VAD, in seconds)
# and distinctive words heard on either side. No sample audio bundled.
CASES = [
    ("command_0088", 3.20, .80, "北京", "来"),
    ("command_0095", .71, .35, "导航", "店"),
    ("command_0331", 2.35, 1.25, "播放", "八戒"),
    ("conversation_A_0085", 6., .74, "深圳", "不错"),
    ("conversation_A_0153", 1.50, .90, "因为", "工资"),
    ("conversation_A_0620", 4.68, 1.47, "小学", "英语"),
]
RATE = 16000


def wav(archive, filename):
    with wave.open(io.BytesIO(archive.read(filename + ".wav")), "rb") as src:
        assert src.getframerate() == RATE and src.getsampwidth() == 2 and src.getnchannels() == 1
        return np.frombuffer(src.readframes(src.getnframes()), "<i2")


def test(listener, voice, scenario, name, pcm, anchors, *, playback=False, expected=1):
    listener.reset()
    listener.set_playback(playback)
    listener.play_end = -100
    finals, speech = [], []

    def event(kind, **props):
        if kind == "final" and props["text"].strip():
            finals.append((props["text"], round((n + 512 - len(pcm)) / RATE, 3)))
        elif kind == "speech":
            speech.append(n)

    voice.emit = event
    frames = np.r_[pcm, np.zeros(3 * RATE)].clip(-32768, 32767).astype("<i2")
    for n in range(0, len(frames), 512):
        listener.feed(frames[n:n+512].tobytes())
    marks = [any(w in phrase for phrase, _ in finals) for w in anchors]
    count_ok = len(finals) == expected and len(speech) == expected
    row = dict(case=name, scenario=scenario, expected=expected, finals=len(finals),
               starts=len(speech), endpoint_ok=count_ok, anchors=marks,
               lag_s=finals[-1][1] if finals else None,
               passed=count_ok and all(marks))
    print(json.dumps(row), flush=True)
    return row


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--models", required=True, type=Path)
    parser.add_argument("--samples", required=True, type=Path)
    parser.add_argument("--script", type=Path, default=Path(__file__).resolve().parents[1]/"Resources/JarvisVoice/local_voice.py")
    parser.add_argument("--baseline", action="store_true")
    parser.add_argument("--acoustics", action="store_true",
                        help="Run the separate fixed-noise and quiet-barge challenge only")
    args = parser.parse_args()
    if args.samples.stat().st_size > 2_000_000 or hashlib.sha256(args.samples.read_bytes()).hexdigest() != SHA256:
        raise SystemExit("Use the original Samples_AS-70.zip from Zenodo record 12738201")
    spec = importlib.util.spec_from_file_location("voice", args.script)
    voice = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(voice)
    voice.so = sherpa_onnx
    listener = voice.Listener(args.models)
    result = []
    with zipfile.ZipFile(args.samples) as archive:
        if args.acoustics:
            # A separate challenge. Do not tune the recognizer to these words.
            rng = np.random.default_rng(69)
            for name, split, estimated_gap, opening, end in CASES:
                audio = wav(archive, name)
                i = round(split * RATE)
                stretch = np.r_[audio[:i], np.zeros(round((1.62-estimated_gap)*RATE)), audio[i:]]
                noisy = .72*stretch + rng.normal(0, 16, len(stretch))
                result.append(test(listener, voice, "1.62s+noise", name, noisy, [opening, end]))
                result.append(test(listener, voice, "gated-barge", name, .77*audio, [opening, end], playback=True))
            print(json.dumps(dict(cases=len(result), endpoint=sum(r["endpoint_ok"] for r in result),
                                  passed=sum(r["passed"] for r in result))))
            if not args.baseline and any(not r["passed"] for r in result):
                raise SystemExit(1)
            return
        for name, split, estimated_gap, opening, end in CASES:
            audio = wav(archive, name)
            for scenario, gain in (("raw", 1), ("soft", .40), ("barge", 1), ("verySoft", .16), ("echo", .003)):
                echo = scenario == "echo"
                result.append(test(listener, voice, scenario, name, audio*gain, [] if echo else [opening, end],
                                   playback=echo or scenario=="barge", expected=0 if echo else 1))
            for target in (1.76, 2.08):
                i = round(split * RATE)
                stretch = np.r_[audio[:i], np.zeros(round((target-estimated_gap)*RATE)), audio[i:]]
                result.append(test(listener, voice, f"gap{target}", name, stretch, [opening, end]))
        # Truly separate requests must not be merged by longer hangover times.
        two = np.r_[wav(archive, CASES[2][0]), np.zeros(3 * RATE), wav(archive, CASES[5][0])]
        result.append(test(listener, voice, "separate", "commands", two, ["播放", "英语"], expected=2))
    # Extreme synthetic sensitivity checks are retained in the log, including
    # failures. Do not treat these as natural hesitations or exact-word tests.
    key = [r for r in result if r["scenario"] in {"raw", "soft", "barge", "echo", "separate"}]
    bad = [r for r in key if not r["passed"]]
    print(json.dumps(dict(cases=len(result), control_count=len(key), control_failed=len(bad),
                          all_failed=sum(not r["passed"] for r in result))))
    if not args.baseline and any(not r["passed"] for r in result):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
