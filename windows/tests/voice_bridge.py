"""Hardware-free tests of production Windows adapters and shared DuplexGate."""

import io
import json
import math
import sys
import tarfile
import tempfile
import unittest
from array import array
from contextlib import redirect_stdout
from hashlib import sha256
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "service"), str(ROOT.parent / "macOS/Resources/JarvisVoice")]
import codex_webrtc as rtc
import voice_service as adapter
import voice_setup as setup


def frame(fn):
    return array("h", (round(fn(i)) for i in range(480))).tobytes()


SILENT = bytes(960)
SPEECH = frame(lambda i: math.sin(i * 0.085) * 4200 + math.sin(i * 0.36) * 2100)
BEEP = frame(lambda i: math.sin(i * 0.185) * 5200)


class Gate(unittest.TestCase):
    def setUp(self):
        self.gate = rtc.DuplexGate()
        self.gate.playing = True
        self.events = []
        emitter = patch.object(
            rtc, "emit", lambda event, **_: self.events.append(event)
        )
        emitter.start()
        self.addCleanup(emitter.stop)

    def test_silence(self):
        self.gate.listen(SILENT * 40, 1)
        self.assertFalse(self.events)

    def test_beeps(self):
        self.gate.listen(BEEP * 50, 1)
        self.assertFalse(self.events)

    def test_barrier(self):
        self.gate.listen(SPEECH * 5, 1)
        self.assertFalse(self.gate.closed)
        self.gate.listen(SPEECH, 1.02)
        self.assertEqual(self.events, ["speech", "barge"])
        self.assertTrue(self.gate.closed)

    def test_mute(self):
        self.gate.listen(SPEECH * 4, 1)
        self.gate.mute()
        self.gate.listen(SPEECH * 3, 1.1)
        self.assertFalse(self.events)

    def test_duplicate_barge(self):
        self.gate.listen(SPEECH * 24, 1)
        self.assertEqual(self.events.count("barge"), 1)

    def test_idle(self):
        self.gate.playing = False
        self.gate.listen(SPEECH * 12, 1)
        self.assertEqual(self.events, ["speech"])

    def test_late_frames_dropped(self):
        self.gate.listen(SPEECH * 7, 1)
        self.assertIsNone(self.gate.receive(SPEECH, True, 1.1))

    def test_fragmentation(self):
        buf = SPEECH * 7
        for at in range(0, len(buf), 126):
            self.gate.listen(buf[at : at + 126], 1 + at / 48000)
        self.assertEqual(self.events, ["speech", "barge"])

    def test_no_replay_after_stale_turn(self):
        event = {"type": "turn.created", "turn": {"id": "first", "role": "assistant"}}
        self.gate.remote(event)
        self.gate.listen(SPEECH * 8, 1)
        self.gate.remote(event)
        self.assertIsNone(self.gate.receive(SPEECH, True, 4))


class Pipes(unittest.IsolatedAsyncioTestCase):
    async def test_json_end(self):
        raw = (json.dumps({"name": "测试"}, ensure_ascii=False) + "\r\n").encode()
        reader = adapter.InputLines(io.BytesIO(raw * 180))
        rows = [line async for line in reader]
        self.assertEqual(len(rows), 180)
        self.assertTrue(all(json.loads(row)["name"] == "测试" for row in rows))

    async def test_truncated(self):
        reader = adapter.InputLines(io.BytesIO(b"not-a-full-record"))
        self.assertEqual([line async for line in reader], [])

    async def test_stop(self):
        bridge = rtc.Bridge({})
        await bridge.commands(adapter.InputLines(io.BytesIO(b'{"op":"stop"}\n')))
        self.assertTrue(bridge.end.is_set())

    async def test_first_pcm(self):
        bridge = rtc.Bridge({})
        bridge.ready.set()
        data = b'{"op":"mic","pcm":"QUJDRA=="}\n'
        await bridge.commands(adapter.InputLines(io.BytesIO(data)))
        self.assertEqual(bridge.mic, b"ABCD")


