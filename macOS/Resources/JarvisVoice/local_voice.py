"""Jarvis Home local speech bridge. JSON lines, PCM16 LE mono in (16 kHz) / out (24 kHz)."""
import argparse
import base64
from collections import deque
import json
import math
import os
from pathlib import Path
import queue
import re
import sys
import threading
from time import monotonic
import unicodedata

ZIP = "sherpa-onnx-x-asr-160ms-streaming-zipformer-transducer-zh-en-int8-2026-06-05"
FILLER = "我帮你查一下。"
WORDS = {"codex": "扣戴克斯", "jarvis": "贾维斯", "dreaming": "追梦整理",
         "macos": "麦克欧艾斯", "github": "吉特哈布", "mcp": "M C P"}
TERMS = re.compile(r"(?<![a-z0-9_])(" + "|".join(WORDS) + r")(?![a-z0-9_])", re.I)
lock = threading.Lock()


def emit(kind, **fields):
    with lock:
        print(json.dumps(dict(type=kind, **fields), ensure_ascii=False), file=wire, flush=True)


def normalize(text):
    text = re.sub(r"\[([^]]+)\]\([^)]+\)", r"\1", text)
    text = re.sub(r"[*#\x60~]+", "", text)
    return TERMS.sub(lambda m: WORDS[m[0].lower()], text).strip()


FRAME_SECONDS = 512 / 16000
BREATH_FRAMES = 22  # ~700 ms
COMMAND_FRAMES = 34  # up to 1.09 s of voiced frames
COMMAND_PLAY_GAP = 14  # 448 ms
COMMAND_IDLE_GAP = 44  # 1.41 s; allow a mid-sentence pause
COMMAND_PREROLL = 6


def interrupt_command(text):
    """Whole utterances only. Never rewrite a homophone or a longer request."""
    # Follow VoiceSession.normalizedSpeech: ignore punctuation and whitespace,
    # but retain other symbols rather than silently turning "st+op" into "stop".
    word = "".join(c for c in text.lower() if not c.isspace() and
                   not unicodedata.category(c).startswith("P"))
    return (word.removeprefix("请") in {
        "停", "停下", "停一下", "停止", "等等", "等一下", "等一等", "暂停",
        "别说了", "先别说了", "打住", "先停一下",
    } or word.removeprefix("please") in {"stop", "holdon", "cancel"})


def hold_frames(text, resumed=False, late=False):
    """Silence budget in real 32ms frames, independent of inference speed."""
    raw = text.strip()
    s = re.sub(r"[\s。，、！？,.!?]+", "", raw).lower()
    if s in {"停止", "停下", "先停一下", "别说了", "停一下", "stop", "cancel"}:
        return 13
    if not s:
        # Streaming ASR may still be waiting for its first chunk of right context.
        return 70
    if s.endswith(("吗", "呢", "吧", "呀", "嘛")) or raw.endswith(("？", "?", "。", "！", "!")):
        return 43
    # A previously resolved repeat must not slow down every later turn end.
    # After a breath, wait on repetitions only if still at the speech frontier.
    repeated = r"(?:([\u3400-\u9fff])\1{2}|([\u3400-\u9fff]{2,4})\2|\b([a-z]{2,})\s+\3\b)"
    if re.search(repeated + ("$" if resumed else ""), raw[-24:], re.I):
        return 70
    if s.endswith(("嗯", "呃", "啊")) or re.search(r"\b(?:um|uh|er|erm)$", raw, re.I):
        return 70
    if s.endswith((
        "查一", "查", "查一下", "帮我", "等一下", "那个", "这个", "然后", "还有",
        "我想", "关于", "觉得", "对", "把", "和", "与", "给", "从", "在", "如果", "因为",
        "所以", "但是", "不过", "就是", "比如", "其实", "我们", "一下", "所有的", "刚才的",
    )) or re.search(r"\b(?:and|or|but|then|about|the)$", raw, re.I):
        return 68
    if late and not resumed:
        return 68
    # Short fragments and unfinished numbers need room for a second breath.
    return 60 if len(s) <= 4 or re.search(r"[0-9零一二三四五六七八九幺点]$", s) else 54


