"""Foundation-only world checks, with no GUI, credentials or hardware access.

Run the actual storage and preflight implementations in fresh subprocesses.
This catches path-normalization and cfprefsd behavior Python cannot model.
"""

import json
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]


def _swift_source():
    overlay = (HERE / "app/SandboxOverlay.swift").read_text()
    sources = HERE.parent / "macOS/Jarvis"
    connector = (sources / "LocalConnector.swift").read_text()
    dream = (sources / "DreamHarness.swift").read_text()
    initial = (sources / "FirstDreamIndex.swift").read_text()
    delta = (sources / "DreamDeltaIndex.swift").read_text()
    defaults = overlay[
        overlay.index("private typealias JSONObject") : overlay.index(
            "private struct ControlError"
        )
    ]
    preflight = overlay[
        overlay.index("    static func requireIsolatedHome()") : overlay.index(
            "    private init() {"
        )
    ]
    reader = connector[
        connector.index("    static func read(_ url:") : connector.index(
            "    private static func validate("
        )
    ]
    return (
        "import Foundation\nimport Darwin\n"
        + defaults
        + "struct LocalConnector {\n    enum Problem: Error { case missing, size, invalid }\n"
        + reader
        + """}
struct SandboxRuntime {
    private static let env = ProcessInfo.processInfo.environment
    static let enabled = env["JARVIS_SANDBOX"] == "1"
"""
        + preflight
        + """}
enum MemoryTools { enum Issue: Error { case unavailable } }
enum DreamManifest { typealias Problem = MemoryTools.Issue }
enum Initial {
"""
        + initial[
            initial.index("    static let filename =") : initial.index(
                "    static func build("
            )
        ]
        + """}
enum Delta {
"""
        + delta[
            delta.index("    static let filename =") : delta.index("    let file: URL")
        ]
        + delta[
            delta.index("    fileprivate static func physicalPath(") : delta.index(
                "    static func build("
            )
        ]
        + """}
enum Harness {
"""
        + dream[
            dream.index("    private static func folder(") : dream.index(
                "    private static let stagedName"
            )
        ]
        + """
    static func scratch() -> URL { folder(UUID()) }
}
SandboxRuntime.requireIsolatedHome()
if CommandLine.arguments.contains("--scratch") {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let tmp = home.deletingLastPathComponent().appendingPathComponent("tmp", isDirectory: true)
    let job = Harness.scratch()
    guard job.deletingLastPathComponent().path == tmp.path else { exit(1) }
    try fm.createDirectory(at: job, withIntermediateDirectories: false)
    for (stem, name, check) in [
        ("Jarvis-FirstIndex-", Initial.filename, Initial.physicalPath),
        ("Jarvis-DeltaIndex-", Delta.filename, Delta.physicalPath)
    ] {
        let folder = tmp.appendingPathComponent(stem + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        for allowed in [job, folder] {
            let file = allowed.appendingPathComponent(name)
            guard let physical = realpath(allowed.path, nil) else { exit(2) }
            defer { free(physical) }
            guard (try? check(file)) == String(cString: physical) + "/" + name else { exit(2) }
        }
        let link = tmp.appendingPathComponent(stem + UUID().uuidString)
        try fm.createSymbolicLink(at: link, withDestinationURL: home)
        for disallowed in [home, tmp, link] {
            guard (try? check(disallowed.appendingPathComponent(name))) == nil else { exit(3) }
        }
    }
    print("scratch OK")
    exit(0)
}
let store = UserDefaults.standard
let name = store.string(forKey:"userName") ?? "-"
print(name,store.bool(forKey:"enabled"),store.integer(forKey:"choice"))
if CommandLine.arguments.contains("--write") {
    store.set(name + "-saved", forKey:"userName")
    store.set(true, forKey:"enabled")
    store.set(44, forKey:"choice")
    store.removeObject(forKey:"obsolete")
}
"""
    )


