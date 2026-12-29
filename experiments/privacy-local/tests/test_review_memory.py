"""Synthetic review tests. No system Keychain or model files required."""

import hmac
import os
import secrets
import tempfile
import unittest
from importlib.util import find_spec
from pathlib import Path
from unittest.mock import patch

from privacy_local.validation import InputError

ENABLED = os.name == "posix" and find_spec("cryptography") is not None
if ENABLED:
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    from privacy_local.review_memory import ReviewMemory
    from privacy_local.review_store import MAGIC, ReviewStore, Unavailable, tag


class LocalKeys:
    def __init__(self):
        self.pair = None

    def load(self):
        return self.pair

    def create(self, pair):
        if self.pair is not None:
            raise RuntimeError("already initialized")
        self.pair = pair


class SyntheticDetector:
    """An invented detector returning two spans including an astral character."""

    def call(self, request):
        if request["action"] == "info":
            return {"revision": 1}
        text = request["text"]
        strong = text.startswith("强")
        current = {
            "decision": "private" if strong else "review",
            "spans": [[0, 3], [4, len(text)]],
            "strong": [[0, 3]] if strong else [],
        }
        return {"original": current, "current": current}


@unittest.skipUnless(ENABLED, "install requirements-memory.txt on macOS")
class MemoryTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.keys = LocalKeys()
        self.store = ReviewStore(root / "vault", self.keys)
        self.memory = ReviewMemory(self.store)
        self.engine = SyntheticDetector()
        self.batch = self.call("review-open")["batch"]
        self.clip = "🟢42"
        self.text = self.clip + " Example-Value-81"

    def call(self, action, **values):
        return self.memory.call(self.engine, {"action": action, **values})

    def detect(self, text=None):
        return self.call("detect", batch=self.batch, text=text or self.text)

    def mark(self, token, label, scope="session", clip=None):
        return self.call(
            "review-mark",
            batch=self.batch,
            token=token,
            label=label,
            scope=scope,
            clip=clip or self.clip,
        )

    def test_session_repeats_no_files_no_raw_text(self):
        h, other = self.detect()["hints"]
        self.assertNotEqual(h["token"], other["token"])
        self.mark(h["token"], "private")
        self.assertEqual(self.detect()["hints"][0]["label"], "private")
        self.assertIsNone(self.detect()["hints"][1]["label"])
        self.assertNotIn(self.clip, repr(vars(self.memory)))
        self.mark(h["token"], "forget")
        self.assertIsNone(self.detect()["hints"][0]["label"])
        self.mark(h["token"], "ordinary")
        self.call("review-close", batch=self.batch)
        self.assertFalse(self.memory.tickets)
        self.assertIsNone(self.memory.secret)
        self.batch = self.call("review-open")["batch"]
        fresh = self.detect()["hints"][0]
        self.assertNotEqual(fresh["token"], h["token"])
        self.assertIsNone(fresh["label"])
        self.assertFalse(self.store.directory.exists())
        self.assertIsNone(self.keys.pair)

    def test_no_implicit_learning_or_bypass(self):
        h = self.detect()["hints"][0]
        self.mark(h["token"], "ordinary", "saved")
        result = self.detect()
        self.assertEqual(result["current"]["decision"], "review")
        self.assertEqual(result["current"]["spans"], [[0, 3], [4, len(self.text)]])
        self.assertEqual(self.detect("强规则 Example-Value-81")["hints"], [])
        self.assertNotIn("hints", self.call("detect", text=self.text))
        self.assertNotIn(self.clip, repr(result))
        with self.assertRaises(InputError):
            self.mark(h["token"], "ordinary", "session")

    def test_repeated_candidates_at_the_batch_limit(self):
        with patch("privacy_local.review_memory.MAX_CANDIDATES", 2):
            first = self.detect()["hints"]
            self.assertEqual(self.detect()["hints"], first)
            self.assertIn("memoryError", self.detect(self.clip + " Different"))
            self.assertEqual(len(self.memory.tickets), 2)

    def test_unissued_clip_wrong_batch_expired_and_replaced(self):
        token = self.detect()["hints"][0]["token"]
        for values in [
            (token, "private", "saved", "other"),
            ("bad", "ordinary", "saved", self.clip),
            (token, "bad", "saved", self.clip),
            (token, "private", "wrong", self.clip),
        ]:
            with self.assertRaises(InputError):
                self.mark(*values)
        self.call("review-open")
        with self.assertRaises(InputError):
            self.mark(token, "ordinary", "saved")
        self.memory.expires = 0
        self.memory.expire()
        self.assertFalse(self.memory.batch)
        self.assertIn("memoryError", self.detect())
        self.assertFalse(self.store.directory.exists())

    def test_restart_edit_forget_and_exact_unicode(self):
        self.store.change("é", "ordinary", None)
        other = ReviewStore(self.store.directory, self.keys)
        self.assertEqual(
            other.lookup(["é", "e\u0301", "É", " é"]), ["ordinary", None, None, None]
        )
        self.store.change("é", "private", "ordinary")
        self.assertEqual(other.lookup(["é"]), ["private"])
        with self.assertRaises(Unavailable):
            other.change("é", None, "ordinary")  # stale revision
        other.change("é", None, "private")
        self.assertEqual(self.store.lookup(["é"]), [None])

    def test_authenticated_payload_contains_only_tag_and_label(self):
        # Check the entire authenticated record, including the padding.
        self.store.change(self.text, "private", None)
        pair = self.keys.pair
        outer = self.store.path.read_bytes()
        header = b"PrivacyLocal-review-v1\0"
        self.assertTrue(outer.startswith(header))
        body = outer[len(header) :]
        payload = AESGCM(pair[32:]).decrypt(body[:12], body[12:], header)
        expected_tag = hmac.digest(pair[:32], header + self.text.encode(), "sha256")
        expected = (1).to_bytes(4, "big") + expected_tag + b"\x01"
        self.assertEqual(payload, expected.ljust(4096, b"\0"))
        self.assertEqual(
            self.store.lookup([self.text, self.text + "!"]), ["private", None]
        )

    def test_reopen_ten_batches_of_generated_labels(self):
        clips = [f"synthetic-{i:04}" for i in range(4700)]
        expected = [None] * len(clips)
        offset = 0
        for size in [500] + [25] * 9:
            for i in range(offset, offset + size):
                expected[i] = "private" if i % 5 == 0 else "ordinary"
                self.store.change(clips[i], expected[i], None)
            offset += size
            reopened = ReviewStore(self.store.directory, self.keys)
            self.assertEqual(reopened.lookup(clips), expected)
        self.assertEqual(offset, 725)
        for i in range(10):
            self.store.change(clips[i], None, expected[i])
            expected[i] = None
        reopened = ReviewStore(self.store.directory, self.keys)
        self.assertEqual(reopened.lookup(clips), expected)

    def test_file_and_key_lifecycle(self):
        self.store.change(self.text, "private", None)
        path = self.store.path
        old = path.read_bytes()
        self.assertEqual(self.store.directory.stat().st_mode & 0o777, 0o700)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        pair = self.keys.pair
        self.assertEqual(len(pair), 64)
        for value in (
            self.text.encode(), b"private", tag(pair[:32], self.text), pair[:32], pair[32:]
        ):
            self.assertNotIn(value, old)
        self.store.change(self.text, "private", "private")
        new = path.read_bytes()
        n = len(MAGIC)
        self.assertNotEqual(old[n:n + 12], new[n:n + 12])
        self.assertEqual(len(old), len(new))
        self.assertEqual({f.name for f in path.parent.iterdir()}, {".lock", path.name})

    def test_unavailable_key_or_corrupt_file_remains_manual(self):
        token = self.detect()["hints"][0]["token"]
        self.mark(token, "ordinary", "saved")
        path, pair = self.store.path, self.keys.pair
        old = path.read_bytes()
        for key, content in [
            (None, old),
            (secrets.token_bytes(64), old),
            (pair, old[:-1]),
            (pair, old[:-1] + bytes([old[-1] ^ 1])),
        ]:
            self.keys.pair = key
            path.write_bytes(content)
            result = self.detect()
            self.assertEqual(result["current"]["decision"], "review")
            self.assertNotIn("hints", result)
            self.assertIn("memoryError", result)
            with self.assertRaises(Unavailable):
                self.store.change(self.clip, "private", "ordinary")
            self.assertEqual(content, path.read_bytes())
            self.assertIs(key, self.keys.pair)

    def test_failed_atomic_write_does_not_replace_vault(self):
        self.store.change(self.clip, "private", None)
        token = self.detect()["hints"][0]["token"]
        with patch(
            "privacy_local.review_store.os.replace", side_effect=OSError(self.clip)
        ):
            with self.assertRaises(InputError) as error:
                self.mark(token, "ordinary", "saved")
        self.assertNotIn(self.clip, str(error.exception))
        self.assertEqual(self.store.lookup([self.clip]), ["private"])
        self.assertFalse(self.memory.session)
        self.assertFalse(list(self.store.directory.glob(".review-*")))

    def test_missing_file_with_existing_keys_is_not_reinitialized(self):
        self.store.change(self.clip, "private", None)
        self.store.path.rename(self.store.directory / "moved")
        with self.assertRaises(Unavailable):
            self.store.change(self.clip, "ordinary", None)
        self.assertFalse(self.store.path.exists())

    def test_reject_symlink_and_open_permissions(self):
        self.store.change(self.clip, "private", None)
        path = self.store.path
        path.chmod(0o644)
        with self.assertRaises(Unavailable):
            self.store.lookup([self.clip])
        target = path.rename(path.with_suffix(".example"))
        target.chmod(0o600)
        path.symlink_to(target)
        with self.assertRaises(OSError):
            self.store.lookup([self.clip])