class Listener:
    @staticmethod
    def load_vad(root):
        global np
        import numpy as np
        import onnxruntime as ort
        opts = ort.SessionOptions()
        opts.inter_op_num_threads = opts.intra_op_num_threads = 1
        return ort.InferenceSession(str(root / "silero_vad.onnx"), opts, providers=["CPUExecutionProvider"])

    def __init__(self, root):
        # The recognizer releases the GIL during native initialization. Overlap
        # that work with NumPy/ORT imports; both models must be usable at ready.
        from concurrent.futures import ThreadPoolExecutor
        with ThreadPoolExecutor(max_workers=1) as pool:
            vad = pool.submit(self.load_vad, root)
            self.asr = self.load_asr(root)
            self.vad = vad.result()
        self.playing = False
        self.playback_id = None
        self.play_end = float("-inf")
        self.reset()

    def set_playback(self, active, playback_id=None):
        active = bool(active)
        if self.playing and not active:
            self.play_end = monotonic()
            # Preserve an utterance already heard during playback until its
            # silence gate closes. Echo arriving only after the drain must
            # never be enough to start a new short-command retry.
            eligible = sum(p >= .78 and level >= .007 for _, p, level in self.short_audio)
            self.drain_frames = COMMAND_PLAY_GAP if eligible >= 4 else 0
            if not self.drain_frames:
                self.short_audio.clear()
                self.short_gap = 0
        if active and (not self.playing or self.playback_id != playback_id):
            self.playback_id = playback_id
            if self.stream is None:
                self.hits = 0
                self.pre.clear()
            self.drain_frames = 0
            self.short_audio.clear()
            self.short_gap = 0
        self.playing = active

    @staticmethod
    def load_asr(root):
        path = root / ZIP
        def file(pattern):
            return str(next(path.glob(pattern)))
        return so.OnlineRecognizer.from_transducer(
            tokens=file("tokens.txt"), encoder=file("encoder*.onnx"),
            # This pinned X-ASR model is a Zipformer2. Auto-detection loads the encoder twice.
            decoder=file("decoder*.onnx"), joiner=file("joiner*.onnx"), num_threads=2, model_type="zipformer2")

    def reset(self):
        self.h = self.c = np.zeros((2, 1, 64), np.float32)
        self.frames = self.silence = self.stable = 0
        self.resumed = False
        self.partial = ""
        self.buffer = bytearray()
        # Keep enough onset context for repeated, short attempts to start a
        # word. This does not lower the gate used to interrupt playback.
        self.pre = deque(maxlen=43)
        self.stream = None
        self.hits = 0
        self.announced = False
        self.short_audio = deque(maxlen=COMMAND_PREROLL + COMMAND_FRAMES + COMMAND_IDLE_GAP)
        self.short_gap = 0
        self.drain_frames = 0
        self.interrupting = False
        self.stream_playback_id = None

    def feed(self, data):
        self.buffer.extend(data)
        while len(self.buffer) >= 1024:
            frame = np.frombuffer(self.buffer[:1024], "<i2").astype(np.float32) / 32768
            del self.buffer[:1024]
            self.frame(frame)

    def decode(self, x, final=False):
        self.stream.accept_waveform(16000, x)
        if final:
            self.stream.input_finished()
        while self.asr.is_ready(self.stream):
            self.asr.decode_stream(self.stream)
        return self.asr.get_result(self.stream).strip()

    def short_final(self, x, probability, rms, continuing, guarded):
        # Do not relax the main onset gate. A single word can end before it
        # opens, or get no tokens at all from the streaming decoder. Retry
        # once on a bounded utterance after real silence, never on a prefix
        # of a recognized turn. No partial or speech events for a failed retry.
        draining = self.drain_frames > 0
        if draining:
            self.drain_frames -= 1
        gap = COMMAND_PLAY_GAP if self.playing or draining else COMMAND_IDLE_GAP
        ordinary_turn = self.stream is not None and (self.announced or self.frames >= COMMAND_FRAMES + gap)
        if ordinary_turn or (guarded and not self.playing and not draining):
            self.short_audio.clear()
            self.short_gap = 0
            return ""
        self.short_audio.append((x, probability, rms))
        # Background noise can keep the VAD high after the actual syllable.
        # Use a relative energy drop only on this independent short path.
        loudest = max((level for _, p, level in self.short_audio if p > .78), default=0.)
        self.short_gap = 0 if continuing and rms > loudest * .25 else self.short_gap + 1
        if self.short_gap != gap or len(self.short_audio) < gap + 4:
            return ""
        window = list(self.short_audio)
        parts = window[:-gap]
        self.short_audio.clear()
        # Skip continuous or already truncated speech. Require multiple
        # strong VAD decisions, not just a peak or one energetic frame.
        noise = sorted(level for _, _, level in window[-gap:])[gap // 2]
        floor = max(.007 if guarded or draining else .004, noise * 2.5)
        hits = [i for i, (_, p, level) in enumerate(parts)
                if p >= .78 and level >= floor]
        if (len(hits) < 4 or hits[-1] - hits[0] >= COMMAND_FRAMES or
                max(parts[i][2] for i in hits) < floor * 1.5):
            return ""
        start = max(0, hits[0] - COMMAND_PREROLL)
        clip = np.concatenate([frame for frame, _, _ in window[start:len(parts)+2]])
        peak = np.max(np.abs(clip))
        sound = np.flatnonzero(np.abs(clip) > max(peak * .02, noise * 4.5))
        if not sound.size:
            return ""
        # Keep 40 ms around the sound. When speech starts with packet zero,
        # supply the missing margin so the same word has the same alignment.
        left = max(0, 640 - int(sound[0])) if start == 0 else 0
        right = max(0, int(sound[-1]) + 641 - len(clip))
        clip = clip[max(0, sound[0]-640):sound[-1]+641]
        # This extra context belongs to the isolated retry, never the live clock.
        retry = self.asr.create_stream()
        clip *= min(8., .30 / float(peak))
        retry.accept_waveform(16000, np.pad(clip, (8960 + left, 12800 + right)))
        retry.input_finished()
        while self.asr.is_ready(retry):
            self.asr.decode_stream(retry)
        result = self.asr.get_result(retry).strip()
        return result if interrupt_command(result) else ""

    @staticmethod
    def emit_final(text, interrupting, playback_id):
        fields = {}
        if interrupting and interrupt_command(text):
            fields["interruption"] = True
            if playback_id:
                fields["playback_id"] = playback_id
        emit("final", text=text, **fields)

    def frame(self, x):
        prob, self.h, self.c = self.vad.run(None, dict(x=x[None], h=self.h, c=self.c))
        rms = float(np.sqrt(np.mean(x * x)))
        echo_guard = self.playing or (monotonic() - self.play_end) < 0.45
        prob_threshold = 0.78 if echo_guard else 0.60
        rms_threshold = 0.025 if echo_guard else 0.010
        required_hits = 6 if echo_guard else 4
        voiced = prob.item() > prob_threshold and rms > rms_threshold
        continuing = (prob.item() >= 0.32 and rms > 0.004) or (prob.item() >= 0.68 and rms > 0.002)
        retry_playback = self.playing or self.drain_frames > 0
        command = self.short_final(x, prob.item(), rms, continuing, echo_guard)
        if command:
            was_playing = self.interrupting if self.stream is not None else retry_playback
            origin = self.stream_playback_id if self.stream is not None else self.playback_id
            self.stream = None
            self.pre.clear()
            self.hits = 0
            self.drain_frames = 0
            emit("speech")
            self.emit_final(command, was_playing, origin)
            return
        if self.stream is None:
            self.pre.append((x, voiced if echo_guard else prob.item() > 0.55 and rms > 0.006))
            self.hits = self.hits + 1 if voiced else 0
            if self.hits < required_hits:
                return
            self.hits = self.frames = self.silence = self.stable = 0
            self.partial = ""
            self.announced = False
            self.stream = self.asr.create_stream()
            self.interrupting = echo_guard
            self.stream_playback_id = self.playback_id if echo_guard else None
            self.resumed = False
            # Normally consume just 384 ms. Extend back over *pairs* of
            # speech frames only when separated by short gaps. Never replay
            # quiet far-end audio solely because the buffer is available.
            prior = list(self.pre)
            start = max(0, len(prior) - 12)
            onset = len(prior) - required_hits
            for i in range(onset - 1, 0, -1):
                if onset - i > BREATH_FRAMES:
                    break
                if prior[i][1] and prior[i - 1][1]:
                    onset = i - 1
            if onset < start:
                start = max(0, onset - 8)
            x = np.concatenate([chunk for chunk, _ in prior[start:]])
            self.pre.clear()
        self.frames += 1
        # Use hysteresis: once speech starts, quieter syllables should hold the
        # floor. A click or a high VAD score on zero-padded echo is insufficient.
        if continuing and self.silence >= BREATH_FRAMES:
            self.resumed = True
        self.silence = 0 if continuing else self.silence + 1
        self.stable += 1
        # Keep a blocked initial syllable near its continuation in ASR.
        # Never drop a voiced frame or skip time on the VAD clock.
        padding = (not self.interrupting and not echo_guard and not self.announced and self.silence > 9
                   and self.frames - self.silence <= 6 and np.max(np.abs(x)) < .003)
        text = self.partial if padding else self.decode(x)
        if text and text != self.partial:
            if not self.announced:
                self.announced = True
                emit("speech")
            self.partial = text
            self.stable = 0
            if self.stream_playback_id:
                emit("partial", text=text, playback_id=self.stream_playback_id)
            else:
                emit("partial", text=text)
        # The recognizer can revise its text well after acoustic silence.
        # Long turns prefer a natural gap, with a hard bound on stream state.
        quiet = False
        if self.silence >= 13 and self.stable >= 8:
            # A transcript still changing after a breath suggests a block.
            # Grant extra time on the first such gap, without adding that
            # delay to a normal sentence or to a follow-through after a pause.
            target = (13 if self.interrupting and interrupt_command(self.partial) else
                      hold_frames(self.partial, self.resumed, self.silence - self.stable >= BREATH_FRAMES))
            quiet = self.silence >= target
        long_gap = self.frames >= 1406 and self.silence >= 30 and self.stable >= 8
        if quiet or long_gap or self.frames >= 2812:
            text = self.decode(np.zeros(9600, np.float32), final=True)
            self.stream = None
            if text and not self.announced:
                emit("speech")
            self.announced = False
            if text:
                self.emit_final(text, self.interrupting, self.stream_playback_id)
            elif self.partial:
                emit("partial", text="")


class Speaker:
    def __init__(self, root, speed):
        self.jobs = queue.Queue()
        self.current = None
        self.speed = speed
        self.filler = None
        self.speaker_ready = threading.Event()
        self.error = None
        threading.Thread(target=self.load, args=(root, speed), daemon=True).start()
        threading.Thread(target=self.run, daemon=True).start()

    def load(self, root, speed):
        try:
            self.initialize(root)
            self.filler = (speed, self.render(FILLER, speed))
        except Exception as error:
            self.error = error
            emit("error", code="tts", reason=type(error).__name__)
        finally:
            self.speaker_ready.set()

    def initialize(self, root):
        from scipy.signal import resample_poly
        self.resample = resample_poly
        path = root / "vits-melo-tts-zh_en"
        vits = so.OfflineTtsVitsModelConfig(model=str(path / "model.onnx"),
            tokens=str(path / "tokens.txt"), lexicon=str(path / "lexicon.txt"))
        self.tts = so.OfflineTts(so.OfflineTtsConfig(
            model=so.OfflineTtsModelConfig(vits=vits, num_threads=3), max_num_sentences=1))

    def configure(self, speed):
        if speed != self.speed:
            self.speed = speed
            self.jobs.put(dict(op="config", speed=speed))

    def enqueue(self, msg):
        self.current = msg["id"]
        msg.setdefault("speed", self.speed)
        # The cached acknowledgement can bypass an interrupted, still running ONNX job.
        cached = self.filler
        if msg["op"] == "filler" and cached and cached[0] == self.speed:
            self.play(self.current, cached[1])
        else:
            self.jobs.put(msg)

    def render(self, text, speed):
        samples = self.tts.generate(text, sid=0, speed=max(0.8, min(1.35, speed))).samples
        x = np.asarray(samples, dtype=np.float32)
        if not x.size:
            return b""
        rate = self.tts.sample_rate
        if rate != 24000:
            g = math.gcd(rate, 24000)
            x = self.resample(x, 24000 // g, rate // g)
        hit = np.flatnonzero(np.abs(x) > 0.006)
        if not hit.size:
            return b""
        x = x[max(0, int(hit[0]) - 480):int(hit[-1]) + 1441].copy()
        fade = min(168, len(x))
        x[-fade:] *= np.linspace(1, 0, fade)
        gain = min(3, 0.87 / max(0.001, np.max(np.abs(x))))
        return (np.clip(x * gain, -1, 1) * 32767).astype("<i2").tobytes()

    def play(self, key, pcm):
        for start in range(0, len(pcm), 4800):
            if key != self.current:
                break
            emit("pcm", id=key, pcm=base64.b64encode(pcm[start:start+4800]).decode())

    def run(self):
        try:
            self.speaker_ready.wait()
            if self.error:
                return
            while (job := self.jobs.get()) is not None:
                if job["op"] == "config":
                    speed = job["speed"]
                    if speed == self.speed and self.filler[0] != speed:
                        self.filler = (speed, self.render(FILLER, speed))
                    continue
                key = job["id"]
                if key != self.current:
                    continue
                if job["op"] == "filler":
                    speed = job["speed"]
                    if self.filler[0] != speed:
                        self.filler = (speed, self.render(FILLER, speed))
                    self.play(key, self.filler[1])
                    continue
                if job["op"] == "finish":
                    emit("finished", id=key)
                    continue
                text = normalize(job.get("text", ""))
                if text:
                    self.play(key, self.render(text, job["speed"]))
        except Exception as error:
            self.error = error
            emit("error", code="tts", reason=type(error).__name__)


def run(args):
    global so
    import sherpa_onnx as so
    listener = Listener(args.models_dir)
    emit("ready")
    speaker = Speaker(args.models_dir, args.speed)
    for line in sys.stdin:
        msg = json.loads(line)
        op = msg["op"]
        if op == "stop":
            break
        if op == "mic":
            listener.feed(base64.b64decode(msg["pcm"], validate=True))
        elif op == "config":
            speaker.configure(max(0.8, min(1.35, float(msg["speed"]))))
        elif op == "reset":
            speaker.current = None
            listener.reset()
            if msg.get("ack"):
                emit("reset")
        elif op == "mute":
            listener.reset()
            emit("partial", text="")
        elif op == "playback":
            listener.set_playback(msg.get("active", False), msg.get("id"))
        elif op == "cancel":
            speaker.current = None
            listener.set_playback(False)
            if msg.get("ack"):
                emit("cancelled", id=msg.get("id"))
        elif op in ("speak", "finish", "filler"):
            speaker.enqueue(msg)
    speaker.current = None
    speaker.jobs.put(None)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--self-check", action="store_true")
    parser.add_argument("--speed", type=float, default=1.0)
    parser.add_argument("--models-dir", type=Path, default=Path.home() / "Library/Application Support/Jarvis/voice/local/models")
    args = parser.parse_args()
    # C++ model diagnostics must never mix with the protocol, even on startup.
    wire = os.fdopen(os.dup(1), "w", encoding="utf-8")
    os.dup2(2, 1)
    if args.self_check:
        assert normalize("请用Codex、Jarvis Dreaming macOS GitHub MCP") == "请用扣戴克斯、贾维斯 追梦整理 麦克欧艾斯 吉特哈布 M C P"
        assert normalize("codex123 preCodex") == "codex123 preCodex"
        assert [hold_frames(x) for x in ("", "看看我明天要做什么", "你好吗", "你好", "帮我查一下", "从这个实验中你觉得对我们多智能体")] == [70, 54, 43, 60, 68, 54]
        assert hold_frames("帮我看看看看", resumed=True) == 70
        assert hold_frames("等等等等这个问题", resumed=True) == 54
        assert hold_frames("take take", resumed=True) == 70
        assert hold_frames("继续研究本次问题", late=True) == 68
        assert hold_frames("停一下", late=True) == 13
        assert all(interrupt_command(x) for x in ("停。", "请停止", "等等", "Stop!", "please hold on"))
        assert not any(interrupt_command(x) for x in ("听", "听一下", "停止后继续", "Please stop talking", "st+op"))
        emit("self-check", ok=True)
    else:
        try:
            run(args)
        except Exception as error:
            emit("error", code="local", reason=type(error).__name__)
            sys.exit(1)
