"""Reproduce the five built-in catalog definitions without accessing any user profile."""

import argparse
import hashlib
import json
import shutil
from pathlib import Path

from server import IDS

HERE = Path(__file__).resolve().parent
GUIDES = HERE.parents[1] / "Resources/SourceGuides"
PINS = HERE.parents[1] / "Oddot/SourceDigests.swift"


def definition(source):
    # The client consumes the Chinese and English guides under these wire keys.
    zh, en = [(GUIDES / source / f"{lang}-human.md").read_text(encoding="utf-8")
              for lang in ("zh-Hans", "en")]
    title, scope, _ = zh.split("\n\n", 2)
    if not title.startswith("# ") or not 1 <= len(title[2:]) <= 60 or not 1 <= len(scope) <= 90:
        raise ValueError(f"Bad catalog header for {source}")
    body = dict(format="oddot.connector.v1", id="hub-" + source, name=title[2:],
                scope=scope, guide=zh, agent=en)
    return json.dumps(body, ensure_ascii=False, sort_keys=True).encode("utf-8")


def build(output=None, update_pins=False):
    definitions = {source: definition(source) for source in IDS}
    # Refresh only the reviewed digest table. Never rotate a signing identity here.
    current = PINS.read_text(encoding="utf-8")
    header, marker, _ = current.partition("let sourceDigests = [\n")
    if not marker or "let sourceSigningPublicKey =" not in header:
        raise ValueError("Missing catalog signing configuration")
    expected = header + marker + "".join(
        f'    "{key}": "{hashlib.sha256(buf).hexdigest()}",\n'
        for key, buf in definitions.items()
    ) + "]\n"
    if update_pins:
        PINS.write_text(expected, encoding="utf-8")
    elif expected != current:
        raise SystemExit("Catalog pins differ. Review the definitions, then run build.py --update-pins.")
    if output is not None:
        output.mkdir(mode=0o700, parents=True, exist_ok=False)
        for name in ("server.py", "site.css", "site.js", "index.html"):
            shutil.copyfile(HERE / name, output / name)
        for key, data in definitions.items():
            (output / f"{key}.json").write_bytes(data)
    print("Verified", len(definitions), "Oddot connector definitions and client pins")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--stage", type=Path, help="New, empty destination for the service and public definitions")
    mode.add_argument("--update-pins", action="store_true", help="Refresh the reviewed client's digest table")
    args = parser.parse_args()
    build(args.stage, args.update_pins)
