"""Offline launcher regressions. No desktop application or external account is used."""

import contextlib
import fcntl
import json
import os
import plistlib
import runpy
import sqlite3
import subprocess
import sys
import tempfile
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
from simulators.connectors import inject_local_source
from worlds import builder, launch

CLI = SimpleNamespace(
    **{k: v for k, v in runpy.run_path(str(HERE / "sandbox")).items() if not k.startswith("_")}
)
ARGS = SimpleNamespace(real_agent=False, headless=True)


class WorldChecks(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="Jarvis 模拟 QA ")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.worlds = self.root / "worlds"
        env = patch.dict(
            os.environ,
            {
                "HOME": str(self.root),
                "JARVIS_SANDBOX_ROOT": str(self.worlds),
                "JARVIS_SANDBOX_WORLD": "",
                "OPENAI_API_KEY": "synthetic-secret",
                "JARVIS_SANDBOX_AGENT_MODE": "real",
                "SHELL": "/do/not/inherit",
            },
        )
        env.start()
        self.addCleanup(env.stop)

    def cli(self, *args):
        return subprocess.run(
            [sys.executable, "-IB", HERE / "sandbox", "--json", *args],
            cwd=self.root,
            text=True,
            capture_output=True,
            timeout=10,
            check=False,
        )

    def test_all_presets_and_reset(self):
        for preset in builder.PRESETS:
            with self.subTest(preset=preset):
                world = builder.create_world(preset, preset, temporary=True)
                record = builder.metadata(world)
                self.assertEqual(record["preset"], preset)
                self.assertTrue(record["temporary"])
                self.assertEqual(builder.ensure_world(preset, preset), world)
                self.assertEqual(
                    len(builder.read_json(world / "home" / builder.SUPPORT / "memory/library-v1.json")),
                    0 if preset == "fresh" else 15,
                )
                world.joinpath("home/marker").touch()
                builder.reset_world(preset)
                self.assertFalse(world.joinpath("home/marker").exists())
                self.assertTrue(builder.metadata(world)["temporary"])
                self.assertNotEqual(builder.metadata(world)["world_id"], record["world_id"])
                with self.assertRaisesRegex(ValueError, "replaced"):
                    builder.delete_world(preset, expected_id=record["world_id"])
                with (
                    self.assertRaisesRegex(ValueError, "changed"),
                    launch.lease(world, ARGS, expected_id=record["world_id"]),
                ):
                    self.fail("replaced profile leased")
                builder.delete_world(preset)

    def test_dream_history_resumes_from_completed_initial_pass(self):
        for preset in builder.PRESETS:
            with self.subTest(preset=preset):
                world = builder.create_world(preset, preset)
                folder = world / "home" / builder.SUPPORT / "dreaming"
                if preset == "fresh":
                    self.assertFalse((folder / "history-v1.json").exists())
                    continue
                now = datetime.fromisoformat(builder.metadata(world)["default_clock_iso"])
                history = builder.read_json(folder / "history-v1.json")
                initial = builder.read_json(folder / "initial-v1.json")
                self.assertEqual(history["initialStart"], initial["start"])
                self.assertEqual(initial["end"] - initial["start"], 30 * 86400)
                self.assertLessEqual(initial["end"], history["cursor"])
                self.assertEqual(history["nextDaily"], builder.swift(now.replace(hour=0, minute=0)))
                self.assertEqual(history["cursor"], history["entries"][-1]["end"])
                self.assertEqual(
                    history["cursor"], builder.swift(now.replace(hour=now.hour // 2 * 2, minute=0))
                )
                if preset == "edge-faults":
                    self.assertEqual(history["lastError"], history["retry"]["code"])
                    self.assertEqual(history["retry"]["next"], builder.swift(now) + 900)
                    self.assertEqual(history["cursor"], builder.swift(now.replace(hour=20, minute=0)))

    def test_open_revalidates_even_an_executable_cache(self):
        exe = self.root / "cached"
        exe.touch(mode=0o700)
        with (
            patch.dict(CLI.build_if_missing.__globals__, {"APP": exe}),
            patch.object(subprocess, "run") as build,
        ):
            CLI.build_if_missing()
            self.assertEqual(build.call_args.args[0], ["/bin/bash", CLI.BUILD])
            self.assertTrue(build.call_args.kwargs["check"])
            exe.unlink()
            with self.assertRaisesRegex(RuntimeError, "Missing executable"):
                CLI.build_if_missing()

    def test_run_lock_and_environment(self):
        world = builder.create_world("并发", "edge-faults")
        with launch.lease(world, ARGS) as env:
            self.assertEqual(env["JARVIS_SANDBOX_AGENT_MODE"], "sim")
            self.assertEqual(env["CFFIXED_USER_HOME"], str(world / "home"))
            self.assertEqual(env["CODEX_HOME"], str(world / "home/.codex"))
            self.assertEqual(env["JARVIS_SANDBOX_CONTROL_FILE"], str(world / "tmp/app-control.json"))
            self.assertNotIn("synthetic-secret", str(env))
            self.assertNotIn("/do/not/inherit", str(env))
            self.assertTrue(builder.running(world))
            self.assertTrue(builder.list_worlds()[0]["running"])
            self.assertEqual(self.cli("world", "delete", world.name).returncode, 1)
            self.assertFalse((world / "tmp/app-control.json").exists())
            for fn in (
                lambda: builder.clone_world(world.name, "copy"),
                lambda: builder.reset_world(world.name),
            ):
                with self.assertRaisesRegex(ValueError, "running"):
                    fn()
            with self.assertRaisesRegex(ValueError, "running"), launch.lease(world, ARGS):
                self.fail("double lease")
        self.assertFalse(builder.running(world))
        with self.assertRaisesRegex(RuntimeError, "crash"), launch.lease(world, ARGS):
            raise RuntimeError("simulated crash")
        self.assertFalse((world / "tmp/launcher.json").exists())

    def test_concurrent_lease_contenders_have_one_owner(self):
        world = builder.create_world("simultaneous", "fresh")
        contenders = threading.Barrier(5, timeout=5)
        attempts = threading.Barrier(5, timeout=5)

        def contender(_):
            contenders.wait()
            try:
                with launch.lease(world, ARGS):
                    attempts.wait()
                    return True
            except ValueError as exc:
                self.assertIn("already running", str(exc))
                attempts.wait()
                return False

        with ThreadPoolExecutor(max_workers=5) as pool:
            self.assertEqual(sum(pool.map(contender, range(5))), 1)
        self.assertFalse(builder.running(world))

    def test_failed_service_start_does_not_remove_a_successor_manifest(self):
        world = builder.create_world("startup", "fresh")
        marker = world / "tmp/sandboxd.json"
        fake_child = Mock(pid=7123, returncode=7)
        fake_child.poll.return_value = 7
        with (
            launch.lease(world, ARGS) as env,
            patch.object(subprocess, "Popen", return_value=fake_child),
            patch.object(os, "killpg", side_effect=ProcessLookupError) as stop_group,
        ):
            for owner in (7123, 8345):
                builder.write(marker, {"pid": owner, "port": 1234})
                with (
                    self.assertRaisesRegex(RuntimeError, "exited with code 7"),
                    CLI.service_process(world, env, "sandboxd", ["not-a-real-executable"]),
                ):
                    self.fail("A failed service cannot be ready")
                self.assertEqual(marker.exists(), owner != fake_child.pid)
            self.assertTrue(all(call.args[0] == fake_child.pid for call in stop_group.call_args_list))

    def test_lock_before_manifest_and_bad_markers(self):
        world = builder.create_world("busy", "fresh")
        fd = os.open(world / "tmp", os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            with self.assertRaises(ValueError):
                builder.delete_world(world.name)
        finally:
            os.close(fd)
        for raw in ("{}", "[]", '{"pid":true}', "{", '{"pid":-1}', '{"pid":9999999999999999}'):
            (world / "tmp/launcher.json").write_text(raw)
            with self.assertRaisesRegex(ValueError, "running"):
                builder.reset_world(world.name)
        (world / "tmp/launcher.json").unlink()
        self.assertFalse(builder.running(world))

    def test_manual_world_clean_and_reports(self):
        named = builder.create_world("e2e-user-0123456789ab", "fresh")
        auto = builder.create_world("tmp", "fresh", temporary=True)
        clone = builder.clone_world(auto.name, "e2e-fork-0123456789ab")
        busy = builder.create_world("active", "fresh", temporary=True)
        reports = self.root / "reports"
        owned = reports / "20260220-110000-000000"
        custom = reports / "20260220-110000-000001"
        unfinished = reports / "20260220-110000-000002"
        for item in (owned, custom, unfinished):
            item.mkdir(parents=True)
            builder.write(
                item / "report.json",
                {
                    "temporary": item != custom,
                    "completed": item != unfinished,
                    "report_dir": str(item),
                    "scenarios": [],
                    "summary": {},
                },
            )
        with patch.dict(CLI.clean.__globals__, {"ROOT": self.root, "emit": Mock()}):
            with launch.lease(busy, ARGS):
                CLI.clean(False)
                self.assertTrue(owned.exists())
                self.assertTrue(busy.exists())
                self.assertFalse(auto.exists())
            CLI.clean(False)
            self.assertFalse(busy.exists())
            self.assertFalse(owned.exists())
            self.assertTrue(custom.exists())
            self.assertTrue(clone.exists())
            self.assertTrue(named.exists())
            CLI.clean(True)
        self.assertTrue(unfinished.exists())
        self.assertFalse(named.exists())
        self.assertFalse(clone.exists())
        self.assertTrue(custom.exists())

    def test_concurrent_creator_and_cli_errors(self):
        with ThreadPoolExecutor(max_workers=3) as executor:
            results = list(
                executor.map(lambda _: self.cli("world", "create", "one", "--preset", "fresh"), range(3))
            )
        self.assertEqual(sorted(p.returncode for p in results), [0, 1, 1])
        for result in results:
            payload = json.loads(result.stdout)
            self.assertIn("error" if result.returncode else "world_id", payload)
        self.assertEqual(len(builder.list_worlds()), 1)
        for args in [("world", "delete", "../other"), ("test", "--repeat", "0"), ("test", "all", "01")]:
            res = self.cli(*args)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("error", json.loads(res.stdout))
        self.assertTrue((self.worlds / "one").is_dir())

    def test_unmanaged_template_and_corrupt_metadata_are_preserved(self):
        path = builder.templates_root() / "fresh"
        path.mkdir(parents=True)
        (path / ".version").write_text("owner's release")
        with self.assertRaisesRegex(ValueError, "unmanaged"):
            builder.create_world("one", "fresh")
        self.assertEqual((path / ".version").read_text(), "owner's release")
        foreign = self.worlds / "user"
        (foreign / "tmp").mkdir(parents=True)
        (foreign / "home").mkdir()
        builder.write(
            foreign / "world.json", {"name": "user", "preset": "fresh", "default_permissions": {}}
        )
        with self.assertRaises(ValueError):
            builder.delete_world("user")
        self.assertTrue(foreign.exists())

    def test_failed_reset_preserves_previous_directory(self):
        world = builder.create_world("rollback", "fresh")
        (world / "home/marker").write_bytes(b"retained")
        rename = Path.rename

        def fail_once(path, target):
            if path.name == "new":
                raise OSError("forced publish failure")
            return rename(path, target)

        with patch.object(Path, "rename", fail_once), self.assertRaisesRegex(OSError, "publish"):
            builder.reset_world(world.name)
        self.assertEqual((world / "home/marker").read_bytes(), b"retained")

    def test_failed_publish_and_failed_recovery_leave_the_original_intact(self):
        world = builder.create_world("original", "fresh")
        (world / "home/marker").write_bytes(b"sample")
        rename = Path.rename

        def fail_after_move(path, target):
            if path.name == "new" or path.name.startswith(".rollback-"):
                raise OSError("simulated I/O failure")
            return rename(path, target)

        with patch.object(Path, "rename", fail_after_move), self.assertRaisesRegex(OSError, "preserved at"):
            builder.reset_world(world.name)
        (rollback,) = self.worlds.glob(".rollback-*")
        self.assertEqual(builder.list_worlds(), [])
        self.assertEqual((rollback / "home/marker").read_bytes(), b"sample")

    def test_links_and_production_aliases(self):
        world = builder.create_world("リンク", "fresh")
        outside = self.root / "outside"
        outside.write_bytes(b"untouched")
        for target in (world / "tmp/bad", world / "home/bad"):
            for link in [
                lambda target=target: target.symlink_to(outside),
                lambda target=target: os.link(outside, target),
            ]:
                link()
                with self.assertRaises(ValueError), launch.lease(world, ARGS):
                    self.fail("unsafe link accepted")
                if target.parent.name == "home":
                    with self.assertRaises(ValueError):
                        builder.clone_world(world.name, "unsafe")
                target.unlink()
        self.assertEqual(outside.read_bytes(), b"untouched")
        alias = self.root / "alias"
        alias.symlink_to(self.root / ".codex")
        for bad in [
            self.root,
            alias,
            self.root / ".CoDeX",
            self.root / builder.SUPPORT / "child",
            self.root / "foo:bar",
        ]:
            with patch.dict(os.environ, {"JARVIS_SANDBOX_ROOT": str(bad)}), self.assertRaises(ValueError):
                builder.worlds_root()

    def test_clone_rebases_both_profiles_and_preserves_body(self):
        original = builder.create_world("source", "remote-cluster")
        home = original / "home"
        root = home / builder.SUPPORT
        for key in ("client.token", "internal.token"):
            (root / "filter" / key).write_text("dummy")
        (home / ".codex/auth.json").write_text("not-real")
        (home / "remote-nodes/gpu-1/codex-home/auth.json").write_text("not-real")
        history = []
        for source in ("local-codex", "remote-codex"):
            path = Path(inject_local_source(original, source, {"text": "fixture"})["path"])
            with path.open("ab") as out:
                out.write(b"{broken")
            history.append(path)
        with contextlib.closing(sqlite3.connect(root / "codex/refs.sqlite3")) as db, db:
            db.execute("insert into files values(?,?,?,?)", ("local", str(home / "foo"), "codex", 2))
            db.execute("insert into links values(?,?,?,?)", ("local", "s", "id", str(home / "log")))
        clone = builder.clone_world(original.name, "copy")
        self.assertEqual(list((clone / "tmp").iterdir()), [])
        self.assertFalse(list((clone / "home").rglob("auth.json")))
        self.assertFalse(list((clone / "home" / builder.SUPPORT / "filter").glob("*.token")))
        self.assertTrue((home / ".codex/auth.json").exists())
        for path in history:
            copy = clone / path.relative_to(original)
            head, body = copy.read_bytes().split(b"\n", 1)
            self.assertTrue(json.loads(head)["payload"]["cwd"].startswith(str(clone / "home")))
            self.assertEqual(body, path.read_bytes().split(b"\n", 1)[1])
        with contextlib.closing(
            sqlite3.connect(clone / "home" / builder.SUPPORT / "codex/refs.sqlite3")
        ) as db:
            for field, table in [("path", "files"), ("journal", "links"), ("history", "threads")]:
                value = db.execute(f"SELECT {field} FROM {table}").fetchone()[0]
                self.assertTrue(value.startswith(str(clone / "home") + "/"))
        prefs = clone / "home" / builder.PLIST
        prefs.write_bytes(plistlib.dumps({"jarvis.home.access.v1": "memory", "secret": "sample"}))
        self.assertEqual(launch.app_command(clone, "Synthetic"), ["Synthetic"])

    def test_clone_omits_private_profiles_and_rebinds_recording_origins(self):
        source = builder.create_world("seed", "remote-cluster")
        home = source / "home"
        locations = (
            ".codex/config.toml",
            "remote-nodes/dev-1/codex-home/.env",
            ".ssh/id_test",
            ".claude/.credentials.json",
            ".gemini/oauth_creds.json",
            ".config/gh/hosts.yml",
            ".dsh/config.yml",
            builder.SUPPORT / "wecom/authorization/account",
            "Library/WebKit/Tokens/tmp",
            "Library/Keychains/sample",
        )
        for item in locations:
            builder.write(home / item, b"placeholder")
        props = plistlib.loads((home / builder.PLIST).read_bytes())
        props.update(
            {
                "jarvis.assistant.keychainAccount": "test-only",
                "jarvis.assistant.useResponses.v1": True,
                "jarvis.assistant.url": "https://example.invalid",
                "jarvis.cli.codex.fallback": str(home / "cli/codex"),
                "workspace": (home / "Projects/Atlas").as_uri(),
            }
        )
        (home / builder.PLIST).write_bytes(plistlib.dumps(props))
        archived = Path(".codex/archived_sessions/rollout-1.jsonl")
        builder.write(
            home / archived,
            json.dumps({"type": "session_meta", "payload": {"cwd": str(home)}}).encode() + b"\n",
        )
        recording = builder.SUPPORT / "just-press-record/events.sqlite3"
        with contextlib.closing(sqlite3.connect(home / recording)) as db, db:
            db.execute(
                "INSERT INTO origins VALUES (?,1,2,'fixture')", (str(home / "Recordings/Atlas.wav"),)
            )
        copy = builder.clone_world(source.name, "fork") / "home"
        for item in locations:
            self.assertFalse((copy / item).exists(), item)
            self.assertEqual((home / item).read_bytes(), b"placeholder")
        self.assertEqual(json.loads((copy / archived).read_text())["payload"]["cwd"], str(copy))
        revised = plistlib.loads((copy / builder.PLIST).read_bytes())
        self.assertFalse(any(k.startswith("jarvis.assistant.") for k in revised))
        self.assertNotIn("jarvis.cli.codex.fallback", revised)
        self.assertEqual(revised["workspace"], (copy / "Projects/Atlas").as_uri())
        self.assertEqual(revised["userName"], props["userName"])
        with contextlib.closing(sqlite3.connect(copy / recording)) as db:
            self.assertEqual(
                db.execute("SELECT path FROM origins").fetchone()[0], str(copy / "Recordings/Atlas.wav")
            )

    def test_failed_start_keeps_later_owner(self):
        world = builder.create_world("lease", "fresh")
        replacement = {"pid": os.getpid(), "run_id": "another"}
        with launch.lease(world, ARGS):
            builder.write(world / "tmp/launcher.json", replacement)
        self.assertEqual(builder.read_json(world / "tmp/launcher.json"), replacement)

    def test_voice_start_and_restore_agent_mode_on_error(self):
        world = builder.create_world("edge", "edge-faults")
        calls = []
        prior = {"mode": "sim", "script": ["existing"], "fault": "quota", "steerAccept": False}

        def api(endpoint, path, body=None):
            calls.append((path, body))
            if path.endswith("/voice/clip"):
                return {"events": [{"type": "final", "text": "测试"}]}
            if path.endswith("/status"):
                return {"agents": prior, "events": []}
            if path.endswith("/chat/send"):
                raise RuntimeError("busy")
            return {}

        with (
            launch.lease(world, ARGS),
            patch.dict(CLI.inject.__globals__, {"call": api, "verified_endpoint": lambda w, s: ({}, {})}),
        ):
            CLI.inject(SimpleNamespace(kind="voice", scenario="normal", text="测试"), world)
            self.assertEqual([body["action"] for _, body in calls[1:]], ["start", "injectFixture"])
            with self.assertRaisesRegex(RuntimeError, "busy"):
                CLI.inject(SimpleNamespace(kind="background-chat"), world)
            self.assertEqual(calls[-1], ("/v1/agents/mode", prior))

    def test_invalid_service_identity_and_cli_flags(self):
        w = builder.create_world("contract", "fresh")
        builder.write(w / "tmp/app-control.json", {"port": 23456, "pid": 123, "token": "synthetic"})
        bad = {"ok": True, "bundleId": "local.jarvis.sandbox", "pid": 123, "world": "different"}
        with (
            patch.dict(CLI.verified_endpoint.__globals__, {"call": Mock(return_value=bad)}),
            self.assertRaises(RuntimeError),
        ):
            CLI.verified_endpoint(w, "app")
        pin = w / "tmp/sandboxd.json"
        builder.write(
            pin,
            {
                "world": w.name,
                "port": 23456,
                "pid": 123,
                "url": "http://127.0.0.1:23456",
                "token": "synthetic",
            },
        )
        with (
            patch.dict(
                CLI.verified_endpoint.__globals__,
                {"call": Mock(return_value={"ok": True, "world": w.name, "pid": 124})},
            ),
            self.assertRaisesRegex(RuntimeError, "PID"),
        ):
            CLI.verified_endpoint(w, "sandboxd")
        pin.chmod(0o644)
        with self.assertRaisesRegex(ValueError, "control"):
            CLI.manifest(w, "sandboxd")
        with (
            patch.object(
                sys,
                "argv",
                [
                    "sandbox",
                    "test",
                    "01",
                    "05",
                    "--strict",
                    "--repeat",
                    "2",
                    "--release-app",
                    "release.zip",
                ],
            ),
            patch.object(os, "execv", return_value=0) as call,
        ):
            self.assertEqual(CLI.main(), 0)
            forwarded = call.call_args[0][1]
            self.assertEqual(forwarded[3:5], ["01", "05"])
            self.assertIn("--strict", forwarded)
            self.assertEqual(forwarded[forwarded.index("--repeat") + 1], "2")
            self.assertEqual(Path(forwarded[forwarded.index("--release-app") + 1]).name, "release.zip")


if __name__ == "__main__":
    unittest.main()
