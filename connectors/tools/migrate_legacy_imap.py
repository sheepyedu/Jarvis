"""Explicit, offline, non-destructive migration of the retired school mailbox."""

import argparse
import json
import re
import sys

from jarvis_connectors import auth
from jarvis_connectors.core import Store, digest
from jarvis_connectors.mail import Imap


class MigrationError(RuntimeError):
    """Only constant, non-sensitive codes may cross the CLI boundary."""


def copy_profile(store, legacy_profile, profile):
    source = auth.key("ncepu", legacy_profile)
    target = auth.key("imap", profile)
    with store.open() as db:
        db.execute("BEGIN IMMEDIATE")
        for table in ("records", "state", "snapshot_options"):
            if db.execute(
                f"SELECT 1 FROM {table} WHERE source=? LIMIT 1", (target,)
            ).fetchone():
                raise MigrationError("target_has_data")
        if auth.keyring.get_password(auth.SERVICE, target) is not None:
            raise MigrationError("target_has_credentials")

        old = auth.load("ncepu", legacy_profile)
        user = old["user"]
        if not re.fullmatch(
            r"[a-zA-Z0-9._+-]+@(?:[a-zA-Z0-9-]+\.)*ncepu\.edu\.cn",
            user,
            re.ASCII | re.IGNORECASE,
        ):
            raise MigrationError("unexpected_old_address")
        # The old service always used this server. Never take a destination host from input.
        data = {
            "host": "imap.ncepu.edu.cn",
            "port": 993,
            "folder": "INBOX",
            "user": user,
            "password": old["password"],
        }
        account = digest(Imap(**data).identity())
        state = db.execute(
            "SELECT account FROM state WHERE source=?", (source,)
        ).fetchone()
        records = db.execute(
            "SELECT count(*) FROM records WHERE source=?", (source,)
        ).fetchone()[0]
        if state and state[0] and state[0] != account:
            raise MigrationError("account_mismatch")
        if records and (not state or state[0] != account):
            raise MigrationError("unverified_snapshot")
        db.execute(
            "INSERT INTO records(source,id,stamp,payload) SELECT ?,id,stamp,payload FROM records WHERE source=?",
            (target, source),
        )
        db.execute(
            "INSERT INTO state(source,account,last_ok,last_error,window) SELECT ?,account,last_ok,last_error,window FROM state WHERE source=?",
            (target, source),
        )
        db.execute(
            "INSERT INTO snapshot_options(source,options) SELECT ?,options FROM snapshot_options WHERE source=?",
            (target, source),
        )
        # Keep the old record and credentials in place. Fail closed on a Keychain error.
        auth.save("imap", profile, data)
    return {"source": target, "copied_records": records, "legacy_retained": True}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--legacy-profile", default="default")
    parser.add_argument(
        "--profile", default="default", help="Unused target IMAP profile"
    )
    parser.add_argument("--confirm", action="store_true", required=True)
    args = parser.parse_args(argv)
    try:
        print(json.dumps(copy_profile(Store(), args.legacy_profile, args.profile)))
    except Exception as exc:  # noqa: BLE001 - suppress provider and credential details
        code = str(exc) if isinstance(exc, MigrationError) else "migration_failed"
        print(json.dumps({"error": code}), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
