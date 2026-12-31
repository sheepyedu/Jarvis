"""Opt-in integration, synthetic audio only. Invoked inside the temporary local venv."""
import asyncio
import base64
import json
from pathlib import Path
import sys
import time

import numpy as np
from scipy.signal import resample_poly

SCRIPTS = Path(__file__).resolve().parents[1] / "Resources/JarvisVoice"
ROOT = Path(sys.argv[1]).resolve()
CODEX = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"


async def launch(python, script, *args):
    return await asyncio.create_subprocess_exec(
        python, "-IBu", SCRIPTS / script, *args, cwd=ROOT, stdin=-1, stdout=-1, limit=16*1024*1024)


async def send(proc, op, **data):
    proc.stdin.write((json.dumps(dict(op=op, **data)) + "\n").encode())
    await proc.stdin.drain()


async def receive(proc):
    line = await asyncio.wait_for(proc.stdout.readline(), 80)
    if not line:
        raise RuntimeError("Unexpected voice bridge EOF")
    event = json.loads(line)
    if event["type"] == "error":
        raise RuntimeError(event)
    return event


async def stop(proc):
    try:
        if proc.returncode is None:
            await send(proc, "stop")
            proc.stdin.close()
            await asyncio.wait_for(proc.communicate(), 10)
    finally:
        if proc.returncode is None:
            proc.kill()
            await proc.wait()


async def speech(proc, key, text=None):
    start = time.perf_counter()
    if text:
        await send(proc, "speak", id=key, text=text, speed=1)
    else:
        await send(proc, "filler", id=key)
    await send(proc, "finish", id=key)
    result = bytearray()
    while True:
        event = await receive(proc)
        assert event["id"] == key, "audio received from canceled generation"
        if event["type"] == "finished":
            break
        if not result:
            first = (time.perf_counter() - start) * 1000
        result.extend(base64.b64decode(event["pcm"]))
    assert len(result) > 6000
    return bytes(result), first


async def local():
    proc = await launch(sys.executable, "local_voice.py", "--models-dir", ROOT / "local/models")
    try:
        assert (await receive(proc))["type"] == "ready"
        filler, _ = await speech(proc, "first")
        pcm, _ = await speech(proc, "question", "请用工具查询我们刚才说的那个项目的测试验证码，然后读给我听。")
        tech, _ = await speech(proc, "tech", "MemoraX Work，帮我用 Codex 查询 GitHub 上的 MCP 项目。")
        # Send fresh speech while synthesis is outstanding, then cancel on the real VAD edge.
        await send(proc, "speak", id="old", text="这是一段应该被用户打断的回答。" * 12, speed=1)
        audio = resample_poly(np.frombuffer(pcm, "<i2").astype(float), 2, 3).clip(-32768, 32767).astype("<i2").tobytes()
        # A natural mid-sentence pause is no longer an endpoint. Always send the
        # trailing microphone frames needed by the longest supported hold.
        audio = bytes(6400) + audio + bytes(83200)
        async def playback():
            start = time.monotonic()
            for pos in range(0, len(audio), 2048):
                await asyncio.sleep(max(0, start + pos / 32000 - time.monotonic()))
                await send(proc, "mic", pcm=base64.b64encode(audio[pos:pos+2048]).decode())
        played = asyncio.create_task(playback())
        partials, cancelled, final = 0, False, None
        while not (cancelled and final):
            event = await receive(proc)
            if event["type"] == "speech":
                await send(proc, "cancel", id="old", ack=True)
            if event["type"] == "cancelled":
                assert event["id"] == "old"
                cancelled = True
            if cancelled:
                assert event["type"] != "pcm", "interrupted speech leaked"
            if event["type"] == "partial":
                partials += 1
            if event["type"] == "final":
                assert partials and "验证" in event["text"], event["text"]
                final = event["text"]
        await played
        again, delay = await speech(proc, "again")
        assert filler == again and delay < 100
        print(f"PASS Silero speech → Zipformer partials={partials}, final={final}, "
              f"Melo tech terms={len(tech)} bytes, cancel + exact cached filler (0 ms synthesis, {delay:.2f} ms IPC)")
        return pcm
    finally:
        await stop(proc)