class OfflineModels(unittest.TestCase):
    def installation(self, temp, issue=""):
        def download(url, location):
            if url == setup.PIP:
                location.write_bytes(b"wrong" if issue == "wheel" else b"test wheel")
            else:
                location.write_bytes(b"wrong" if issue == "hash" else b"model")

        def run(args):
            if "--target" in args:
                target = Path(args[args.index("--target") + 1])
                target.mkdir()
                (target / "library").write_bytes(b"new")

        replace = Path.replace

        def swap(item, target):
            if (
                issue == "rename"
                and item.parent.name.startswith("setup-")
                and item.name == "packages"
            ):
                raise OSError("Simulated file in use")
            return replace(item, target)

        with (
            patch.object(setup, "PIP_HASH", sha256(b"test wheel").hexdigest()),
            patch.object(
                setup, "HASHES", {"silero": {"": sha256(b"model").hexdigest()}}
            ),
            patch.object(setup, "download", download),
            patch.object(setup, "run", run),
            patch.object(Path, "replace", swap),
            redirect_stdout(io.StringIO()),
        ):
            setup.install(temp)

    def test_install_from_empty_directory(self):
        with tempfile.TemporaryDirectory(dir=ROOT / "tests") as directory:
            root = Path(directory)
            self.installation(root)
            self.assertEqual((root / "ready").read_text(), "1")
            self.assertEqual((root / "packages/library").read_bytes(), b"new")
            self.assertEqual((root / "models/silero_vad.onnx").read_bytes(), b"model")

    def test_corrupt_installer_not_published(self):
        with tempfile.TemporaryDirectory(dir=ROOT / "tests") as directory:
            root = Path(directory)
            with self.assertRaises(ValueError):
                self.installation(root, "wheel")
            self.assertEqual(list(root.iterdir()), [])

    def test_corrupt_weights_not_published(self):
        with tempfile.TemporaryDirectory(dir=ROOT / "tests") as directory:
            root = Path(directory)
            with self.assertRaises(ValueError):
                self.installation(root, "hash")
            self.assertEqual(list(root.iterdir()), [])

    def test_failed_publish_restores_all_previous_components(self):
        with tempfile.TemporaryDirectory(dir=ROOT / "tests") as directory:
            root = Path(directory)
            for name in ["models", "packages"]:
                (root / name).mkdir()
                (root / name / "old").write_bytes(b"saved")
            (root / "ready").write_bytes(b"saved")
            with self.assertRaises(OSError):
                self.installation(root, "rename")
            for name in ["models/old", "packages/old", "ready"]:
                self.assertEqual((root / name).read_bytes(), b"saved")

    def test_windows_paths(self):
        with tempfile.TemporaryDirectory(
            dir=ROOT / "tests", prefix="voice-"
        ) as directory:
            temp = Path(directory)
            for path in [
                "model/../bad",
                "model/C:/evil",
                "model/con",
                "model/abc. ",
                "model/..\\bad",
                "other/file",
                "/bad",
            ]:
                with self.subTest(path=path):
                    archive = temp / "sample.tbz"
                    with tarfile.open(archive, "w:bz2") as output:
                        entry = tarfile.TarInfo(path)
                        output.addfile(entry, io.BytesIO())
                    with self.assertRaises(ValueError):
                        setup.extract(archive, "model", temp / "target")

    def test_data_file(self):
        with tempfile.TemporaryDirectory(
            dir=ROOT / "tests", prefix="voice-"
        ) as directory:
            temp = Path(directory)
            archive = temp / "sample.tbz"
            with tarfile.open(archive, "w:bz2") as output:
                entry = tarfile.TarInfo("model/tokens.txt")
                entry.size = 2
                output.addfile(entry, io.BytesIO(b"OK"))
            setup.extract(archive, "model", temp / "target")
            self.assertEqual((temp / "target/tokens.txt").read_text(), "OK")


if __name__ == "__main__":
    unittest.main(verbosity=2)
