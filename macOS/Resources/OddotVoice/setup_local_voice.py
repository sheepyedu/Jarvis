#!/usr/bin/env python3
"""Install the optional local voice engine. Only NDJSON is written to stdout."""
import argparse
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request

RELEASE = "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
ZIPFORMER = "sherpa-onnx-x-asr-160ms-streaming-zipformer-transducer-zh-en-int8-2026-06-05"
MELO = "vits-melo-tts-zh_en"
PACKAGES = ["sherpa-onnx", "onnxruntime", "numpy", "scipy"]
COMPONENTS = {
    "runtime": ("venv", "Python 语音环境", "Python runtime", "https://pypi.org/project/sherpa-onnx/"),
    "silero": ("models/silero_vad.onnx", "Silero 语音检测", "Silero VAD",
               RELEASE + "asr-models/silero_vad.onnx"),
    "zipformer": ("models/" + ZIPFORMER, "Zipformer 中英识别", "Zipformer zh-en ASR",
                  RELEASE + "asr-models/" + ZIPFORMER + ".tar.bz2"),
    "melo": ("models/" + MELO, "Melo 中英合成", "Melo zh-en TTS",
             RELEASE + "tts-models/" + MELO + ".tar.bz2"),
}
# Validate downloaded weights and dictionaries before publishing a directory.
HASHES = {
    "silero": {"": "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"},
    "zipformer": {
        "encoder.int8.onnx": "aad87c04ae3a6332f14560f602b830bafa669e6d8f0db9879debc7c5071765c8",
        "decoder.onnx": "fd2ac10c5936a1411f7a68e669e8cfec882b17791dd2ca44ab9baf69bb8ab855",
        "joiner.int8.onnx": "82e88dad29301e29144565cd3b7347fa163f07ddb30ea60346b7c4c536adf4ba",
        "tokens.txt": "ad0df596d9cc60c90795409549ccf7d1c4f901bdc060dd6b2b067d9ef2fddfaf",
    },
    "melo": {
        "model.onnx": "bf30582eb1b012250a35b1a4a80e7dfbcf8485e7bb9de0d95efbbeef0e4ad86d",
        "tokens.txt": "d18664a7e12bd7ea1022ddaf951e534e136815016c5a809d6b64156bffb4369d",
        "lexicon.txt": "7236884b02435ac5d10cf69b4be40a61b45aa676b5300f0e412f185748fee528",
    },
}
STAGES = {"runtime": (0, .22), "silero": (.22, .23), "zipformer": (.23, .58), "melo": (.58, 1)}


def emit(**fields):
    print(json.dumps(fields, ensure_ascii=False), flush=True)


def progress(stage, message, fraction=0, done=0, total=0):
    start, end = STAGES[stage]
    emit(type="progress", stage=stage, percent=start + (end - start) * fraction,
         bytes_done=done, bytes_total=total, message=message)


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def run(command, timeout=600):
    # A cancellation between fork and Popen returning must not orphan a downloader
    # that can recreate the cache after cleanup. Defer it until we own the child.
    previous = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM})
    try:
        child = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 start_new_session=True, text=True, errors="replace")
    except BaseException:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous)
        raise
    with child:
        try:
            signal.pthread_sigmask(signal.SIG_SETMASK, previous)
            output, _ = child.communicate(timeout=timeout)
        except BaseException:
            if child.poll() is None:
                os.killpg(child.pid, signal.SIGKILL)
            raise
        if child.returncode:
            raise RuntimeError(output.strip()[-1200:] or "Runtime setup failed")


def ready(key, path):
    if path.is_symlink() or not path.exists():
        return False
    try:
        if key == "runtime":
            if not (path / "pyvenv.cfg").is_file():
                return False
            run([str(path / "bin/python"), "-IB", "-c",
                 "import sherpa_onnx, onnxruntime, numpy, scipy"], timeout=30)
            return True
        return all(not (path / name).is_symlink() and (path / name).is_file()
                   and digest(path / name) == expected for name, expected in HASHES[key].items())
    except (OSError, RuntimeError, subprocess.TimeoutExpired):
        return False


def size(path):
    if path.is_symlink():
        return 0
    if path.is_file():
        return path.stat().st_size
    return sum(p.stat().st_size for p in path.rglob("*") if not p.is_symlink() and p.is_file())


def status(root):
    components = []
    for key, (relative, zh, en, url) in COMPONENTS.items():
        path = root / relative
        components.append(dict(id=key, title_zh=zh, title_en=en, source_url=url,
                               ready=ready(key, path), size_bytes=size(path)))
    return dict(components=components, ready=all(c["ready"] for c in components),
                total_bytes=sum(c["size_bytes"] for c in components))


def download(url, dest, key):
    last = 0
    for attempt in range(3):
        try:
            with urllib.request.urlopen(url, timeout=35) as response, dest.open("wb") as output:
                total = int(response.headers.get("Content-Length", 0))
                done = 0
                for chunk in iter(lambda: response.read(256 * 1024), b""):
                    output.write(chunk)
                    done += len(chunk)
                    if done > 512 * 1024 * 1024:
                        raise ValueError("Unexpected download size")
                    if time.monotonic() - last > .15:
                        last = time.monotonic()
                        progress(key, dest.name, min(.86, .86 * done / max(total, 1)), done, total)
                if not done or (total and total != done):
                    raise OSError("Incomplete download")
            return
        except OSError:
            if attempt == 2:
                raise
            time.sleep(1 + attempt)


