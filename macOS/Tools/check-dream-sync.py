"""Compile a temporary source snapshot and run only the offline sync scheduler checks."""

import os
import platform
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")


def main():
    with tempfile.TemporaryDirectory(prefix="JarvisSync-") as tmp:
        target = Path(tmp)
        for source in (ROOT / "Jarvis").glob("*.swift"):
            text = source.read_text()
            if source.name == "JarvisApp.swift":
                text = text[: text.index("@main struct JarvisDesktop")] + text[text.index("private struct DesktopUI") :]
            (target / source.name).write_text(text)
        (target / "DreamSyncChecks.swift").write_text((ROOT / "Tools/DreamSyncChecks.swift").read_text())
        binary = target / "sync-check"
        subprocess.run(
            [
                "xcrun", "swiftc", "-parse-as-library", "-whole-module-optimization",
                "-Onone", "-swift-version", "5", "-target", platform.machine() + "-apple-macos26.0",
                *sorted(target.glob("*.swift")), "-o", binary,
            ],
            check=True,
        )
        profile = target / "profile"
        profile.mkdir()
        subprocess.run(
            [binary], check=True, timeout=20,
            env={**os.environ, "HOME": str(profile), "CFFIXED_USER_HOME": str(profile)},
        )


if __name__ == "__main__":
    main()
