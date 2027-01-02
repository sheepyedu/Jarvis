"""Explicit, per-user installation of the native macOS Lark CLI."""

import hashlib
import io
import os
import platform
import shutil
import sys
import tarfile
import tempfile
import time
from pathlib import Path
from urllib.parse import urlsplit

import requests

from . import global_cli
from .transport import Problem

# Pin the release AND both GitHub asset digests here. Never trust a digest
# fetched alongside the executable, or a URL supplied over the setup pipe.
VERSION = "1.0.102"
DIGESTS = {
    "arm64": "617b9463383cf9b66ec45f5c9b14c4b5a159481083b7e081cc9e38ce2e5e61e9",
    "amd64": "440860ca07e4fecbe0e236b5b02dd3348156dd8294bf87c8b0b85fbc31fe1382",
}


def architecture():
    if sys.platform == "darwin":
        return {"arm64": "arm64", "x86_64": "amd64"}.get(platform.machine())


def download(arch):
    name = f"lark-cli-{VERSION}-darwin-{arch}.tar.gz"
    url = f"https://github.com/larksuite/cli/releases/download/v{VERSION}/{name}"
    deadline = time.monotonic() + 180
    with requests.Session() as session:
        session.trust_env = False  # No implicit .netrc credentials.
        for _ in range(2):
            with session.get(
                url, stream=True, timeout=(10, 30), allow_redirects=False
            ) as response:
                if response.is_redirect:
                    url = response.headers["Location"]
                    target = urlsplit(url)
                    if (
                        target.scheme != "https"
                        or target.netloc != "release-assets.githubusercontent.com"
                    ):
                        break
                    continue
                response.raise_for_status()
                data = bytearray()
                for chunk in response.iter_content(128 * 1024):
                    data.extend(chunk)
                    if len(data) > 24 << 20 or time.monotonic() > deadline:
                        raise Problem("cli_install_failed")
                return data
    raise Problem("cli_install_failed")


def install():
    arch = architecture()
    if arch not in DIGESTS:
        raise Problem("cli_install_failed")
    try:
        directory = global_cli.managed_directory()
        directory.mkdir(mode=0o700, exist_ok=True, parents=True)
        target = directory / "lark-cli"
        if not global_cli.private_directory(directory) or target.is_symlink():
            raise Problem("cli_install_failed")
        data = download(arch)
        if hashlib.sha256(data).hexdigest() != DIGESTS[arch]:
            raise Problem("cli_install_failed")
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
            member = archive.getmember("lark-cli")
            if not member.isfile() or not 0 < member.size <= 96 << 20:
                raise Problem("cli_install_failed")
            # Copy one regular file only. No archive paths or modes are applied.
            with tempfile.TemporaryDirectory(dir=directory) as scratch:
                staged = Path(scratch) / "lark-cli"
                with archive.extractfile(member) as source, staged.open("xb") as out:
                    shutil.copyfileobj(source, out)
                staged.chmod(0o700)
                os.replace(staged, target)
    except (OSError, ValueError, KeyError, tarfile.TarError, requests.RequestException):
        raise Problem("cli_install_failed") from None
