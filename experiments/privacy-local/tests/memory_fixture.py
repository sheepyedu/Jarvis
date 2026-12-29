"""Browser test server with a disposable directory and no OS Keychain access."""
import tempfile
from unittest.mock import patch

from privacy_local.__main__ import main
from privacy_local.review_store import ReviewStore
from tests.test_review_memory import LocalKeys


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        store = ReviewStore(temp, LocalKeys())
        with patch.object(ReviewStore, "local", return_value=store):
            main()
