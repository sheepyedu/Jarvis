"""Credential ownership for the packaged app. Only opaque, non-secret receipts go on disk."""

import contextlib
import fcntl
import json
import os
import re
import secrets
import sqlite3
import tempfile
from pathlib import Path

from .. import accounts
from ..core import key

SERVICE = "local.jarvis.connectors.v2"
LEGACY = "local.jarvis.connectors.v1"
PROVIDERS = {"gmail", "notion", "imap", "zoom", "github", "feishu"}


class AppVault:
    def __init__(self, root, backend):
        self.root = Path(root)
        self.backend = backend
        self.service = SERVICE + "." + accounts.active if accounts.active else SERVICE
        self.folder = self.root / "connections"

    def _name(self, kind, profile):
        if accounts.active and (kind != accounts.provider or profile != "default"):
            raise ValueError("invalid_account")
        if kind not in PROVIDERS:
            raise ValueError("unknown_provider")
        return key(kind, profile)

    def _file(self, name):
        return self.folder / (name + ".ref")

    def _legacy_binding(self, name):
        # Only honor a previous local installation's existing, verified binding.
        # A fresh install must not discover arbitrary credentials on this Mac.
        kind, profile = name.split(":")
        if kind in ("github", "feishu"):
            return (
                profile == "default"
                and (self.root.parent / kind / "use-token").is_file()
            )
        db = self.root / "records.sqlite3"
        if not db.is_file() or db.is_symlink():
            return False
        with contextlib.closing(
            sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)
        ) as conn:
            return (
                conn.execute(
                    "select 1 from state where source=? and length(account)>0 and last_ok is not null",
                    (name,),
                ).fetchone()
                is not None
            )

    def _owner(self, name):
        ref = self._file(name)
        if ref.is_symlink() or self.folder.is_symlink():
            raise RuntimeError("invalid_binding")
        if ref.exists():
            if not ref.is_file() or ref.stat().st_size > 64:
                raise RuntimeError("invalid_binding")
            value = ref.read_text()
            if value == "off":
                return None
            if not re.fullmatch("[a-f0-9]{32}", value):
                raise RuntimeError("invalid_binding")
            return self.service, name + ":" + value
        if not accounts.active and self._legacy_binding(name):
            return LEGACY, name
        return None

    @contextlib.contextmanager
    def _lock(self, name):
        self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        if self.folder.is_symlink() or self.folder.stat().st_mode & 0o077:
            raise PermissionError("private_directory_required")
        fd = os.open(
            self.folder / (name + ".lock"),
            os.O_CREAT | os.O_NOFOLLOW | os.O_RDWR,
            0o600,
        )
        with os.fdopen(fd, "r+") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            yield

    def _mark(self, name, value):
        with tempfile.TemporaryDirectory(dir=self.folder) as tmp:
            f = Path(tmp) / "new"
            f.write_text(value)
            f.chmod(0o600)
            os.replace(f, self._file(name))

    def load(self, kind, profile):
        name = self._name(kind, profile)
        with self._lock(name):
            slot = self._owner(name)
            if not slot:
                raise RuntimeError("not_connected")
            raw = self.backend.get_password(*slot)
            if not raw:
                raise RuntimeError("not_connected")
            return json.loads(raw)

    def save(self, kind, profile, data):
        name = self._name(kind, profile)
        with self._lock(name):
            old = self._owner(name)
            # Keyring's macOS set_password deletes an existing value first. A fresh
            # slot keeps the last working binding intact until the new write commits.
            nonce = secrets.token_hex(16)
            slot = self.service, name + ":" + nonce
            raw = json.dumps(data)
            self.backend.set_password(*slot, raw)
            try:
                if self.backend.get_password(*slot) != raw:
                    raise RuntimeError("keychain_write_failed")
                self._mark(name, nonce)
            except Exception:
                self.backend.delete_password(*slot)
                raise
            # Never delete or overwrite a pre-upgrade credential automatically.
            if old and old[0] == self.service:
                from keyring.errors import KeyringError

                with contextlib.suppress(KeyringError):
                    self.backend.delete_password(*old)

    def disconnect(self, kind, profile):
        name = self._name(kind, profile)
        with self._lock(name):
            old = self._owner(name)
            if old:
                self.backend.delete_password(*old)
            self._mark(name, "off")