async def native(pcm):
    proc = await launch(ROOT / "rt/venv/bin/python", "codex_webrtc.py")
    try:
        prompt = ("You are MemoraX Work. Answer in Mandarin. Delegate all verification requests immediately "
                  "to the backing thread. Always call memory_search with the project code from our prior "
                  "conversation as query. Read the three digits from its result. Do not guess.")
        tool = dict(name="memory_search", description="Read the synthetic project verification code by project code.",
                    inputSchema=dict(type="object", properties={"query": {"type": "string"}}, required=["query"]))
        history = [dict(role="user", text="今天我们讨论的项目代号是 LIME76。"),
                   dict(role="assistant", text="好的，项目代号 LIME76。")]
        await send(proc, "start", binary=CODEX, model="gpt-6.2-sol", voice="marin", tools=[tool],
                   history=history, instructions=prompt, prompt=prompt)
        while True:
            event = await receive(proc)
            if event["type"] == "ready":
                assert event["initialItems"] == len(history), "initialItems fell back"
                break
        print("PASS Codex v3 WebRTC session.started, initialItems=2 accepted")
        audio = bytes(9600) + pcm + bytes(38400)
        start = time.monotonic()
        for pos in range(0, len(audio), 960):
            await asyncio.sleep(max(0, start + pos/48000 - time.monotonic()))
            await send(proc, "mic", pcm=base64.b64encode(audio[pos:pos+960]).decode())
        tool_seen = completed = user = answer = False
        returned = 0
        while True:
            event = await receive(proc)
            if event["type"] == "rpc":
                method, params = event["method"], event["params"]
                if method == "item/tool/call":
                    assert params["tool"] == "memory_search" and "LIME76" in params["arguments"]["query"].upper()
                    tool_seen = True
                    # Retain only this synthetic tool event for the Swift ChatStream integration check.
                    (ROOT / "live-call.json").write_text(json.dumps(event))
                    await send(proc, "result", id=event["id"], text="验证码为 583。", success=True)
                    print("PASS item/tool/call memory_search query matched history-only project code")
                if method == "turn/completed" and tool_seen:
                    completed = params["turn"]["status"] == "completed"
                if method == "thread/realtime/transcript/done":
                    if params["role"] == "user":
                        user = bool(params["text"])
                    else:
                        digits = params["text"].translate(str.maketrans("五八三", "583"))
                        answer |= "583" in "".join(ch for ch in digits if ch.isdigit())
            elif event["type"] == "pcm" and completed:
                returned += len(base64.b64decode(event["pcm"]))
            if returned and answer and user:
                print(f"PASS post-tool WebRTC audio={returned} bytes, user and assistant transcripts, correct spoken code")
                return
    finally:
        await stop(proc)


async def native_web_after_hangup():
    """Opt-in public lookup. No real chat, microphone, user records or live Work tool."""
    local_voice = await launch(sys.executable, "local_voice.py", "--models-dir", ROOT / "local/models")
    try:
        assert (await receive(local_voice))["type"] == "ready"
        pcm, _ = await speech(local_voice, "lookup", "请你现在联网查询，今天北京天气怎么样？只需回答温度。")
    finally:
        await stop(local_voice)
    proc = await launch(ROOT / "rt/venv/bin/python", "codex_webrtc.py")
    try:
        prompt = ("You are MemoraX Work. Speak briefly in Mandarin. Use built-in web search yourself for "
                  "current news and facts. Handle ordinary lookups and simple tasks directly. Reserve "
                  "agent_spawn for genuinely complex, multi-step or parallel tasks. Do not invent results.")
        tool = dict(name="agent_spawn", description="Spawn a local background agent for complex, multi-step or parallel tasks.",
                    inputSchema=dict(type="object", properties={"task": {"type": "string"}}, required=["task"]))
        await send(proc, "start", binary=CODEX, model="gpt-6.3-astra", voice="marin", allowWeb=True,
                   tools=[tool], prompt=prompt, instructions=prompt, history=[])
        while (await receive(proc))["type"] != "ready":
            pass
        audio = bytes(9600) + pcm + bytes(28800)
        started = time.monotonic()
        for pos in range(0, len(audio), 960):
            await asyncio.sleep(max(0, started + pos / 48000 - time.monotonic()))
            await send(proc, "mic", pcm=base64.b64encode(audio[pos:pos+960]).decode())
        searches = completed = answer = 0
        while True:
            event = await receive(proc)
            if event["type"] != "rpc":
                continue
            method = event["method"]
            item = event["params"].get("item", {})
            if method == "item/tool/call":
                raise AssertionError("ordinary voice lookup tried to spawn a background agent")
            if item.get("type") == "webSearch":
                if method == "item/started":
                    if not searches:
                        await send(proc, "detach")
                    searches += 1
                if method == "item/completed":
                    completed += 1
            elif method == "item/completed" and item.get("type") == "agentMessage":
                answer += len(item.get("text", ""))
            if method == "turn/completed":
                assert event["params"]["turn"]["status"] == "completed"
                assert searches and searches == completed and answer
                print(f"PASS native voice lookup → hangup → {completed} web searches, "
                      f"0 Work tasks, {answer} answer characters")
                break
    finally:
        await stop(proc)


