# Local review memory and risk assessment

[简体中文](REVIEW_MEMORY.zh-CN.md) · [Back to the checker](README.md)

**Start with invented text and session-only labels.** This optional prototype is off by default. It runs in the standalone checker, with no Jarvis or chat integration. Avoid keeping highly sensitive identifiers or passwords in long-term memory while key access depends on a shared Python interpreter.

## Try it on macOS

Prepare the environment and models using the [setup instructions](README.md#run-locally). Installing optional dependencies needs network access. Review works offline. After installation only the last command is needed from the experiment directory.

```sh
cd experiments/privacy-local
.venv/bin/python -m pip install -r requirements-memory.txt
.venv/bin/python -m privacy_local --review-memory
```

1. Open **批量评测** (batch evaluation), run **运行示例**, then select row 4. Choose a candidate and mark it private (**记为隐私**) or ordinary (**记为非隐私**). Identical candidates in the batch share the hint. The strong account rule on row 3 takes priority, so row 3 has no memory controls.
2. Temporary labels expire on closing the dialog, starting a new batch, shutting down the service or after 15 minutes without a memory request. Each server supports one active batch. Opening a new batch invalidates the previous ticket set. Closing a browser tab can leave the server running. Use **退出** or Ctrl+C to stop it.
3. To persist a label, check **长期保存在本机** and confirm. Revisit the same candidate to edit it or choose **忘记片段** to forget it. Since the store omits plaintext, there is no readable list of saved values. You must supply the same candidate again to remove a single entry.
4. Row labels and row undo only affect the review queue. Clip hints never resolve rows automatically, alter detection results, train a model, enter a profile export or send messages.

## Does matching decrypt the original text?

**The list stores no decryptable copy of a clip.** At save time, [HMAC-SHA256](https://www.rfc-editor.org/rfc/rfc2104.html) produces a fixed-length tag from a key and the clip. At lookup, the service computes a tag for the new candidate using the same key and format, then compares the tags. HMAC has no operation that decrypts a tag into text. The service still sees each current input in plaintext during detection and lookup.

```mermaid
flowchart TD
    A["User confirms a persistent save"] --> B["Clip → HMAC tag"]
    B --> C["Tag and review label"]
    C --> D["Protect the list with AES-256-GCM"]
    D --> E[("Local list file")]
    E --> F["Authenticate and decrypt the list with AES"]
    F -->|Success| G{"Matching tag?"}
    H["New candidate"] --> I["Compute tag with the same HMAC key"]
    I --> G
    G -->|Yes| J["Show the saved label"]
    G -->|No| K["Human review"]
    F -->|Failure| K
    J --> K
```

**The outer file is decryptable.** Its contents are format metadata, tags and labels. Each save uses a fresh random nonce, so identical contents can produce different ciphertext. Equality is checked on the HMAC tags. Storing bare tags and labels would remove the file decryption step, expose labels and linkable tags to a file holder, and require separate integrity protection. This version keeps the encrypted file.

**A match can still confirm a guess.** Someone with lookup access may recognize predictable values such as dates. A process with the list and both keys can also check matches. Avoid persistent memory if this exposure is unacceptable. Omit `--review-memory` to prevent the checker from consulting an existing list.

## Storage and API

- Hints apply only to current `review` spans with no strong rule and no original private decision. Clips have a 512-code-point limit. Matching uses the exact UTF-8 sequence, preserving whitespace, case and Unicode composition. Check the context before acting on a match.
- The authenticated loopback `POST /api` returns `reviewMemory` on `info` when enabled. Start a batch with `review-open`. Pass the resulting `batch` to `detect` for span offsets, random tickets and hints. Only a previously detected candidate is eligible for `review-mark`. Supply `batch`, `token`, `clip`, `scope` (`session` or `saved`) and `label` (`private`, `ordinary` or `forget`). Use `review-close` to clear the batch. No bulk export endpoint exists. Limits are 64 spans per message and 4,096 distinct tickets per batch. Exceeding them leaves the items for manual review.
- The session cache uses HMAC-SHA256 with a fresh random key per batch and retains tags, tickets and labels. The browser holds original text while showing the review. Session-only labels create no persistent list or Keychain entry. The checker still consults an existing list.
- The first persistent save creates two independent random 256-bit keys in one default macOS Keychain item. The service is `org.privacy-local.review.v1` and the account is `local-profile`. Synchronization is disabled on the item. Keys are never passed as command-line arguments. One key produces HMAC-SHA256 tags. The other protects the full list using [AES-256-GCM](https://cryptography.io/en/51.0.0/hazmat/primitives/aead/) with a fresh random 12-byte nonce per save and an authenticated format header.
- The file is `~/Library/Application Support/PrivacyLocal/labels.plreview`. The encrypted payload contains a count and 32-byte tags with one-byte labels, padded to 4 KiB blocks. The limit is 50,000 items. New directories use 0700 and files use 0600. Writers use a file lock and atomically replace the file with a sealed temporary file. Model profiles in `.plocal` remain separate.
- Authentication failures, unreadable files, lock conflicts and key mismatches leave rows for manual review. Existing vaults never receive replacement keys automatically. An existing Keychain item with a missing vault also blocks writes. Check the account and backups before proceeding. Losing the keys makes existing records unrecoverable. Interrupted first saves can leave an orphaned Keychain item.

## Risks

| Situation | Protection and remaining exposure |
|---|---|
| Copied file | The vault omits plaintext and encrypts tags and labels. File existence, size and modification times remain visible. |
| Processes in the same login | **Highest priority.** A second process using the same Python interpreter could read the temporary test item. Both keys share one access boundary. Default Keychain access does not establish script identity. See [Apple TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains). |
| Compromised browser or authorized client | A client with session access can observe hints and submit labels. Confirmation in the UI guards against accidental clicks. Browser extensions, input methods, clipboard, process memory and system copies remain outside this protection. |
| Ambiguous or changed values | A number can have different meanings in different messages. Formatting changes may prevent a match. Ordinary labels remain advisory. Strong rules and human review stay in place. |
| Backups, rollback and deletion | An older valid copy can restore previously removed labels. Deleting an entry leaves backups intact. Python and browser memory are not securely erased. |

Before wider use, isolate key operations in a signed component, enforce caller and user authorization, limit probing, detect rollback and provide a full vault removal flow. Prefer session-only review for sensitive values.

## Verification

```sh
.venv/bin/python -B -m unittest discover -s tests -v
PRIVACY_LOCAL_TEST_KEYCHAIN=1 .venv/bin/python -B -m unittest discover -s tests -p test_keychain.py -v
NODE_PATH=artifacts/ui-check/node_modules PYTHON=.venv/bin/python node tests/browser.cjs --memory
```

The browser check uses the [optional Playwright setup](README.md#data-handling-and-verification) with a temporary directory and in-memory test keys. The opt-in native test uses a random service name, checks access from another process and deletes only its own test item. All inputs are synthetic.

The macOS run passed 23 tests including the opt-in native Keychain check, plus browser checks with the option off and on. The [storage tests](tests/test_review_memory.py) use fixture keys to open a test file and verify every byte of its count, HMAC tag, label and padding. They also generate 4,700 distinct synthetic clips, save 725 entries over ten batches and reopen the list after each batch. All 145 private and 580 ordinary labels matched, with 3,975 misses as expected. Reopening after removing ten entries also passed. These checks measure exact lookup and persistence. They provide no real-world detection or security guarantee.
