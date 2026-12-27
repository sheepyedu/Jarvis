"""Real offline ASR regression. Only uses the test speech supplied with the model."""
from pathlib import Path
import argparse
import importlib.util
import json
import wave

import numpy as np
import sherpa_onnx

HERE = Path(__file__).resolve().parent.parent
p = argparse.ArgumentParser()
p.add_argument("--models", required=True, type=Path)
p.add_argument("--script", type=Path, default=HERE/"Resources/JarvisVoice/local_voice.py")
p.add_argument("--baseline", action="store_true")
args = p.parse_args()
spec = importlib.util.spec_from_file_location("voice", args.script)
voice = importlib.util.module_from_spec(spec)
spec.loader.exec_module(voice)
voice.so = sherpa_onnx
listener = voice.Listener(args.models)
rate = 16_000
results = []


def speech(i):
    with wave.open(str(args.models / voice.ZIP / "test_wavs" / f"{i}.wav"), "rb") as f:
        assert f.getframerate() == rate and f.getsampwidth() == 2 and f.getnchannels() == 1
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype="<i2").astype(np.float32)
    hit = np.flatnonzero(np.abs(samples) > max(100, np.max(np.abs(samples))*.04))
    return samples[max(hit[0]-640, 0):hit[-1]+640]


def run(key, audio, want, playback=False, anchors=()):
    listener.reset()
    listener.set_playback(playback)
    listener.play_end = -100
    finals = []
    recognized = []
    def emit(kind, **fields):
        if kind == 'final' and fields['text'].strip():
            recognized.append(fields['text'].strip().casefold())
            finals.append([round((n-len(audio))/rate,3),len(fields['text'].strip())])
    voice.emit = emit
    pcm = np.concatenate([audio, np.zeros(rate*3)]).clip(-32768,32767).astype("<i2")
    for n in range(0, len(pcm), 512):
        listener.feed(pcm[n:n+512].tobytes())
    # Check distinctive words before AND after each pause. A single premature
    # final that drops the second half must not pass on segment count alone.
    kept = all(i < len(recognized) and all(w in recognized[i] for w in both)
               for i, both in enumerate(anchors))
    results.append(dict(case=key, expected=want, segments=len(finals), finals=finals, anchors_kept=kept))
    print(json.dumps(results[-1]),flush=True)


def silence(seconds):
    return np.zeros(round(rate*seconds),dtype=np.float32)


phrases = (("monday", "星期三"), ("第一", "意思"), ("认识", "frequently"), ("第一句", "写上"))
for i in range(4):
    s = speech(i)
    run(f"sample-{i}",s,1,anchors=[phrases[i]])
    # Split at a high-energy point so the inserted pause has a defined duration.
    center = len(s)//2
    cut = center-1600+np.argmax(np.abs(s[center-1600:center+1600]))
    for gap in (.65, 1.05, 1.32):
        run(f"mid-{i}-{gap}",np.r_[s[:cut],silence(gap),s[cut:]],1,anchors=[phrases[i]])
s = speech(1)
run("two-turns",np.r_[s,silence(2.6),speech(2)],2,anchors=phrases[1:3])
run("soft-voice",s*.48,1)
run("echo-guard",s*(240/np.max(np.abs(s))),0,True)
run("silence",silence(2),0)
run("noise",np.random.default_rng(8).normal(0,380,rate*2),0)
run("keys",np.tile(np.r_[np.ones(100)*5800,silence(.33)],6),0)
run("barge",s,1,True)
bad=[r["case"] for r in results if r["expected"] != r["segments"] or not r["anchors_kept"]]
print(json.dumps({"checks":len(results),"failed":bad}))
if bad and not args.baseline:
    raise SystemExit(1)
