"""Offline tests with invented examples and the pinned local models."""

import json
import unittest

import numpy as np

from privacy_local.engine import MAX_CHARS, Engine, InputError

WORD = "SoftPebble"
COLOR = "这款键帽的配色叫 SoftPebble，已经停产了。"
ADDRESS = "april.k+paper@example.org"


class EngineTests(unittest.TestCase):
    def setUp(self):
        self.engine = self.enterContext(Engine())

    def detect(self, text):
        return self.engine.call({"action": "detect", "text": text})

    def apply(self, action, **values):
        return self.engine.call(
            {"action": action, "revision": self.engine.revision, **values}
        )

    def learn(self, text, part, positive):
        start = text.index(part)
        return self.apply(
            "learn", text=text, start=start, end=start + len(part), positive=positive
        )

    def test_decisions_and_unicode_offsets_across_windows(self):
        self.assertEqual(self.detect("102039485")["current"]["decision"], "review")
        self.assertEqual(self.detect("QQ号：102039485")["current"]["strong"], [[4, 13]])
        self.assertEqual(
            self.detect("My report is ready.")["current"]["decision"], "no_evidence"
        )
        text = "🎨😀周会纪要。\n" + "下午要去看看。" * 93 + "\n私人邮箱：" + ADDRESS
        result = self.detect(text)
        self.assertGreater(result["windows"], 1)
        self.assertIn([text.index(ADDRESS), len(text)], result["current"]["strong"])
        self.assertEqual(self.engine.revision, 0)

    def test_invalid_input_cannot_change_state(self):
        original = self.engine.info()
        for text in ["  ", "a" * (MAX_CHARS + 1), "\ud800"]:
            with self.assertRaises(InputError):
                self.detect(text)
        for start, end, label in [(0, 2, True), (False, 1, True), (0, 1, "yes")]:
            with self.assertRaises(InputError):
                self.apply("learn", text="x", positive=label, start=start, end=end)
        with self.assertRaises(InputError):
            self.apply("finetune")
        self.assertEqual(self.engine.info(), original)

    def test_feedback_is_local_and_reversible(self):
        baseline = self.detect(WORD)["current"]
        self.assertEqual(baseline["decision"], "no_evidence")
        first = self.learn(WORD, WORD, True)
        self.assertEqual(first["original"], baseline)
        self.assertEqual(first["current"]["decision"], "review")
        self.assertEqual(first["current"]["spans"], [[0, len(WORD)]])
        self.assertLess(first["feedback"]["before"], first["feedback"]["after"])
        self.assertTrue(np.all(np.linalg.norm(self.engine.weights, axis=1) > 0))
        weights = self.engine.weights.copy()
        with self.assertRaises(InputError):
            self.apply("reset", revision=0)
        second = self.learn(COLOR, WORD, False)
        self.assertEqual(second["steps"], 2)
        self.assertGreater(second["feedback"]["before"], second["feedback"]["after"])
        self.assertTrue(second["original"]["spans"])
        self.assertFalse(second["current"]["spans"])
        # Feedback on another occurrence may shift scores for the bare word.
        bare = self.detect(WORD)["current"]
        self.assertEqual(bare["decision"], "review")
        self.assertEqual(bare["spans"], first["current"]["spans"])
        self.assertEqual(self.apply("undo")["steps"], 1)
        self.assertEqual(self.detect(WORD)["current"], first["current"])
        np.testing.assert_array_equal(self.engine.weights, weights)
        self.assertEqual(self.apply("reset")["steps"], 0)
        self.assertEqual(self.detect(WORD)["current"], baseline)

    def test_negative_feedback_preserves_strong_rule(self):
        result = self.learn(ADDRESS, ADDRESS, False)
        self.assertEqual(result["current"]["decision"], "private")
        self.assertEqual(result["current"]["strong"], [[0, len(ADDRESS)]])

    def test_only_explicit_profile_import_restores_adjustments(self):
        result = self.learn(WORD, WORD, True)
        profile = self.apply("export")
        self.assertNotIn(WORD, json.dumps(profile))
        self.assertEqual(set(profile), {"format", "model", "steps", "weights"})
        with Engine() as fresh:
            self.assertFalse(fresh.info()["active"])
            self.assertEqual(
                fresh.call({"action": "detect", "text": WORD})["current"],
                result["original"],
            )
            restored = fresh.call(
                {"action": "import", "revision": 0, "profile": profile}
            )
            self.assertEqual(restored["steps"], 1)
            self.assertEqual(restored["undo"], 0)
            self.assertEqual(
                fresh.call({"action": "detect", "text": WORD})["current"],
                result["current"],
            )

    def test_invalid_profile_rejected_atomically(self):
        self.learn(WORD, WORD, True)
        state = self.engine.info()
        saved = self.apply("export")
        for patch in [
            {"model": "incompatible"},
            {"steps": -1},
            {"weights": [[0]]},
            {"weights": [[float("nan")] * 384] * 2},
            {"weights": [[1] * 384] * 2},
        ]:
            with self.assertRaises(InputError):
                self.apply("import", profile={**saved, **patch})
            self.assertEqual(self.engine.info(), state)
            self.assertEqual(self.apply("export"), saved)