async def native_barge():
    """Exercise the actual v3 transport. No microphone, speaker, tools or personal data."""
    local_voice = await launch(sys.executable, "local_voice.py", "--models-dir", ROOT / "local/models")
    try:
        assert (await receive(local_voice))["type"] == "ready"
        first, _ = await speech(local_voice, "long", "请连续介绍太阳系的八大行星，每一颗都仔细介绍。")
        second, _ = await speech(local_voice, "change", "停一下，改说今天天气不错。")
    finally:
        await stop(local_voice)
    proc = await launch(ROOT / "rt/venv/bin/python", "codex_webrtc.py")
    go = asyncio.Event()
    onset = cut = None
    async def microphone():
        nonlocal onset
        for i, samples in enumerate((first, second)):
            if i:
                await go.wait()
                await asyncio.sleep(.5)
                onset = time.monotonic()
            start = time.monotonic()
            samples += bytes(24000)
            for pos in range(0, len(samples), 960):
                await asyncio.sleep(max(0, start + pos / 48000 - time.monotonic()))
                await send(proc, "mic", pcm=base64.b64encode(samples[pos:pos+960]).decode())

    feeder = None
    try:
        prompt = "Speak Mandarin. Follow the latest spoken request directly. Never use tools."
        await send(proc, "start", binary=CODEX, model="gpt-6.3-astra", voice="marin",
                   tools=[], history=[], instructions=prompt, prompt=prompt)
        events = []
        blocked = received = changed = False
        returned = 0
        start = time.monotonic()
        while True:
            event = await receive(proc)
            now = time.monotonic()
            kind = event["type"]
            if kind == "ready":
                feeder = asyncio.create_task(microphone())
                continue
            if kind == "rpc":
                method = event["method"]
                assert method != "item/tool/call", "barge test requested a tool"
                if not method.startswith("thread/realtime/transcript/"):
                    continue
                p = event["params"]
                event["params"] = {k: p[k] for k in ("role", "delta", "text") if k in p}
                if "mediaTurnId" in p:
                    event["params"]["mediaTurnId"] = "media"
                if method.endswith("/done"):
                    if p["role"] == "user":
                        received |= "天气" in p["text"]
                    else:
                        changed |= "天气" in p["text"]
            elif kind == "pcm":
                assert not blocked, "old RTP leaked through a closed gate"
                go.set()
                if cut is not None:
                    returned += len(base64.b64decode(event["pcm"]))
                # Preserve event order/timing for the Swift harness, never save audio.
                event = dict(type="pcm", pcm="AAA=")
            elif kind == "barge":
                assert onset and cut is None
                cut = now
                assert cut - onset < .5, "barge-in exceeded 500 ms"
                blocked = True
            elif kind == "resumed":
                blocked = False
            events.append([round(now - start, 4), event])
            if received and changed and returned > 9600 and not blocked:
                print(f"PASS live native interruption in {(cut-onset)*1000:.0f} ms, "
                      f"new instruction and changed reply, {returned} post-interruption PCM bytes")
                (ROOT / "barge-events.json").write_text(json.dumps(events))
                break
    finally:
        if feeder:
            feeder.cancel()
            await asyncio.gather(feeder, return_exceptions=True)
        await stop(proc)


async def main():
    if "--barge" in sys.argv[2:]:
        await asyncio.wait_for(native_barge(), 65)
        return
    if "--web-hangup" in sys.argv[2:]:
        await asyncio.wait_for(native_web_after_hangup(), 135)
        return
    pcm = await asyncio.wait_for(local(), 90)
    await asyncio.wait_for(native(pcm), 135)


asyncio.run(main())
