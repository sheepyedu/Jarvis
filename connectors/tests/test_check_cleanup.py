"""Exercise the repository check runner with synthetic scratch trees only."""

import errno
import os
import runpy
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

import pytest


@pytest.fixture
def runner():
    main = runpy.run_path(str(Path(__file__).resolve().parents[2] / "check"))["main"]
    # Patch only the isolated runner, never pytest's own filesystem operations.
    scope = main.__globals__
    scope["os"] = SimpleNamespace(**vars(os))
    return SimpleNamespace(**scope)


def test_cleanup_does_not_follow_symlinks(runner, tmp_path):
    root = tmp_path / "scratch"
    root.mkdir()
    outside = tmp_path / "outside"
    outside.mkdir()
    (outside / "keep").touch()
    (root / "link").symlink_to(outside, target_is_directory=True)
    (root / "broken").symlink_to(outside / "missing")
    runner.cleanup_scratch(root)
    assert (outside / "keep").exists() and not root.exists()


def test_cleanup_prunes_volume_before_traversal(runner, tmp_path):
    root = tmp_path / "scratch"
    volume = root / "home/Library/Developer/CoreSimulator/Volumes/Runtime"
    volume.mkdir(parents=True)
    marker = volume / "RestoreVersion.plist"
    marker.touch()
    (volume.parent / "ordinary").touch()
    (root / "after").touch()

    def stat(name, **kwargs):
        if name == "Runtime":
            return SimpleNamespace(st_dev=-1)
        return os.stat(name, **kwargs)

    runner.os.stat = stat
    runner.cleanup_scratch(root)
    assert marker.exists()
    assert not (volume.parent / "ordinary").exists() and not (root / "after").exists()


@pytest.mark.parametrize(
    "operation,code", [("unlink", errno.EROFS), ("rmdir", errno.EBUSY)]
)
def test_cleanup_keeps_only_blocked_paths(runner, tmp_path, capsys, operation, code):
    root = tmp_path / "scratch"
    home = root / "home"
    home.mkdir(parents=True)
    blocked = home / ("RestoreVersion.plist" if operation == "unlink" else "Runtime")
    if operation == "unlink":
        blocked.touch()
    else:
        blocked.mkdir()
    (home / "sibling").touch()
    (root / "modules").mkdir()

    def remove(name, **kwargs):
        if name == blocked.name:
            raise OSError(code, os.strerror(code), name)
        return getattr(os, operation)(name, **kwargs)

    setattr(runner.os, operation, remove)
    runner.cleanup_scratch(root)
    assert "WARN" in capsys.readouterr().err
    assert (
        blocked.exists()
        and not (home / "sibling").exists()
        and not (root / "modules").exists()
    )
    setattr(runner.os, operation, getattr(os, operation))
    runner.cleanup_scratch(root)
    assert not root.exists()


@pytest.mark.parametrize("code", [errno.EACCES, errno.EIO, errno.ENOTEMPTY])
def test_unrelated_cleanup_errors_fail(runner, tmp_path, code):
    root = tmp_path / "scratch"
    root.mkdir()
    runner.os.rmdir = Mock(side_effect=OSError(code, os.strerror(code)))
    with pytest.raises(OSError) as error:
        runner.cleanup_scratch(root)
    assert error.value.errno == code


@pytest.mark.parametrize("status", [0, 1])
def test_mount_does_not_change_suite_exit_status(
    runner, tmp_path, capsys, monkeypatch, status
):
    def run(*args, env, **kwargs):
        (Path(env["HOME"]) / "RestoreVersion.plist").touch()
        if status:
            raise subprocess.CalledProcessError(status, args)

    monkeypatch.setattr(sys, "argv", ["check", "python"])
    runner.os.umask = Mock()
    runner.os.unlink = Mock(side_effect=OSError(errno.EROFS, "Read-only file system"))
    runner.main.__globals__.update(
        ROOT=tmp_path,
        PYTHON=Path(sys.executable),
        run=run,
        resource=Mock(),
        shutil=Mock(which=Mock(return_value=None)),
    )
    assert runner.main() == status
    out, err = capsys.readouterr()
    assert "WARN" in err and "Jarvis checks" in out
    assert ("FAIL connectors" if status else "PASS connectors") in out
