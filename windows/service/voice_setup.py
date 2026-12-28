"""Optional offline speech models. Install only after explicit user action."""

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request
from hashlib import sha256
from pathlib import Path, PurePosixPath

# Shared model releases and digests from the macOS deployment manifest.
RELEASE = "https://github.com/k2-fsa/sherpa-onnx/releases/download/"
ZIPFORMER = (
    "sherpa-onnx-x-asr-160ms-streaming-zipformer-transducer-zh-en-int8-2026-06-05"
)
MELO = "vits-melo-tts-zh_en"
PACKAGE_VERSIONS = {
    "sherpa-onnx": "1.12.26",
    "onnxruntime": "1.23.2",
    "numpy": "2.2.3",
    "scipy": "1.15.2",
}
PACKAGES = [f"{name}=={version}" for name, version in PACKAGE_VERSIONS.items()]
COMPONENTS = {
    "runtime": (
        "packages",
        "Python / ONNX 运行时",
        "Python / ONNX runtime",
        "https://pypi.org/project/sherpa-onnx/",
    ),
    "silero": (
        "models/silero_vad.onnx",
        "Silero 语音检测",
        "Silero VAD",
        RELEASE + "asr-models/silero_vad.onnx",
    ),
    "zipformer": (
        "models/" + ZIPFORMER,
        "Zipformer 中英识别",
        "Zipformer zh-en ASR",
        RELEASE + "asr-models/" + ZIPFORMER + ".tar.bz2",
    ),
    "melo": (
        "models/" + MELO,
        "Melo 中英合成",
        "Melo zh-en TTS",
        RELEASE + "tts-models/" + MELO + ".tar.bz2",
    ),
}
STAGES = {
    "runtime": (0.0, 0.22),
    "silero": (0.22, 0.24),
    "zipformer": (0.24, 0.58),
    "melo": (0.58, 1.0),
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
PIP = "https://files.pythonhosted.org/packages/44/3c/d717024885424591d5376220b5e836c2d5293ce2011523c9de23ff7bf068/pip-25.3-py3-none-any.whl"
PIP_HASH = "9655943313a94722b7774661c21049070f6bbb0a1516bf02f7c8d5d9201514cd"

_ACTIVE_STAGE = None
_ACTIVE_CHILD = None


class Cancelled(Exception):
    """Raised when installation is cancelled by signal."""


def emit(**fields):
    print(json.dumps(fields, ensure_ascii=False), flush=True)


def progress(stage, message="", fraction=0.0, done=0, total=0):
    start, end = STAGES.get(stage, (0.0, 1.0))
    clamped = max(0.0, min(1.0, float(fraction)))
    emit(
        type="progress",
        step=stage,
        stage=stage,
        percent=round(start + (end - start) * clamped, 4),
        bytes_done=done,
        bytes_total=total,
        message=message,
    )


def digest(path):
    result = sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(256 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def download(url, path):
    stage = _ACTIVE_STAGE
    last = 0.0
    with urllib.request.urlopen(url, timeout=45) as response, path.open("xb") as stream:
        if not response.geturl().startswith("https://"):
            raise ValueError("Unexpected protocol")
        total = int(response.headers.get("Content-Length") or 0)
        done = 0
        for block in iter(lambda: response.read(256 * 1024), b""):
            stream.write(block)
            done += len(block)
            if done > 512 * 1024 * 1024:
                raise ValueError("File too large")
            if stage and time.monotonic() - last > 0.15:
                last = time.monotonic()
                frac = min(0.86, 0.86 * done / max(total, 1)) if total > 0 else 0.35
                progress(stage, path.name, frac, done, total)


def extract(archive, folder, dest):
    total = 0
    with tarfile.open(archive, "r|bz2") as tar:
        for entry in tar:
            parts = PurePosixPath(entry.name).parts
            if (
                not parts
                or parts[0] != folder
                or any(
                    p in (".", "..")
                    or p.endswith((".", " "))
                    or "\\" in p
                    or ":" in p
                    or re.fullmatch(
                        r"(?:aux|con|nul|prn|(?:com|lpt)[0-9¹²³])(?:[.].*)?",
                        p,
                        re.IGNORECASE,
                    )
                    for p in parts
                )
                or not (entry.isdir() or entry.isfile())
            ):
                raise ValueError("Invalid model content")
            total += entry.size
            if total > 512 * 1024 * 1024:
                raise ValueError("Model too large")
            if entry.isfile():
                path = dest.joinpath(*parts[1:])
                path.parent.mkdir(parents=True, exist_ok=True)
                with tar.extractfile(entry) as source, path.open("xb") as out:
                    shutil.copyfileobj(source, out, 1024 * 256)


def run(args):
    global _ACTIVE_CHILD
    creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    child = subprocess.Popen(
        [sys.executable, "-IB", *args],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        creationflags=creationflags,
    )
    _ACTIVE_CHILD = child
    try:
        code = child.wait(timeout=900)
        if code:
            raise subprocess.CalledProcessError(code, [sys.executable, "-IB", *args])
    except BaseException:
        if child.poll() is None:
            try:
                child.kill()
            except OSError:
                pass
            try:
                child.wait(timeout=5)
            except Exception:
                pass
        raise
    finally:
        if _ACTIVE_CHILD is child:
            _ACTIVE_CHILD = None


def _dir_size(path):
    if path.is_symlink() or not path.exists():
        return 0
    if path.is_file():
        try:
            return path.stat().st_size
        except OSError:
            return 0
    total = 0
    for item in path.rglob("*"):
        if not item.is_symlink() and item.is_file():
            try:
                total += item.stat().st_size
            except OSError:
                pass
    return total


def installed_versions(packages_dir):
    versions = {}
    if not packages_dir.is_dir() or packages_dir.is_symlink():
        return versions
    wanted = {name.lower().replace("-", "_"): name for name in PACKAGE_VERSIONS}
    for meta in packages_dir.glob("*.dist-info/METADATA"):
        if meta.is_symlink() or not meta.is_file():
            continue
        pkg_name = None
        pkg_ver = None
        try:
            with meta.open("r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if not line.strip():
                        break
                    lower = line.lower()
                    if lower.startswith("name:"):
                        pkg_name = line.split(":", 1)[1].strip()
                    elif lower.startswith("version:"):
                        pkg_ver = line.split(":", 1)[1].strip()
                    if pkg_name and pkg_ver:
                        break
        except OSError:
            continue
        if pkg_name and pkg_ver:
            norm = pkg_name.lower().replace("-", "_")
            if norm in wanted:
                versions[wanted[norm]] = pkg_ver
    return versions


def component_ready(key, root):
    relative = COMPONENTS[key][0]
    path = root / relative
    if path.is_symlink() or not path.exists():
        return False
    if key == "runtime":
        if not path.is_dir():
            return False
        try:
            run(
                [
                    "-c",
                    "import sys;sys.path.insert(0,sys.argv[1]);import sherpa_onnx,numpy,scipy,onnxruntime",
                    str(path),
                ]
            )
            return True
        except Exception:
            return False
    hashes = HASHES.get(key, {})
    if not hashes:
        return False
    try:
        return all(
            not (path / name).is_symlink()
            and (path / name).is_file()
            and digest(path / name) == checksum
            for name, checksum in hashes.items()
        )
    except OSError:
        return False


def check(root):
    root = Path(root)
    versions = installed_versions(root / "packages")
    components = []
    for key, (relative, zh, en, url) in COMPONENTS.items():
        path = root / relative
        entry = {
            "id": key,
            "title_zh": zh,
            "title_en": en,
            "source_url": url,
            "ready": component_ready(key, root),
            "size_bytes": _dir_size(path),
        }
        if key == "runtime":
            entry["versions"] = versions
            entry["pinned"] = dict(PACKAGE_VERSIONS)
        components.append(entry)
    ready_flag = all(c["ready"] for c in components)
    return {
        "components": components,
        "ready": ready_flag,
        "total_bytes": sum(c["size_bytes"] for c in components),
        "packages": dict(PACKAGE_VERSIONS),
        "installed_versions": versions,
    }


def _remove(path):
    if path.is_symlink() or path.is_file():
        path.unlink(missing_ok=True)
    elif path.is_dir():
        shutil.rmtree(path, ignore_errors=True)


def _unsafe_root(root):
    try:
        resolved = root.resolve()
        home = Path.home().resolve()
    except OSError:
        return True
    if root.is_symlink() or (root / "models").is_symlink() or (root / "packages").is_symlink():
        return True
    if resolved == resolved.parent or resolved == home:
        return True
    return False


def uninstall(root):
    root = Path(root)
    if _unsafe_root(root):
        raise ValueError("Invalid voice installation directory")
    if root.is_dir():
        for name in ("ready", "packages", "venv", "models", ".tmp-cache"):
            _remove(root / name)
        for staged in root.glob("setup-*"):
            _remove(staged)
    return check(root)


def install(root):
    global _ACTIVE_STAGE
    root = Path(root)
    root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(
        prefix="setup-", dir=root, ignore_cleanup_errors=True
    ) as tmp:
        stage = Path(tmp)
        wheel = stage / PIP.rsplit("/", 1)[1]
        _ACTIVE_STAGE = "runtime"
        try:
            progress("runtime", " · ".join(PACKAGES), 0.0)
            download(PIP, wheel)
            if digest(wheel) != PIP_HASH:
                raise ValueError("Invalid installer")
            progress("runtime", " · ".join(PACKAGES), 0.25)
            loader = "import runpy,sys;sys.path.insert(0,sys.argv.pop(1));runpy.run_module('pip',run_name='__main__')"
            run(
                [
                    "-c",
                    loader,
                    str(wheel),
                    "install",
                    "--target",
                    str(stage / "packages"),
                    "--isolated",
                    "--disable-pip-version-check",
                    "--no-input",
                    "--no-cache-dir",
                    "--only-binary",
                    ":all:",
                    *PACKAGES,
                ]
            )
            progress("runtime", "Verifying runtime", 0.9)
            run(
                [
                    "-c",
                    "import sys;sys.path.insert(0,sys.argv[1]);import sherpa_onnx,numpy,scipy,onnxruntime",
                    str(stage / "packages"),
                ]
            )
            progress("runtime", "Python / ONNX runtime", 1.0)
            for key, hashes in HASHES.items():
                relative, _, title, url = COMPONENTS[key]
                _ACTIVE_STAGE = key
                progress(key, title, 0.0)
                artifact = stage / (key + ".download")
                download(url, artifact)
                model = stage / relative
                model.parent.mkdir(parents=True, exist_ok=True)
                if key == "silero":
                    artifact.replace(model)
                else:
                    progress(key, title, 0.88)
                    extract(artifact, model.name, model)
                if any(
                    digest(model / name) != checksum for name, checksum in hashes.items()
                ):
                    raise ValueError("Unverified speech model")
                progress(key, title, 1.0)
        finally:
            _ACTIVE_STAGE = None
        (stage / "ready").write_text("1", encoding="ascii")
        previous = []
        installed = []
        try:
            for part in ["ready", "models", "packages"]:
                path = root / part
                if path.exists():
                    path.replace(stage / ("previous-" + part))
                    previous.append(part)
            for part in ["models", "packages", "ready"]:
                (stage / part).replace(root / part)
                installed.append(part)
        except BaseException:
            for part in installed:
                (root / part).replace(stage / part)
            for part in previous:
                (stage / ("previous-" + part)).replace(root / part)
            raise
    emit(type="installed")


def _cancel_handler(*_):
    child = _ACTIVE_CHILD
    if child is not None and child.poll() is None:
        try:
            child.kill()
        except OSError:
            pass
    raise Cancelled("Cancelled")


def main(argv=None):
    parser = argparse.ArgumentParser(description="Jarvis Windows local voice setup")
    parser.add_argument("--root", required=True, type=Path)
    actions = parser.add_mutually_exclusive_group(required=True)
    actions.add_argument("--check", action="store_true")
    actions.add_argument("--install", action="store_true")
    actions.add_argument("--uninstall", action="store_true")
    args = parser.parse_args(argv)
    root = args.root.expanduser().absolute()
    if hasattr(signal, "SIGTERM"):
        signal.signal(signal.SIGTERM, _cancel_handler)
    signal.signal(signal.SIGINT, _cancel_handler)
    if _unsafe_root(root):
        emit(
            type="result",
            ok=False,
            error="Invalid voice installation directory",
            components=[],
            ready=False,
            total_bytes=0,
            packages=dict(PACKAGE_VERSIONS),
            installed_versions={},
        )
        return 1
    try:
        if args.check:
            emit(type="result", ok=True, **check(root))
            return 0
        if args.uninstall:
            result = uninstall(root)
            emit(type="result", ok=True, uninstalled=True, **result)
            return 0
        install(root)
        result = check(root)
        emit(type="result", ok=True, **result)
        return 0
    except (Cancelled, KeyboardInterrupt):
        try:
            result = check(root)
        except OSError:
            result = {
                "components": [],
                "ready": False,
                "total_bytes": 0,
                "packages": dict(PACKAGE_VERSIONS),
                "installed_versions": {},
            }
        emit(type="result", ok=False, cancelled=True, error="Cancelled", **result)
        return 1
    except Exception as error:
        try:
            result = check(root)
        except OSError:
            result = {
                "components": [],
                "ready": False,
                "total_bytes": 0,
                "packages": dict(PACKAGE_VERSIONS),
                "installed_versions": {},
            }
        emit(type="result", ok=False, error=str(error) or type(error).__name__, **result)
        return 1


if __name__ == "__main__":
    sys.exit(main())
