"""Windows pipe adapter for Jarvis Codex WebRTC and the shared local ONNX engine."""

import argparse
import asyncio
import contextlib
import json
import os
import runpy
import sys
import tempfile
import threading
from pathlib import Path

SERVICES = Path(__file__).resolve().parent
DEV_VOICE_RESOURCES = (SERVICES / "../../macOS/Resources/JarvisVoice").resolve()
sys.path.insert(0, str(SERVICES))
if DEV_VOICE_RESOURCES.is_dir() and str(DEV_VOICE_RESOURCES) not in sys.path:
    sys.path.append(str(DEV_VOICE_RESOURCES))


class InputLines:
    """ProactorEventLoop cannot attach an inherited anonymous pipe on Windows.

    Keep the reader daemon separate from asyncio's executor so shutdown is not
    blocked on stdin after a remote close. Backpressure caps queued microphone data.
    """

    def __init__(self, stream):
        self.loop = asyncio.get_running_loop()
        self.lines = asyncio.Queue(maxsize=64)
        self.done = threading.Event()
        self.reader = threading.Thread(target=self.read, args=(stream,), daemon=True)
        self.reader.start()

    def read(self, stream):
        try:
            while not self.done.is_set():
                line = stream.readline(8 * 1024 * 1024)
                if not line or not line.endswith(b"\n"):
                    break
                self.enqueue(line)
        finally:
            self.enqueue(None)

    def enqueue(self, line):
        if self.done.is_set():
            return
        with contextlib.suppress(Exception):
            asyncio.run_coroutine_threadsafe(self.lines.put(line), self.loop).result()

    def __aiter__(self):
        return self

    async def __anext__(self):
        line = await self.lines.get()
        if line is None:
            raise StopAsyncIteration
        return line


async def codex(args):
    from codex_webrtc import Bridge, ProtocolError, emit, realtime_code

    reader = InputLines(os.fdopen(os.dup(0), "rb", buffering=65536))
    bridge = Bridge({})
    with tempfile.TemporaryDirectory(
        dir=args.root, prefix="rtc-", ignore_cleanup_errors=True
    ) as cwd:
        control = asyncio.create_task(bridge.commands(reader))
        ending = asyncio.create_task(bridge.end.wait())
        start = asyncio.create_task(bridge.start(cwd, args))
        try:
            await asyncio.wait([start, ending], return_when=asyncio.FIRST_COMPLETED)
            if start.done() and not bridge.end.is_set():
                try:
                    await start
                except ImportError:
                    bridge.fail("missing_module")
                except ProtocolError as error:
                    bridge.fail(realtime_code(str(error)) if bridge.thread else "codex")
                except Exception:  # noqa: BLE001 - provider failures must close the media loop
                    bridge.fail("codex")
                await ending
            if bridge.error:
                emit("error", code=bridge.error.get("code", "codex"))
        finally:
            reader.done.set()
            for task in (control, start, ending):
                task.cancel()
            await asyncio.gather(control, start, ending, return_exceptions=True)
            await bridge.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("engine", choices=("codex", "local", "setup", "check"))
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--speed", type=float, default=1)
    parser.set_defaults(standby=False)
    args = parser.parse_args()
    args.root.mkdir(parents=True, exist_ok=True)
    for stream in (sys.stdin, sys.stdout):
        stream.reconfigure(encoding="utf-8", errors="strict")
    if args.engine == "codex":
        asyncio.run(codex(args))
    elif args.engine == "local":
        sys.path.insert(0, str(args.root / "packages"))
        # On Windows, OpenBLAS DLL initialization can stall on a TTS worker
        # once the ASR runtime has created its native thread pools.
        os.environ.setdefault("OPENBLAS_NUM_THREADS", "1")
        import importlib

        importlib.import_module("scipy.signal")
        sys.argv = [
            "local_voice.py",
            "--models-dir",
            str(args.root / "models"),
            "--speed",
            str(args.speed),
        ]
        local_script = SERVICES / "local_voice.py"
        if not local_script.is_file() and (DEV_VOICE_RESOURCES / "local_voice.py").is_file():
            local_script = DEV_VOICE_RESOURCES / "local_voice.py"
        runpy.run_path(str(local_script), run_name="__main__")
    elif args.engine == "setup":
        from voice_setup import install

        install(args.root)
    else:
        print(json.dumps({"type": "self-check", "ok": True}), flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception:  # noqa: BLE001 - do not send private exception contents over the wire
        print(json.dumps({"type": "error", "code": "voice_runtime"}), flush=True)
        sys.exit(1)
