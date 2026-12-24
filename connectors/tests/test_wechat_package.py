"""The guide check can prepare missing data but must never repair stale inputs."""

import shutil
import subprocess
import sys
from pathlib import Path


def test_prepare_package_in_clean_checkout(tmp_path):
    source = Path(__file__).resolve().parents[1]
    script = tmp_path / "connectors/tools/package_wechat.py"
    index = tmp_path / "macOS/Jarvis/WeChatPackageIndex.swift"
    package = tmp_path / "connectors/packages/Jarvis-WeChat.zip"
    script.parent.mkdir(parents=True)
    index.parent.mkdir(parents=True)
    shutil.copyfile(source / "tools/package_wechat.py", script)
    shutil.copytree(source / "packages/wechat", package.parent / "wechat")

    def invoke(*args):
        return subprocess.run(
            [sys.executable, "-I", script, *args], check=False, capture_output=True
        )

    invoke().check_returncode()
    original = package.read_bytes()
    package.unlink()
    assert invoke("--check").returncode != 0
    assert not package.exists()
    invoke("--ensure").check_returncode()
    assert package.read_bytes() == original
    invoke("--check").check_returncode()

    package.write_bytes(b"stale")
    assert invoke("--ensure").returncode != 0
    assert package.read_bytes() == b"stale"
    package.unlink()
    index.write_bytes(b"stale")
    assert invoke("--ensure").returncode != 0
    assert index.read_bytes() == b"stale"
    assert not package.exists()