@unittest.skipUnless(sys.platform == "darwin", "macOS Foundation required")
class SwiftWorldIsolation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # In particular, /tmp resolves to /private/tmp, and app-control.json
        # doesn't exist until after startup.
        temp = tempfile.TemporaryDirectory(prefix="jarvis-world-", dir="/tmp")
        cls.addClassCleanup(temp.cleanup)
        cls.root = Path(temp.name).resolve()
        cls.binary = cls.root / "check"
        source = cls.root / "entry.swift"
        source.write_text(_swift_source())
        developer = subprocess.check_output(
            ["bash", "macOS/Tools/developer-dir.sh"], text=True, cwd=HERE.parent
        ).strip()
        subprocess.run(
            ["xcrun", "swiftc", "-D", "JARVIS_SANDBOX", source, "-o", cls.binary],
            env=dict(os.environ, DEVELOPER_DIR=developer),
            timeout=90,
            check=True,
        )

    def world(self, key, root=None):
        root = root or self.root
        world = root / key
        home = world / "home"
        prefs = home / "Library/Preferences/local.jarvis.sandbox.plist"
        (world / "tmp").mkdir(parents=True, mode=0o700)
        prefs.parent.mkdir(parents=True, mode=0o700)
        (home / ".codex").mkdir(mode=0o700)
        (world / "world.json").write_text(
            json.dumps({"name": key, "preset": "daily-rich"})
        )
        prefs.write_bytes(plistlib.dumps({"userName": key, "obsolete": True}))
        env = {
            "PATH": "/usr/bin:/bin",
            "HOME": str(home),
            "CFFIXED_USER_HOME": str(home),
            "TMPDIR": str(world / "tmp") + "/",
            "CODEX_HOME": str(home / ".codex"),
            "JARVIS_SANDBOX": "1",
            "JARVIS_SANDBOX_ROOT": str(root),
            "JARVIS_SANDBOX_WORLD": key,
            "JARVIS_SANDBOX_CONTROL_FILE": str(world / "tmp/app-control.json"),
        }
        return prefs, env

    def probe(self, env, code=0, write=False):
        args = [self.binary] + (["--write"] if write else [])
        result = subprocess.run(
            args, env=env, capture_output=True, text=True, timeout=10, check=False
        )
        self.assertEqual(result.returncode, code, result.stderr)
        return result.stdout.strip()

    def test_world_preflight_rejects_misdirected_paths_before_writing(self):
        prefs, env = self.world("check_paths")
        original = prefs.read_bytes()
        for key in (
            "HOME",
            "CFFIXED_USER_HOME",
            "TMPDIR",
            "CODEX_HOME",
            "JARVIS_SANDBOX",
            "JARVIS_SANDBOX_ROOT",
            "JARVIS_SANDBOX_WORLD",
            "JARVIS_SANDBOX_CONTROL_FILE",
            "JARVIS_SANDBOX_AGENT_MODE",
        ):
            with self.subTest(variable=key):
                self.probe(dict(env, **{key: str(self.root / "other")}), 64, write=True)
                self.assertEqual(original, prefs.read_bytes())
        prefs.parent.rename(prefs.parent.with_name("moved"))
        prefs.parent.symlink_to(
            prefs.parent.with_name("moved"), target_is_directory=True
        )
        self.probe(env, 64, write=True)
        self.assertEqual(original, prefs.read_bytes())

    def test_dream_and_indices_share_world_scratch(self):
        for location in ("/tmp", None, HERE / ".build"):
            if location is not None and not Path(location).is_dir():
                continue
            with (
                self.subTest(root=location),
                tempfile.TemporaryDirectory(
                    prefix="Jarvis test ", dir=location
                ) as base,
            ):
                _, env = self.world("scratch", Path(base).resolve())
                result = subprocess.run(
                    [self.binary, "--scratch"],
                    env=env,
                    capture_output=True,
                    text=True,
                    timeout=10,
                    check=False,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), "scratch OK")

    def test_world_preflight_rejects_linked_runtime_files(self):
        prefs, env = self.world("linked_files")
        tmp = Path(env["TMPDIR"])
        target = self.root / "fixture.plist"
        prefs.rename(target)
        original = target.read_bytes()
        for path in (prefs, tmp / "app-defaults.plist", tmp / "app-control.json"):
            for link in (os.symlink, os.link):
                with self.subTest(path=path.name, link=link.__name__):
                    link(target, path)
                    try:
                        self.probe(env, 64, write=True)
                        self.assertEqual(target.read_bytes(), original)
                    finally:
                        path.unlink()

    def test_persistence_and_reset_are_scoped(self):
        a, first = self.world("world_A")
        b, second = self.world("world_B")
        original = a.read_bytes()
        self.assertEqual(self.probe(first, write=True), "world_A false 0")
        self.assertNotIn("obsolete", plistlib.loads(a.read_bytes()))
        self.assertEqual(self.probe(second), "world_B false 0")
        self.assertEqual(self.probe(first), "world_A-saved true 44")
        self.assertEqual(self.probe(second, write=True), "world_B false 0")
        a.write_bytes(original)
        self.assertEqual(self.probe(first), "world_A false 0")
        self.assertEqual(self.probe(second), "world_B-saved true 44")
        self.assertEqual(plistlib.loads(b.read_bytes())["userName"], "world_B-saved")


if __name__ == "__main__":
    unittest.main()
