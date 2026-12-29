"""Explicitly opted-in test with one random service. Never query the user's vault."""

import os
import secrets
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


@unittest.skipUnless(
    sys.platform == "darwin" and os.getenv("PRIVACY_LOCAL_TEST_KEYCHAIN") == "1",
    "requires an explicit temporary macOS Keychain test",
)
class NativeKeychainTest(unittest.TestCase):
    def test_synthetic_roundtrip(self):
        from privacy_local.review_store import MacKeychain, ReviewStore

        name = "org.privacy-local.test." + secrets.token_hex(16)

        class TemporaryKeys(MacKeychain):
            created = False

            def create(self, pair):
                super().create(pair)
                self.created = True

        keys = TemporaryKeys(name)
        self.assertIsNone(keys.load())
        with tempfile.TemporaryDirectory() as folder:
            vault = ReviewStore(Path(folder) / "test", keys)
            # Only delete an entry we created ourselves in this test.
            try:
                vault.change("example-number-000", "private", None)
                # A second launch with the same interpreter, using only the test item.
                subprocess.run(
                    [
                        sys.executable, "-B", "-c",
                        "from privacy_local.review_store import MacKeychain, ReviewStore\n"
                        "import sys\n"
                        "s = ReviewStore(sys.argv[1], MacKeychain(sys.argv[2]))\n"
                        "assert s.lookup(['example-number-000']) == ['private']",
                        str(vault.directory), name,
                    ],
                    check=True, timeout=20,
                )
                again = ReviewStore(vault.directory, MacKeychain(name))
                self.assertEqual(again.lookup(["example-number-000"]), ["private"])
                again.change("example-number-000", None, "private")
                self.assertEqual(vault.lookup(["example-number-000"]), [None])
            finally:
                if keys.created:
                    self.assertEqual(keys.sec.SecItemDelete(keys.query), keys.sec.errSecSuccess)
            self.assertIsNone(keys.load())
