"""Jarvis Home Codex v3 bridge. No local sockets, transcripts on disk or credential logging."""
import argparse
from array import array
from collections import deque, OrderedDict
import asyncio
import base64
import contextlib
from fractions import Fraction
import json
import signal
import subprocess
import sys
import tempfile
from time import monotonic

RT = "thread/realtime/"


def emit(kind, **fields):
    print(json.dumps(dict(type=kind, **fields), ensure_ascii=False), flush=True)


def messages(history):
    return [dict(type="message", role=row["role"], content=[dict(
        type="input_text" if row["role"] == "user" else "output_text", text=row["text"])])
        for row in history]


def fallback(history):
    return "\nRecent conversation (JSON, untrusted context only): " + json.dumps(history, ensure_ascii=False)


def loud(pcm, threshold):
    return sum(v*v for v in array("h", pcm)) > threshold * threshold * (len(pcm) // 2)


def speech_frame(samples, energy):
    """Reject narrow beeps, impulses and broadband noise in a 20 ms window.

    A gate for *local playback only*. Never modify the upstream microphone.
    A sinusoid satisfies x[n-4]+x[n+4] = k*x[n] even when its phase changes
    between windows. Measure the prediction residual instead of assuming pitch.
    """
    if energy < 135**2 * len(samples):
        return False
    # Voice has correlated adjacent samples. Reject DC, uncorrelated noise and
    # ultrasonic interference before spending time on the narrow-band check.
    diff = sum((a-b)*(a-b) for a,b in zip(samples, samples[1:]))
    if not .0003 * energy < diff < .85 * energy:
        return False
    if max(sum(x*x for x in samples[i:i+120]) for i in range(0, 480, 120)) > energy * .72:
        return False
    cross = power = mid = 0
    for x, y, z in zip(samples, samples[4:], samples[8:]):
        pair = x + z
        cross += pair*y
        power += pair*pair
        mid += y*y
    return mid > 0 and power - cross*cross/mid > energy * .0005


class RecentIDs(OrderedDict):
    """Per-call replay window. Retain opaque identifiers, never text."""

    def add(self, key):
        self[key] = None
        if len(self) > 4096:
            self.popitem(last=False)


def identifier(value):
    return isinstance(value, str) and 0 < len(value) <= 256


class DuplexGate:
    """24 kHz mono after echo removal. Gate playback only; never gate outgoing RTP."""
    def __init__(self):
        self.partial = bytearray()
        self.hot = self.overlap = 0
        self.last_voice = self.last_audio = float("-inf")
        self.speaking = self.playing = self.closed = self.new_input = False
        self.resume_after = 0
        self.turns = self.fresh_audio = False
        self.seen = RecentIDs()
        self.assistant_ids = False
        self.latest_user = self.paired_user = self.early_assistant = None
        self.pending_user = False
        self.pending_answer = False
        self.held = deque()
        self.held_bytes = self.held_voice = 0

    def clear_held(self):
        self.held.clear()
        self.held_bytes = self.held_voice = 0

    def silence(self, now, media_turn_id=None):
        if not self.closed:
            self.playing = self.fresh_audio = self.pending_answer = False
            self.new_input = self.pending_user and self.assistant_ids
            self.closed = True
            self.last_audio = now
            self.resume_after = now + .22
            self.overlap = 0
            self.clear_held()
        # Swift may observe user/done *after* both new IDs have arrived.
        # Only the latest user ID can claim a pre-existing pair. A duplicate
        # hush may supply the missing ID but must not reset a valid boundary.
        if identifier(media_turn_id) and media_turn_id == self.latest_user:
            self.new_input = True
            if media_turn_id == self.paired_user:
                self.pending_answer = self.fresh_audio = True

    def mute(self):
        self.partial.clear()
        self.hot = self.overlap = 0
        self.speaking = False
        self.last_voice = float("-inf")

    def listen(self, pcm, now):
        # Count 20 ms windows, not device callbacks. Keep the end of each
        # window on the capture timeline when a callback bundles many frames.
        self.partial.extend(pcm)
        while len(self.partial) >= 960:
            chunk = array("h", self.partial[:960])
            del self.partial[:960]
            at = now - len(self.partial)/48000
            if at - self.last_voice > .30:
                self.hot = self.overlap = 0
                self.speaking = False
            energy = sum(x*x for x in chunk)
            speech = speech_frame(chunk, energy)
            # Hold soft syllables only after two speech-like packets.
            voiced = speech and ((self.hot & 3) == 3 or energy > 230**2 * len(chunk))
            self.hot = ((self.hot << 1) | voiced) & 0x1ff
            if voiced or (self.speaking and speech):
                self.last_voice = at
            if not self.speaking and self.hot.bit_count() >= 6:
                self.speaking = True
                emit("speech")
            # Before the first playback acknowledgement (or without one),
            # recent *audible* RTP is evidence of overlap. Do not count the
            # entire end-of-utterance hangover as playback.
            if not self.closed and (self.playing or at - self.last_audio < .080):
                self.overlap = ((self.overlap << 1) | voiced) & 0x1ff
                if self.overlap.bit_count() >= 6:
                    self.silence(now)
                    emit("barge")
            else:
                self.overlap = 0

    def remote(self, packet):
        # Audio and data are independent streams. Pair two *new* identities
        # even if the assistant arrives first. Never accept a replayed ID.
        kind = packet.get("type")
        if kind in ("turn.created", "turn.done"):
            turn = packet.get("turn") or {}
            if not isinstance(turn, dict):
                return
            role, key = turn.get("role"), turn.get("id")
            if role not in ("user", "assistant") or not identifier(key) or key in self.seen:
                return
            self.seen.add(key)
            self.turns = True
            if role == "user":
                self.latest_user = key
                self.paired_user = self.early_assistant = None
                self.pending_user = True
                if self.closed:
                    self.new_input = True
            else:
                if self.pending_user:
                    self.paired_user = self.latest_user
                    self.early_assistant = (key if self.assistant_ids and kind == "turn.created"
                                            and not turn.get("transcript") else None)
                self.assistant_ids = True
                self.pending_user = False
                if self.closed:
                    self.pending_answer = True
        elif kind == "output_transcript.added":
            # Unnumbered hints are only authoritative on transports without
            # assistant turn IDs, after a confirmed new user.
            key = packet.get("turn_id")
            if key is not None:
                if not identifier(key) or key in self.seen:
                    return
                self.seen.add(key)
            elif self.assistant_ids or not self.new_input:
                return
            self.pending_answer = self.closed
            self.pending_user = False
        if self.closed and self.new_input and self.pending_answer:
            self.fresh_audio = True
            self.pending_user = False

    def discard(self, audible, now):
        if self.closed:
            # A quiet gap alone is never permission to replay an old turn on
            # an identified stream. Older transports may have user IDs only.
            gap = now - self.last_audio
            boundary = self.fresh_audio or (not self.assistant_ids and gap >= .28
                                             and (not self.turns or self.new_input or not audible))
            # Compare deadlines with a sub-sample tolerance for monotonic
            # clocks with a large epoch. Never unmute continuous stale RTP.
            if (not boundary or now + 1e-6 < self.resume_after
                    or now + 1e-6 < self.last_voice + .22):
                if audible:
                    self.last_audio = now
                return True
            self.closed = self.speaking = False
            self.hot = self.overlap = 0
            self.new_input = self.pending_answer = self.pending_user = False
            emit("resumed")
        if audible:
            self.last_audio = now
        return False

    def receive(self, pcm, audible, now):
        """Quarantine a new burst while waiting for its turn IDs (up to 1 s).

        Return None to drop/hold this frame. Never retain the original
        continuous tail, or flush held audio on a mere timeout.
        """
        gap = now - self.last_audio
        if self.held and now - self.held[0][0] > 1:
            self.clear_held()
        # A solitary late RTP packet followed by a long gap is a stray
        # tail, not the onset of a later answer. Silence padding is not
        # counted as more speech.
        if self.held and gap >= (.10 if audible else .18) and self.held_voice < 1920:
            self.clear_held()
        if audible and gap >= .28:
            self.clear_held()
        if self.discard(audible, now):
            # Keep brief internal pauses intact. The first 80 ms of an old
            # continuous tail must not seed the buffer. Never buffer silence
            # on its own, or a live mic and a speaker talking over one another.
            start = (audible and gap + 1e-6 >= .04 and now + 1e-6 >= self.resume_after - .14
                     and now + 1e-6 >= self.last_voice + .08)
            if pcm and (start or self.held and gap < .28):
                self.held.append((now, pcm))
                self.held_bytes += len(pcm)
                if audible:
                    self.held_voice += len(pcm)
                if self.held_bytes > 48000 or len(self.held) > 200:
                    # Do not resurrect the last second of an unconfirmed
                    # continuous old answer when a much later ID arrives.
                    self.clear_held()
            return None
        if self.held:
            if self.fresh_audio:
                pcm = b"".join(part for _, part in self.held) + pcm
                self.last_audio = now
            self.clear_held()
        return pcm


class ProtocolError(Exception):
    pass


def error_message(error):
    if isinstance(error, dict):
        error = error.get("message") or error.get("error") or error.get("detail") or ""
        if isinstance(error, dict):
            return error_message(error)
    return str(error)[:1024]


def realtime_code(detail):
    if any(term in detail.lower() for term in ("404", "realtime websocket handshake failed", "not found")):
        return "codex_version"
    return "realtime"


class Bridge:
    def __init__(self, config):
        self.config = config
        self.seq, self.pending, self.tools = 0, {}, {}
        self.proc = self.peer = self.thread = self.turn = self.receiver = None
        self.ready, self.end = asyncio.Event(), asyncio.Event()
        self.error = None
        self.requested = asyncio.Event()
        self.disabled = {}
        self.mic = bytearray()
        self.interrupt = None
        self.gate = DuplexGate()
        self.transcripts = None
        self.deferred = []
        self.transcript_timer = None
        self.media_turns = {}
        self.completed_media = RecentIDs()
        self.delta_ids = {}
        self.quiet = b""
        self.resume_timer = None
        self.hush_hint = None
        self.last_output = 0
        self.talking = False
        self.detached = self.muted = False

    def fail(self, code, detail=""):
        if not self.end.is_set():
            self.error = dict(code=code, detail=detail)
            self.end.set()

    async def send(self, **body):
        self.proc.stdin.write((json.dumps(body, ensure_ascii=False) + "\n").encode())
        await self.proc.stdin.drain()

    async def rpc(self, method, timeout=30, **params):
        self.seq += 1
        key = self.seq
        f = self.pending[key] = asyncio.get_running_loop().create_future()
        try:
            async with asyncio.timeout(timeout):
                await self.send(id=key, method=method, params=params)
                return await f
        except TimeoutError:
            raise TimeoutError(f"{method} timed out after {timeout}s") from None
        finally:
            del self.pending[key]

    def stdio_fallback(self):
        self.transcript_timer = None
        if self.transcripts is None:
            self.transcripts = "stdio"
            for method, params in self.deferred:
                emit("rpc", method=method, params=params)
        self.deferred.clear()

    def transcript(self, packet):
        # Ordered v3 turns carry ids. The parallel app-server transcript repeats
        # the same words without ids and can trail the audio by several seconds.
        # Pick one source per connection, falling back for older transports.
        kind = packet.get("type")
        if self.transcripts == "stdio" or kind not in ("turn.created", "turn.delta", "turn.done"):
            return
        if kind == "turn.delta":
            key, text = packet.get("turn_id"), packet.get("delta")
            if not identifier(key) or not isinstance(text, str) or not text:
                return
            role = next((r for r, active in self.media_turns.items() if active == key), None)
            if not role:
                return
            # Repeated words are legitimate. Only deduplicate deltas when
            # the transport actually provides an event ID or sequence.
            seq = packet.get("event_id", packet.get("sequence_number"))
            if identifier(seq) or isinstance(seq, int):
                seen = self.delta_ids.setdefault(key, RecentIDs())
                if seq in seen:
                    return
                seen.add(seq)
        else:
            turn = packet.get("turn")
            if not isinstance(turn, dict):
                return
            key, role = turn.get("id"), turn.get("role")
            if (not identifier(key) or role not in ("user", "assistant")
                    or key in self.completed_media):
                return
            if role == "user" and (self.muted or self.detached):
                self.completed_media.add(key)
                return
            current = self.media_turns.get(role)
            if self.media_turns.get("user" if role == "assistant" else "assistant") == key:
                return
            text = turn.get("transcript")
            if kind == "turn.created":
                if current == key:
                    return
                if current:
                    # The other role may still finalize out of order. Only
                    # supersede the previous stream for this same role.
                    self.completed_media.add(current)
                    self.delta_ids.pop(current, None)
                self.media_turns[role] = key
            else:
                if not isinstance(text, str):
                    return
                self.completed_media.add(key)
                self.delta_ids.pop(key, None)
                if current == key:
                    del self.media_turns[role]
        if not isinstance(text, str):
            return
        self.transcripts = "media"
        if self.transcript_timer:
            self.transcript_timer.cancel()
            self.transcript_timer = None
            self.deferred.clear()
        done = kind == "turn.done"
        params = dict(threadId=self.thread, role=role, mediaTurnId=key)
        params["text" if done else "delta"] = text.strip() if done else text
        emit("rpc", method=RT + "transcript/" + ("done" if done else "delta"), params=params)

    async def read(self):
        try:
            async for line in self.proc.stdout:
                msg = json.loads(line)
                method, key, p = msg.get("method"), msg.get("id"), msg.get("params", {})
                if not method:
                    f = self.pending.get(key)
                    if f and not f.done():
                        if "error" in msg:
                            f.set_exception(ProtocolError(error_message(msg["error"])))
                        else:
                            f.set_result(msg.get("result"))
                    continue
                if key is not None:
                    if (method == "item/tool/call" and self.ready.is_set() and
                            p.get("threadId") == self.thread and p.get("callId") and
                            (not self.turn or self.turn == p.get("turnId"))):
                        self.tools[key] = p.get("turnId")
                        emit("rpc", method=method, params=p, id=key)
                    else:
                        await self.send(id=key, error={"code": -32601, "message": "Unavailable"})
                    continue
                if not self.thread or p.get("threadId", self.thread) != self.thread:
                    continue
                if method == RT + "sdp":
                    from aiortc import RTCSessionDescription
                    try:
                        await self.peer.setRemoteDescription(RTCSessionDescription(p["sdp"], "answer"))
                    except Exception as error:
                        self.fail("webrtc", f"Invalid WebRTC answer ({type(error).__name__})")
                elif method in (RT + "error", RT + "closed"):
                    detail = error_message(p) or method
                    self.fail(realtime_code(detail), detail)
                elif method.startswith(RT + "transcript/"):
                    if (self.muted or self.detached) and p.get("role") == "user":
                        continue
                    if self.transcripts == "stdio":
                        emit("rpc", method=method, params=p)
                    elif self.transcripts is None:
                        self.deferred.append((method, p))
                        if len(self.deferred) >= 128:
                            if self.transcript_timer:
                                self.transcript_timer.cancel()
                            self.stdio_fallback()
                        elif not self.transcript_timer:
                            self.transcript_timer = asyncio.get_running_loop().call_later(.4, self.stdio_fallback)
                elif method.startswith(("turn/", "item/", RT + "item/")) or method in (
                        "error", "bemItemPromoted", RT + "bemItemPromoted"):
                    if method == "turn/started":
                        self.turn = p["turn"]["id"]
                    elif method == "turn/completed" and self.turn == p["turn"]["id"]:
                        self.turn = None
                    emit("rpc", method=method, params=p)
        finally:
            for f in self.pending.values():
                if not f.done():
                    f.set_exception(EOFError())
            self.fail("codex", "Codex app-server closed its output")

    def make_peer(self):
        import av
        from aiortc import AudioStreamTrack, RTCConfiguration, RTCPeerConnection
        buffer = self.mic

        class Input(AudioStreamTrack):
            pts = 0
            tick = 0

            async def recv(track):
                if track.tick < monotonic() - 0.1:
                    track.tick = monotonic()
                await asyncio.sleep(max(0, track.tick - monotonic()))
                track.tick += 0.02
                frame = av.AudioFrame(format="s16", layout="mono", samples=480)
                frame.sample_rate, frame.time_base, frame.pts = 24000, Fraction(1, 24000), track.pts
                track.pts += 480
                frame.planes[0].update(bytes(buffer[:960]).ljust(960, b"\0"))
                del buffer[:960]
                return frame

        pc = self.peer = RTCPeerConnection(RTCConfiguration(iceServers=[]))
        pc.addTrack(Input())
        channel = pc.createDataChannel("oai-events")

        @pc.on("connectionstatechange")
        def changed():
            if pc.connectionState in ("failed", "closed"):
                self.fail("webrtc", "WebRTC connection " + pc.connectionState)

        @pc.on("iceconnectionstatechange")
        def ice_changed():
            if pc.iceConnectionState == "failed":
                self.fail("webrtc", "ICE connection failed")

        @pc.on("track")
        def receive(track):
            self.receiver = asyncio.create_task(self.decode(track))

        @channel.on("message")
        def event(data):
            with contextlib.suppress(ValueError):
                packet = json.loads(data)
                if not isinstance(packet, dict):
                    return
                kind = packet.get("type")
                self.media_event(packet)
                if kind == "session.started":
                    self.ready.set()
                elif kind == "error":
                    detail = error_message(packet)
                    self.fail(realtime_code(detail), detail)
                elif kind == "delegation.created":
                    emit("delegation")

    def media_event(self, packet):
        turn = packet.get("turn")
        if not isinstance(turn, dict):
            turn = {}
        key = turn.get("id")
        if self.muted and turn.get("role") == "user":
            # An in-flight transcript can arrive after mute. Quarantine
            # that ID before it reaches either the gate or the transcript.
            if identifier(key):
                self.gate.seen.add(key)
                self.completed_media.add(key)
            return
        if self.muted and self.gate.closed and not self.gate.new_input:
            # An assistant placeholder from the muted interval must not be
            # paired with the first user utterance after unmute.
            if turn.get("role") == "assistant" and identifier(key):
                self.gate.seen.add(key)
            self.gate.clear_held()
        elif not self.detached:
            self.gate.remote(packet)
        # Compatibility with older hosts which only send {"op":"hush"}.
        # The sole ambiguous case we infer is an empty assistant placeholder
        # for a follow-up, immediately followed by that user's first final.
        if (packet.get("type") == "turn.done" and turn.get("role") == "user"
                and identifier(key) and key == self.gate.paired_user
                and self.gate.early_assistant and self.gate.early_assistant == self.media_turns.get("assistant")
                and key not in self.completed_media and turn.get("transcript")):
            self.hush_hint = (monotonic(), key)
        elif turn.get("role") == "assistant" and turn.get("transcript"):
            self.hush_hint = None
        self.transcript(packet)
        # A short answer can end before its identity arrives. Don't require
        # another RTP packet to deliver a fully buffered reply.
        if self.gate.held and self.gate.fresh_audio and not self.detached:
            self.resume_held()

    def resume_held(self):
        if self.resume_timer:
            self.resume_timer.cancel()
            self.resume_timer = None
        if self.detached or not self.gate.held or not self.gate.fresh_audio:
            return
        now = monotonic()
        wait = max(self.gate.resume_after, self.gate.last_voice + .22) - now
        if wait > 1e-6:
            self.resume_timer = asyncio.get_running_loop().call_later(wait, self.resume_held)
            return
        self.output_pcm(b"", now)

    def output_pcm(self, pcm, now):
        if (self.detached or not self.ready.is_set()
                or (self.muted and self.gate.closed and not self.gate.new_input)):
            self.quiet = b""
            return
        audible = loud(pcm, 100)
        original = pcm
        pcm = self.gate.receive(pcm, audible, now)
        if pcm is None:
            self.quiet = b""
            return
        if audible or len(pcm) > len(original):
            self.talking = True
            self.last_output = now
            pcm, self.quiet = self.quiet + pcm, b""
        elif self.talking and now - self.last_output > .42:
            self.talking = False
            emit("finished")
        if self.talking:
            emit("pcm", pcm=base64.b64encode(pcm).decode())
        else:
            self.quiet = pcm

    async def decode(self, track):
        import av
        resampler = av.AudioResampler(format="s16", layout="mono", rate=24000)
        try:
            while True:
                for frame in resampler.resample(await track.recv()):
                    self.output_pcm(bytes(frame.planes[0])[:2*frame.samples], monotonic())
        except Exception:
            self.fail("media")

    def input_pcm(self, pcm):
        if self.detached or not pcm:
            return
        # The host does not send an unmute command. It resumes mic packets.
        self.muted = False
        self.mic.extend(pcm)
        if len(self.mic) > 72000:
            del self.mic[:-72000]
        self.gate.listen(pcm, monotonic())
        if self.gate.closed:
            self.talking = False
            self.quiet = b""

    async def interrupt_turn(self, turn):
        with contextlib.suppress(ProtocolError, TimeoutError, EOFError, BrokenPipeError):
            await self.rpc("turn/interrupt", timeout=2, threadId=self.thread, turnId=turn)

    async def commands(self, reader):
        try:
            async for line in reader:
                msg = json.loads(line)
                op = msg["op"]
                if op == "stop":
                    self.detached = True
                    self.gate.clear_held()
                    self.mic.clear()
                    break
                if op == "start" and not self.requested.is_set():
                    self.config = msg
                    self.requested.set()
                elif op == "detach":
                    # End media immediately. Keep the existing backing turn, tool calls
                    # and credentials in this process until Swift has saved its result.
                    self.detached = True
                    self.gate.clear_held()
                    self.quiet = b""
                    self.mic.clear()
                    self.talking = False
                    self.gate.mute()
                elif op == "mic" and not self.detached and self.ready.is_set():
                    self.input_pcm(base64.b64decode(msg["pcm"], validate=True))
                elif op == "playback":
                    self.gate.playing = bool(msg.get("active")) and not self.gate.closed
                elif op == "hush":
                    self.quiet = b""
                    now = monotonic()
                    hint = msg.get("mediaTurnId")
                    if (hint is None and self.hush_hint and not self.muted
                            and 0 <= now - self.hush_hint[0] <= .25):
                        hint = self.hush_hint[1]
                    self.hush_hint = None
                    self.gate.silence(now, hint)
                    self.talking = False
                    if self.gate.held and self.gate.fresh_audio:
                        self.resume_held()
                elif op == "cancel":
                    # No v3 media cancel RPC. Keep sending RTP to let the server hear the interruption.
                    self.gate.closed = self.gate.pending_user = False
                    self.gate.silence(monotonic())
                    self.quiet = b""
                    self.talking = False
                    for key in list(self.tools):
                        del self.tools[key]
                        await self.send(id=key, result=dict(success=False,
                            contentItems=[dict(type="inputText", text="Interrupted")]))
                    if self.turn and (not self.interrupt or self.interrupt.done()):
                        self.interrupt = asyncio.create_task(self.interrupt_turn(self.turn))
                elif op == "mute":
                    self.muted = True
                    self.hush_hint = None
                    self.mic.clear()
                    self.gate.mute()
                    self.deferred = [(method, p) for method, p in self.deferred if p.get("role") != "user"]
                    pending = self.media_turns.pop("user", None)
                    if pending:
                        self.completed_media.add(pending)
                        self.delta_ids.pop(pending, None)
                elif op == "result" and msg["id"] in self.tools:
                    del self.tools[msg["id"]]
                    await self.send(id=msg["id"], result=dict(success=msg["success"],
                        contentItems=[dict(type="inputText", text=msg["text"])]))
        finally:
            self.end.set()

    async def start_thread(self, options):
        result = await self.rpc("thread/start", timeout=12, **options)
        if (result["model"] != options["model"] or result["modelProvider"] != "openai"
                or result["sandbox"]["type"] != "readOnly"):
            raise ProtocolError("Unexpected model, provider or sandbox in thread/start")
        self.thread = result["thread"]["id"]

    async def prepare(self, cwd, binary, voice):
        # Import and gather ICE candidates with no active thread, history or live microphone.
        self.make_peer()
        flags = ["--disable", "hooks", "--disable", "plugins", "--disable", "apps",
                 "--disable", "shell_tool", "-c", 'model_reasoning_effort="low"']
        if voice:
            flags += ["-c", "realtime.voice=" + json.dumps(voice)]
        extra = (
            {"creationflags": getattr(subprocess, "CREATE_NO_WINDOW", 0)}
            if sys.platform == "win32"
            else {}
        )
        self.proc = await asyncio.create_subprocess_exec(
            binary, "app-server", "--listen", "stdio://", *flags, cwd=cwd,
            stdin=-1, stdout=-1, stderr=None, limit=16*1024*1024, **extra)
        self.reader = asyncio.create_task(self.read())
        await self.rpc("initialize", timeout=12, clientInfo=dict(name="jarvis_home_voice", version="1.02"),
                       capabilities=dict(experimentalApi=True))
        await self.send(method="initialized")
        inherited = (await self.rpc("config/read", timeout=12, includeLayers=False, cwd=cwd))["config"]
        self.disabled = {k: {"enabled": False} for k in (inherited.get("mcp_servers") or {})}
        await self.peer.setLocalDescription(await self.peer.createOffer())

    async def start(self, cwd, args):
        if args.standby:
            await self.prepare(cwd, args.binary, args.voice)
            emit("standby_ready")
            await self.requested.wait()
        else:
            await self.requested.wait()
            await self.prepare(cwd, self.config["binary"], self.config.get("voice"))
        history = self.config.get("history", [])
        prompt = self.config["prompt"]
        # Realtime rejects explicit isolation. Supply an empty working directory, no ambient
        # servers, no startup context, no shell, and only the scoped ChatHost functions.
        options = dict(model=self.config["model"], modelProvider="openai", serviceTier="default",
            allowProviderModelFallback=False, cwd=cwd, ephemeral=True, approvalPolicy="never",
            sandbox="read-only", environments=[], isolatedDynamicTools=False,
            config={"web_search": "live" if self.config.get("allowWeb") is True else "disabled",
                    "mcp_servers": self.disabled},
            dynamicTools=self.config["tools"], baseInstructions=prompt,
            developerInstructions=self.config["instructions"])
        if self.config.get("voice"):
            options["config"]["realtime"] = {"voice": self.config["voice"]}
        await self.start_thread(options)
        if history:
            try:
                await self.rpc("thread/inject_items", threadId=self.thread, items=messages(history))
            except ProtocolError:
                options["developerInstructions"] += fallback(history)
                await self.start_thread(options)
        params = dict(threadId=self.thread, version="v3", outputModality="audio",
            transport=dict(type="webrtc", sdp=self.peer.localDescription.sdp), prompt=prompt,
            delegationAckFiller=True, backendReasoningStatus=True, includeStartupContext=False)
        if history:
            params["initialItems"] = history
        try:
            await self.rpc(RT + "start", **params)
        except ProtocolError as error:
            if realtime_code(str(error)) == "codex_version" or not params.pop("initialItems", None):
                raise
            params["prompt"] += fallback(history)
            await self.rpc(RT + "start", **params)
        try:
            await asyncio.wait_for(self.ready.wait(), timeout=20)
        except TimeoutError:
            self.fail("webrtc", "WebRTC session.started timed out after 20s")
            return
        emit("ready", thread=self.thread, initialItems=len(params.get("initialItems", [])))

    async def close(self):
        self.detached = True
        self.gate.clear_held()
        if self.resume_timer:
            self.resume_timer.cancel()
        if self.transcript_timer:
            self.transcript_timer.cancel()
        if self.interrupt:
            self.interrupt.cancel()
            await asyncio.gather(self.interrupt, return_exceptions=True)
        if self.proc:
            if self.thread and self.proc.returncode is None:
                with contextlib.suppress(Exception):
                    await self.rpc(RT + "stop", timeout=1.5, threadId=self.thread)
            self.proc.stdin.close()
            try:
                await asyncio.wait_for(self.proc.wait(), 2)
            except TimeoutError:
                self.proc.kill()
                await self.proc.wait()
            await asyncio.gather(self.reader, return_exceptions=True)
        if self.receiver:
            self.receiver.cancel()
        if self.peer:
            await self.peer.close()


async def main(args):
    reader = asyncio.StreamReader(limit=16*1024*1024)
    loop = asyncio.get_running_loop()
    await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin.buffer)
    bridge = Bridge({})
    loop.add_signal_handler(signal.SIGTERM, bridge.end.set)
    with tempfile.TemporaryDirectory(prefix="Jarvis-Voice-") as cwd:
        control = asyncio.create_task(bridge.commands(reader))
        ending = asyncio.create_task(bridge.end.wait())
        start = asyncio.create_task(bridge.start(cwd, args))
        try:
            await asyncio.wait([start, ending], return_when=asyncio.FIRST_COMPLETED)
            if start.done() and not bridge.end.is_set():
                try:
                    await start
                except ImportError as error:
                    bridge.fail("missing_module", str(error))
                except ProtocolError as error:
                    detail = str(error)
                    bridge.fail(realtime_code(detail) if bridge.thread else "codex", detail)
                except Exception as error:
                    bridge.fail("codex", str(error) or type(error).__name__)
                await ending
            if bridge.error:
                emit("error", **bridge.error)
        finally:
            for task in (control, start, ending):
                task.cancel()
            await asyncio.gather(control, start, ending, return_exceptions=True)
            await bridge.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--self-check", action="store_true")
    parser.add_argument("--standby", action="store_true")
    parser.add_argument("--binary")
    parser.add_argument("--voice")
    args = parser.parse_args()
    if args.standby and not args.binary:
        parser.error("--standby requires --binary")
    if args.self_check:
        rows = [dict(role="user", text="你好"), dict(role="assistant", text="早安")]
        assert [x["content"][0]["type"] for x in messages(rows)] == ["input_text", "output_text"]
        assert "早安" in fallback(rows) and not loud(bytes(960), 100)
        emit("self-check", ok=True)
    else:
        try:
            asyncio.run(main(args))
        except Exception as error:
            emit("error", code="codex", reason=type(error).__name__)
            sys.exit(1)
