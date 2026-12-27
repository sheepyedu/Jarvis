"""Opt-in DSH PTY integration test. Requires a working profile and the packaged Python."""
import os
import pty
import select
import shutil
import subprocess
import tempfile
import time
from pathlib import Path


def require(value, label):
    if not value:
        raise AssertionError(label)
    print("PASS", label)


def test(workspace):
    model = os.environ["JARVIS_DSH_TEST_MODEL"]
    if not model or "/" not in model or not model.isprintable():
        raise ValueError("Choose an explicit configured provider/model")
    root = Path(__file__).resolve().parent.parent
    python = root / ".build/Connector/python/bin/python3.12"
    terminal = root / "Resources/JarvisDSH/terminal.py"
    bundled = Path("DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh")
    cli = shutil.which("dsh") or next(
        str(base / bundled) for base in (Path("/Applications"), Path.home() / "Applications")
        if (base / bundled).is_file()
    )
    env = {key: os.environ[key] for key in (
        "PATH", "HOME", "USER", "LOGNAME", "LANG", "SHELL", "TMPDIR", "DSH_HOME", "DEEPSEEK_API_KEY"
    ) if key in os.environ}
    master, slave = pty.openpty()
    proc = subprocess.Popen(
        ["/usr/bin/script", "-q", "/dev/null", python, "-I", "-B", terminal, cli,
         "--model", model, "--permission", "read-only"],
        stdin=slave, stdout=slave, stderr=slave, start_new_session=True, cwd=workspace, env=env,
    )
    os.close(slave)

    def read_until_prompt():
        data = bytearray()
        start = time.monotonic()
        while time.monotonic() - start < 40:
            if select.select([master], [], [], 1)[0]:
                try:
                    data.extend(os.read(master, 65536))
                except OSError:
                    break
                if "DSH › ".encode() in data:
                    return data
            if proc.poll() is not None:
                break
        raise TimeoutError("PTY prompt not received")

    def send(text):
        os.write(master, text.encode() + b"\r")

    try:
        require(b"read-only" in read_until_prompt(), "PTY launch in read-only mode")
        send("Use no tools. Reply exactly DSH_TERM_OK.")
        require(read_until_prompt().count(b"DSH_TERM_OK") > 1, "terminal reply")
        send("/model invalid/sentinel")
        require(b"locked" in read_until_prompt(), "provider change refused after first prompt")
        send("Use no tools. Write 500 lines about volcanoes.")
        time.sleep(0.65)
        os.write(master, b"\x03")
        require(b"Stopping" in read_until_prompt(), "Ctrl+C during streaming")
        send("Use no tools. Reply exactly DSH_RETRY_OK.")
        require(read_until_prompt().count(b"DSH_RETRY_OK") > 1, "reply after interruption")
        send("/new")
        require(model.encode() in read_until_prompt(), "new session preserves selected model")
        send("/exit")
        # macOS script(1) keeps the outer PTY open until its last echo is read.
        end = time.monotonic() + 8
        while proc.poll() is None and time.monotonic() < end:
            if select.select([master], [], [], 0.2)[0]:
                try:
                    if not os.read(master, 65536):
                        break
                except OSError:
                    break
        require(proc.wait(timeout=5) == 0, "terminal clean exit")
    finally:
        if proc.poll() is None:
            proc.terminate()
        os.close(master)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="JarvisDSHChecks-pty.") as folder:
        test(folder)
