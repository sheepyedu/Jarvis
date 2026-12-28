"""Concurrent checks must not depend on a ZIP left by another checkout."""

import json
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def test_standalone_archive_probe_without_reader(tmp_path):
    source = Path(__file__).resolve().parents[1]
    adapter = tmp_path / "wechat.py"
    shutil.copyfile(source / "oddot_connectors/wechat.py", adapter)
    sample = source / "packages/wechat/example.chatlab.json"
    result = subprocess.run(
        [sys.executable, "-I", "-S", adapter, "probe", sample],
        check=True,
        capture_output=True,
    )
    data = json.loads(result.stdout)
    assert data["messages"] == 2 and "rows" not in data


def test_prepare_package_in_clean_checkout(tmp_path):
    source = Path(__file__).resolve().parents[1]
    script = tmp_path / "connectors/tools/package_wechat.py"
    index = tmp_path / "macOS/Oddot/WeChatPackageIndex.swift"
    package = tmp_path / "connectors/packages/Oddot-WeChat.zip"
    script.parent.mkdir(parents=True)
    index.parent.mkdir(parents=True)
    shutil.copyfile(source / "tools/package_wechat.py", script)
    shutil.copytree(source / "packages/wechat", package.parent / "wechat")

    def invoke(*args):
        return subprocess.run(
            [sys.executable, "-I", script, *args], check=False, capture_output=True
        )

    invoke().check_returncode()
    invoke("--check").check_returncode()
    original = package.read_bytes()
    package.unlink()
    assert invoke("--check").returncode != 0
    fixtures = [tmp_path / name for name in ("python.zip", "swift.zip")]
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = pool.map(lambda path: invoke("--fixture", path), fixtures)
        for result in results:
            result.check_returncode()
    assert all(path.read_bytes() == original for path in fixtures)
    assert not package.exists()

    # An old release ZIP must still fail --check but not affect testing.
    package.write_bytes(b"stale")
    assert invoke("--check").returncode != 0
    fresh = tmp_path / "fresh.zip"
    invoke("--fixture", fresh).check_returncode()
    assert fresh.read_bytes() == original
    assert package.read_bytes() == b"stale"
    index.write_bytes(b"stale")
    fresh.unlink()
    assert invoke("--fixture", fresh).returncode != 0
    assert index.read_bytes() == b"stale"
    assert not fresh.exists()
