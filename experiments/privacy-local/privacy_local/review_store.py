"""Opt-in encrypted, exact-match labels. No original text in the file."""

import fcntl
import hmac
import os
import secrets
import stat
import tempfile
from contextlib import contextmanager
from pathlib import Path

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

MAGIC = b"PrivacyLocal-review-v1\0"
LABELS = ("ordinary", "private")
LIMIT = 50_000
BLOCK = 4096


class Unavailable(Exception):
    """Never expose raw OS exceptions, paths or Keychain contents to a client."""


class MacKeychain:
    """Use the default macOS keychain. No command line secrets, no sync request."""

    def __init__(self, service="org.privacy-local.review.v1"):
        import Security as sec
        from objc import autorelease_pool

        self.sec = sec
        self.pool = autorelease_pool
        self.query = {
            sec.kSecClass: sec.kSecClassGenericPassword,
            sec.kSecAttrService: service,
            sec.kSecAttrAccount: "local-profile",
            sec.kSecAttrSynchronizable: False,
        }

    def load(self):
        sec = self.sec
        with self.pool():
            status, value = sec.SecItemCopyMatching(
                {
                    **self.query,
                    sec.kSecReturnData: True,
                    sec.kSecMatchLimit: sec.kSecMatchLimitOne,
                    sec.kSecUseAuthenticationUI: sec.kSecUseAuthenticationUIFail,
                },
                None,
            )
            if status == sec.errSecItemNotFound:
                return None
            if status != sec.errSecSuccess or value is None:
                raise Unavailable()
            return bytes(value)

    def create(self, pair):
        sec = self.sec
        with self.pool():
            status, _ = sec.SecItemAdd(
                {
                    **self.query,
                    sec.kSecValueData: pair,
                    sec.kSecUseAuthenticationUI: sec.kSecUseAuthenticationUIFail,
                },
                None,
            )
            if status != sec.errSecSuccess:
                raise Unavailable()


def validate_clip(clip):
    if not isinstance(clip, str) or not clip.strip() or len(clip) > 512:
        raise ValueError("Invalid clip")
    return clip.encode("utf-8")


def tag(key, clip):
    return hmac.digest(key, MAGIC + validate_clip(clip), "sha256")


def _pack(entries):
    if len(entries) > LIMIT:
        raise Unavailable()
    raw = len(entries).to_bytes(4, "big") + b"".join(
        key + bytes([LABELS.index(label)]) for key, label in entries.items()
    )
    return raw + bytes(-len(raw) % BLOCK)


def _unpack(raw):
    count = int.from_bytes(raw[:4], "big")
    end = 4 + count * 33
    if (
        count > LIMIT
        or len(raw) != end + (-end % BLOCK)
        or any(raw[end:])
    ):
        raise Unavailable()
    entries = {}
    for pos in range(4, end, 33):
        key = raw[pos : pos + 32]
        label = raw[pos + 32]
        if label >= len(LABELS) or key in entries:
            raise Unavailable()
        entries[key] = LABELS[label]
    return entries


def _check_file(fd):
    st = os.fstat(fd)
    if (
        not stat.S_ISREG(st.st_mode)
        or st.st_uid != os.getuid()
        or st.st_mode & 0o077
        or st.st_nlink != 1
    ):
        raise Unavailable()


class ReviewStore:
    def __init__(self, directory, keys):
        self.directory = Path(directory)
        self.path = self.directory / "labels.plreview"
        self.keys = keys

    @classmethod
    def local(cls):
        root = Path.home() / "Library" / "Application Support" / "PrivacyLocal"
        return cls(root, MacKeychain())

    @contextmanager
    def _locked(self):
        # Serialize read-modify-write across processes, including initial creation.
        self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        st = self.directory.lstat()
        if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077:
            raise Unavailable()
        fd = os.open(
            self.directory / ".lock",
            os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK,
            0o600,
        )
        try:
            _check_file(fd)
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            yield
        finally:
            os.close(fd)

    def _read(self, create=False):
        try:
            fd = os.open(self.path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except FileNotFoundError:
            content = None
        else:
            with os.fdopen(fd, "rb") as file:
                _check_file(fd)
                content = file.read(2_000_001)
            if len(content) > 2_000_000 or not content.startswith(MAGIC):
                raise Unavailable()

        pair = self.keys.load()
        if content is None:
            if pair is not None:
                raise Unavailable()  # don't silently replace a missing vault
            if not create:
                return None, {}
            # Two independent random 256-bit keys, stored together as one item.
            pair = secrets.token_bytes(64)
            self.keys.create(pair)
            return pair, {}
        if not isinstance(pair, bytes) or len(pair) != 64:
            raise Unavailable()  # never generate replacement keys for existing data
        start = len(MAGIC)
        try:
            plain = AESGCM(pair[32:]).decrypt(
                content[start : start + 12], content[start + 12 :], MAGIC
            )
        except (InvalidTag, ValueError) as exc:
            raise Unavailable() from exc
        return pair, _unpack(plain)

    def _write(self, pair, entries):
        nonce = secrets.token_bytes(12)
        sealed = AESGCM(pair[32:]).encrypt(nonce, _pack(entries), MAGIC)
        fd, name = tempfile.mkstemp(dir=self.directory, prefix=".review-")
        try:
            with os.fdopen(fd, "wb") as file:
                file.write(MAGIC + nonce + sealed)
                file.flush()
                os.fsync(file.fileno())
            os.replace(name, self.path)
        finally:
            Path(name).unlink(missing_ok=True)

    def lookup(self, clips):
        # A new session without a persistent vault needs no files or Keychain item.
        if not os.path.lexists(self.directory):
            return [None] * len(clips)
        with self._locked():
            pair, entries = self._read()
            return [entries.get(tag(pair[:32], c)) if pair else None for c in clips]

    def change(self, clip, label, expected):
        if label not in (*LABELS, None):
            raise ValueError("Invalid label")
        validate_clip(clip)
        with self._locked():
            pair, entries = self._read(create=label is not None)
            if pair is None:
                raise Unavailable()
            key = tag(pair[:32], clip)
            if entries.get(key) != expected:
                raise Unavailable()  # another session changed this label
            if label is None:
                entries.pop(key, None)
            else:
                entries[key] = label
            self._write(pair, entries)