def runtime(venv, cache):
    uv = shutil.which("uv")
    python = str(venv / "bin/python")
    if uv:
        run([uv, "venv", "--no-project", "--python", sys.executable, str(venv)])
        installer = [uv, "pip", "install", "--python", python]
    elif importlib.util.find_spec("ensurepip"):
        run([sys.executable, "-IB", "-m", "venv", str(venv)])
        installer = [python, "-IB", "-m", "pip", "install"]
    else:
        # The relocatable Connector interpreter deliberately omits ensurepip.
        # Run pip directly from a verified wheel, without adding it to the app.
        run([sys.executable, "-IB", "-m", "venv", "--without-pip", str(venv)])
        wheel = cache / "pip-25.3-py3-none-any.whl"
        download("https://files.pythonhosted.org/packages/44/3c/d717024885424591d5376220b5e836c2d5293ce2011523c9de23ff7bf068/"
                 + wheel.name, wheel, "runtime")
        if digest(wheel) != "9655943313a94722b7774661c21049070f6bbb0a1516bf02f7c8d5d9201514cd":
            raise ValueError("pip wheel checksum mismatch")
        loader = "import sys,runpy;sys.path.insert(0,sys.argv.pop(1));runpy.run_module('pip',run_name='__main__')"
        installer = [python, "-IB", "-c", loader, str(wheel), "install"]
    progress("runtime", " · ".join(PACKAGES), .2)
    run(installer + ["--only-binary", ":all:"] + PACKAGES)


def extract(archive, staging, folder):
    # Explicitly copy regular files, including on Python versions without tar filters.
    expanded = 0
    with tarfile.open(archive, "r|bz2") as tar:
        for entry in tar:
            parts = PurePosixPath(entry.name).parts
            if not parts or parts[0] != folder or ".." in parts or not (entry.isfile() or entry.isdir()):
                raise ValueError("Unsafe model archive entry")
            target = staging.joinpath(*parts)
            if entry.isdir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            expanded += entry.size
            if expanded > 512 * 1024 * 1024:
                raise ValueError("Unexpected archive size")
            target.parent.mkdir(parents=True, exist_ok=True)
            with tar.extractfile(entry) as src, target.open("xb") as out:
                shutil.copyfileobj(src, out, 1024 * 1024)


def remove(path):
    if path.is_symlink() or path.is_file():
        path.unlink()
    elif path.is_dir():
        shutil.rmtree(path)


def install(root, cache):
    cache.mkdir(mode=0o700)
    os.environ.update(UV_CACHE_DIR=str(cache), PIP_CACHE_DIR=str(cache), TMPDIR=str(cache),
                      XDG_CACHE_HOME=str(cache), PIP_DISABLE_PIP_VERSION_CHECK="1",
                      UV_PYTHON_DOWNLOADS="never", UV_LINK_MODE="copy", PYTHONDONTWRITEBYTECODE="1")
    certs = Path(sys.base_prefix).parent / "dependencies/certifi/cacert.pem"
    if certs.is_file():
        os.environ.setdefault("SSL_CERT_FILE", str(certs))
    (root / "models").mkdir(exist_ok=True)
    for key, (relative, _, title, url) in COMPONENTS.items():
        dest = root / relative
        progress(key, title)
        if not ready(key, dest):
            if key == "runtime":
                # A venv's launchers embed its absolute path. Create it in place.
                remove(dest)
                try:
                    runtime(dest, cache)
                    if not ready(key, dest):
                        raise RuntimeError("Python voice modules failed to import")
                except BaseException:
                    remove(dest)
                    raise
            else:
                with tempfile.TemporaryDirectory(dir=cache) as tmp:
                    staging = Path(tmp)
                    archive = staging / url.rsplit("/", 1)[1]
                    download(url, archive, key)
                    if key != "silero":
                        progress(key, title, .88)
                        extract(archive, staging, dest.name)
                        archive.unlink()
                    candidate = staging / dest.name
                    if not ready(key, candidate):
                        raise ValueError(title + " checksum mismatch")
                    if dest.exists() or dest.is_symlink():
                        dest.rename(staging / "previous")
                    candidate.replace(dest)
        progress(key, title, 1)


class Cancelled(Exception):
    """Do not retry a user's cancellation as a transient network error."""


def cancel(*_):
    raise Cancelled("Cancelled")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    actions = parser.add_mutually_exclusive_group(required=True)
    for action in ("check", "install", "uninstall"):
        actions.add_argument("--" + action, action="store_true")
    args = parser.parse_args()
    root = args.root.expanduser().absolute()
    os.umask(0o077)
    signal.signal(signal.SIGTERM, cancel)
    if root.is_symlink() or (root / "models").is_symlink() or root.resolve() in (Path("/"), Path.home()):
        emit(type="result", ok=False, error="Invalid voice installation directory",
             components=[], ready=False, total_bytes=0)
        return 1
    try:
        if args.install or (args.uninstall and root.is_dir()):
            root.mkdir(parents=True, exist_ok=True)
            fd = os.open(root, os.O_RDONLY)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                cache = root / ".tmp-cache"
                remove(cache)
                if args.install:
                    try:
                        install(root, cache)
                    finally:
                        remove(cache)
                else:
                    for relative, *_ in COMPONENTS.values():
                        remove(root / relative)
                    if (root / "models").is_dir() and not any((root / "models").iterdir()):
                        (root / "models").rmdir()
            finally:
                os.close(fd)
        result = status(root)
        if args.install and not result["ready"]:
            raise RuntimeError("Incomplete voice installation")
        emit(type="result", ok=True, **result)
        return 0
    except (Exception, KeyboardInterrupt) as error:
        try:
            result = status(root)
        except OSError:
            result = dict(components=[], ready=False, total_bytes=0)
        emit(type="result", ok=False, error=str(error) or "Cancelled", **result)
        return 1


if __name__ == "__main__":
    sys.exit(main())
