"""Jarvis Home Codex v3 bridge. No local sockets, transcripts on disk or credential logging."""
import argparse
from array import array
import asyncio
import base64
import contextlib
from fractions import Fraction
import json
import signal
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


class DuplexGate:
    """24 kHz mono after echo removal. Gate playback only; never gate outgoing RTP."""
    def __init__(self):
        self.partial = bytearray()
        self.hot = self.overlap = 0
        self.last_voice = self.last_audio = float("-inf")
        self.speaking = self.playing = self.closed = self.new_input = False
        self.resume_after = 0
        self.turns = self.fresh_audio = False

    def silence(self, now):
        self.playing = self.new_input = self.fresh_audio = False
        self.closed = True
        self.last_audio = now
        self.resume_after = now + .22

    def mute(self):
        self.partial.clear()
        self.hot = self.overlap = 0
        self.speaking = False
        self.last_voice = float("-inf")

    def listen(self, pcm, now):
        # CoreAudio callback sizes vary with the device. Count 20 ms windows,
        # not callbacks, and allow gaps between syllables but reject short clicks.
        if now - self.last_voice > .30:
            self.hot = self.overlap = 0
            self.speaking = False
        self.partial.extend(pcm)
        while len(self.partial) >= 960:
            chunk = self.partial[:960]
            del self.partial[:960]
            self.hot = ((self.hot << 1) | int(loud(chunk, 380))) & 0x1ff
            if self.hot & 1 or (self.speaking and loud(chunk, 230)):
                self.last_voice = now
            if not self.speaking and self.hot.bit_count() >= 6:
                self.speaking = True
                emit("speech")
            # Either side may have started first. Check overlap on every packet.
            if not self.closed and (self.playing or now - self.last_audio < .42):
                self.overlap = ((self.overlap << 1) | (self.hot & 1)) & 0x1ff
                if self.overlap.bit_count() >= 6:
                    self.silence(now)
                    emit("barge")
            else:
                self.overlap = 0

    def remote(self, packet):
        # The v3 data channel can confirm a new turn before stdio transcript/done.
        # Never interpret an assistant transcript as a request to cancel an RPC.
        kind = packet.get("type")
        if kind == "turn.created":
            self.turns = True
            if self.closed and (packet.get("turn") or {}).get("role") == "user":
                self.new_input = True
        if self.new_input and (kind == "output_transcript.added" or (
                kind == "turn.created" and (packet.get("turn") or {}).get("role") == "assistant")):
            self.fresh_audio = True

    def discard(self, audible, now):
        if self.closed:
            # Discard jitter-buffer tail, not the start of the next answer. A
            # quiet boundary also works if the optional data events never arrive.
            gap = now - self.last_audio
            boundary = self.fresh_audio or (gap >= .28 and (not self.turns or self.new_input))
            # Recover from an unrecognized syllable without opening on a short
            # pause in the old answer. Never bypass the minimum tail guard.
            # A long continuously speaking *old* turn is never a new reply.
            # Keep a bounded timeout only for transports without turn events.
            legacy_timeout = not self.turns and now >= self.resume_after + 3
            if now < self.resume_after or now - self.last_voice < .22 or (
                    not boundary and gap < .85 and not legacy_timeout):
                if audible:
                    self.last_audio = now
                return True
            self.closed = False
            emit("resumed")
        if audible:
            self.last_audio = now
        return False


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
        self.media_turn = None
        self.completed_media = []
        self.last_output = 0
        self.talking = False
        self.detached = False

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
            if not self.media_turn or self.media_turn[0] != packet.get("turn_id"):
                return
            key, role = self.media_turn
            text = packet.get("delta")
        else:
            turn = packet.get("turn") or {}
            key, role, text = turn.get("id"), turn.get("role"), turn.get("transcript")
            if not key or role not in ("user", "assistant") or key in self.completed_media:
                return
            if not isinstance(text, str):
                return
            self.transcripts = "media"
            if self.transcript_timer:
                self.transcript_timer.cancel()
                self.transcript_timer = None
                self.deferred.clear()
            if kind == "turn.created":
                if self.media_turn == (key, role):
                    return
                self.media_turn = key, role
            else:
                self.completed_media = self.completed_media[-15:] + [key]
                if self.media_turn == (key, role):
                    self.media_turn = None
        if not isinstance(text, str):
            return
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
                    if self.transcripts == "stdio":
                        emit("rpc", method=method, params=p)
                    elif self.transcripts is None:
                        self.deferred.append((method, p))
                        if not self.transcript_timer:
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
                kind = packet.get("type")
                self.gate.remote(packet)
                self.transcript(packet)
                if kind == "session.started":
                    self.ready.set()
                elif kind == "error":
                    detail = error_message(packet)
                    self.fail(realtime_code(detail), detail)
                elif kind == "delegation.created":
                    emit("delegation")

    async def decode(self, track):
        import av
        resampler = av.AudioResampler(format="s16", layout="mono", rate=24000)
        quiet = b""
        try:
            while True:
                for frame in resampler.resample(await track.recv()):
                    if self.detached or not self.ready.is_set():
                        quiet = b""
                        continue
                    pcm = bytes(frame.planes[0])[:2*frame.samples]
                    audible = loud(pcm, 100)
                    if self.gate.discard(audible, monotonic()):
                        quiet = b""
                        continue
                    if audible:
                        self.talking = True
                        self.last_output = monotonic()
                        pcm, quiet = quiet + pcm, b""
                    elif self.talking and monotonic() - self.last_output > 0.42:
                        self.talking = False
                        emit("finished")
                    if self.talking:
                        emit("pcm", pcm=base64.b64encode(pcm).decode())
                    else:
                        quiet = pcm
        except Exception:
            self.fail("media")

    def input_pcm(self, pcm):
        self.mic.extend(pcm)
        if len(self.mic) > 72000:
            del self.mic[:-72000]
        self.gate.listen(pcm, monotonic())
        if self.gate.closed:
            self.talking = False

    async def interrupt_turn(self, turn):
        with contextlib.suppress(ProtocolError, TimeoutError, EOFError, BrokenPipeError):
            await self.rpc("turn/interrupt", timeout=2, threadId=self.thread, turnId=turn)

    async def commands(self, reader):
        try:
            async for line in reader:
                msg = json.loads(line)
                op = msg["op"]
                if op == "stop":
                    break
                if op == "start" and not self.requested.is_set():
                    self.config = msg
                    self.requested.set()
                elif op == "detach":
                    # End media immediately. Keep the existing backing turn, tool calls
                    # and credentials in this process until Swift has saved its result.
                    self.detached = True
                    self.mic.clear()
                    self.talking = False
                    self.gate.mute()
                elif op == "mic" and not self.detached and self.ready.is_set():
                    self.input_pcm(base64.b64decode(msg["pcm"], validate=True))
                elif op == "playback":
                    self.gate.playing = bool(msg.get("active")) and not self.gate.closed
                elif op == "hush":
                    self.gate.silence(monotonic())
                    self.talking = False
                elif op == "cancel":
                    # No v3 media cancel RPC. Keep sending RTP to let the server hear the interruption.
                    self.gate.silence(monotonic())
                    self.talking = False
                    for key in list(self.tools):
                        del self.tools[key]
                        await self.send(id=key, result=dict(success=False,
                            contentItems=[dict(type="inputText", text="Interrupted")]))
                    if self.turn and (not self.interrupt or self.interrupt.done()):
                        self.interrupt = asyncio.create_task(self.interrupt_turn(self.turn))
                elif op == "mute":
                    self.mic.clear()
                    self.gate.mute()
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
        self.proc = await asyncio.create_subprocess_exec(
            binary, "app-server", "--listen", "stdio://", *flags, cwd=cwd,
            stdin=-1, stdout=-1, stderr=None, limit=16*1024*1024)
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
