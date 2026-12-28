"""Test the real local recognizer and synthesizer using only generated in-memory PCM."""

import base64
import json
import os
import queue
import subprocess
import sys
import threading
import time
from pathlib import Path


def run():
    import audioop

    service = Path(os.environ["JARVIS_SERVICE"]) / "voice_service.py"
    root = Path(os.environ["JARVIS_TEST_ROOT"]) / "voice"
    if not (root / "ready").is_file():
        raise FileNotFoundError("Prepare the disposable voice installation first")
    events = queue.Queue()
    start = time.monotonic()
    with subprocess.Popen(
        [sys.executable, "-IB", str(service), "local", "--root", str(root)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        encoding="utf-8",
    ) as child:

        def send(op, **params):
            print(json.dumps(dict(op=op, **params)), file=child.stdin, flush=True)

        def listen():
            for line in child.stdout:
                events.put(json.loads(line))
            events.put({"type": "error", "reason": "eof"})

        def wait(kind):
            deadline = time.monotonic() + 90
            while True:
                event = events.get(timeout=max(0, deadline - time.monotonic()))
                if event["type"] == "error":
                    raise RuntimeError(str(event))
                if event["type"] in kind:
                    return event

        threading.Thread(target=listen, daemon=True).start()
        try:
            wait(["ready"])
            print("ready_ms", int(1000 * (time.monotonic() - start)), flush=True)
            for i in range(2):
                send("speak", id=i + 1, text="今天是星期一，我们下午三点开会。")
                send("finish", id=i + 1)
                pcm = bytearray()
                while True:
                    event = wait(["pcm", "finished"])
                    if event["type"] == "finished":
                        break
                    pcm.extend(base64.b64decode(event["pcm"], validate=True))
                assert len(pcm) > 4800
                print("TTS bytes", len(pcm), flush=True)
                audio = audioop.ratecv(bytes(pcm), 2, 1, 24000, 16000, None)[0] + bytes(
                    32000 * 4
                )
                for pos in range(0, len(audio) - 1023, 1024):
                    send("mic", pcm=base64.b64encode(audio[pos : pos + 1024]).decode())
                text = wait(["final"])["text"]
                print("ASR chars", len(text), "match", "开会" in text, flush=True)
                assert "开会" in text
                send("reset", ack=True)
                wait(["reset"])
            send("speak", id=3, text="请中断本次语音合成。")
            wait(["pcm"])
            send("cancel", id=3, ack=True)
            wait(["cancelled"])
            send("stop")
            assert child.wait(timeout=10) == 0
            print("cancel_and_exit OK")
        finally:
            if child.poll() is None:
                child.kill()


if __name__ == "__main__":
    run()
