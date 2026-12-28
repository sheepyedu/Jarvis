"""Build the offline input for stage.ps1 without running any Windows binaries."""

import argparse
import gzip
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path, PurePosixPath

PROJECT = Path(__file__).resolve().parents[1]
PYTHON = "python-3.12.10-embed-amd64.zip"
PY_SHA = "4acbed6dd1c744b0376e3b1cf57ce906f9dc9e95e68824584c8099a63025a3c3"
ELECTRON = "electron-v45.8.2-win32-x64.zip"
ELECTRON_SHA = "995589212d0daceb6e37e828dcc565765c343aba9bf2b7acbc4f912c8b1be3b3"
ASSETS = (
    ELECTRON,
    "py.tar.gz",
    "rtc.tar.gz",
    "ffmpeg.tar.gz",
    "brand.tar.gz",
    "stage.ps1",
    "inputs.sha256",
)
SHARED = "cffi==2.1.1 cryptography==51.0.1 pycparser==3.12 typing_extensions==4.16.0"
BASE = (
    SHARED
    + """
beautifulsoup4==4.15.0 certifi==2026.11.20 charset-normalizer==3.5.3
defusedxml==0.7.1 et_xmlfile==2.0.0 google-auth==2.63.7 google-auth-oauthlib==1.6.0
idna==3.22 oauthlib==4.0.1 openpyxl==3.1.5 pyasn1==0.6.5 pyasn1_modules==0.4.2
requests==2.34.2 requests-oauthlib==2.0.0 soupsieve==4.1.6 tzdata==2026.6 urllib3==2.8.1
"""
)
RTC = (
    SHARED
    + """
aioice==0.15.1 aiortc==1.18.0 av==19.1.0 dnspython==2.9.2 google-crc32c==1.9.1
ifaddr==0.2.0 pyee==16.1.2 pylibsrtp==1.2.0 pyOpenSSL==26.5.1
"""
)
MEDIA = "imageio-ffmpeg==0.8.2"
# Hash uncompressed files in the deployed win_amd64 wheels. pip writes host-
# dependent scripts and metadata which are not part of these import trees.
TREES = {
    "py": (BASE, "89ef265e5d314fb6cca4180d28969334146f11c9d590269410e0a747ed2f0b05"),
    "rtc": (RTC, "a11642c7b3d98c4d69c7eb5e51e22f5950f207334a3dbc2b06b706a91f15d0b5"),
    "ffmpeg": (
        MEDIA,
        "2171ab5891addc879e5d036d03e9499b8637a87040640e831c92b07a1798d15c",
    ),
}


def require(condition, description):
    if not condition:
        raise ValueError(description)


def digest(file):
    result = hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def plain(path):
    return not path.is_symlink() and not getattr(path, "is_junction", lambda: False)()


def files(root):
    require(root.is_dir() and plain(root), f"Missing or linked directory: {root}")
    for item in sorted(root.rglob("*"), key=lambda f: f.relative_to(root).as_posix()):
        require(plain(item), f"Linked file not allowed: {item}")
        if item.is_file():
            yield item.relative_to(root).as_posix(), item


def ignored(name):
    return name.startswith(("bin/", "Scripts/")) or (
        ".dist-info/" in name
        and PurePosixPath(name).name
        in {"INSTALLER", "REQUESTED", "RECORD", "direct_url.json"}
    )


def tree_digest(root):
    h = hashlib.sha256()
    for name, file in files(root):
        if not ignored(name):
            h.update(f"{digest(file)}  {name}\n".encode())
    return h.hexdigest()


def archive(target, entries):
    # No host user names, paths, ownership, executable scripts or timestamps.
    with (
        target.open("wb") as raw,
        gzip.GzipFile(
            filename="", fileobj=raw, mode="wb", mtime=0, compresslevel=6
        ) as gz,
        tarfile.open(fileobj=gz, mode="w|") as tar,
    ):
        for name, file in entries:
            require(plain(file) and file.is_file(), f"Missing or linked input: {file}")
            entry = tarfile.TarInfo(name)
            entry.size = file.stat().st_size
            entry.mode = 0o644
            with file.open("rb") as src:
                tar.addfile(entry, src)


def get_zip(args, target, sha, url):
    if target.is_file() and plain(target) and digest(target) == sha:
        return
    target.parent.mkdir(parents=True, exist_ok=True)
    local = None
    if args.source:
        if args.source.startswith("https://"):
            url = args.source.rstrip("/") + "/" + target.name
        else:
            local = Path(args.source) / target.name
            if target.name == PYTHON and not local.exists():
                local = local.with_name("python.zip")
    if local is None:
        require(not args.offline, f"Offline cache missing or incorrect: {target.name}")
    else:
        require(local.is_file() and plain(local), f"Missing local archive: {local}")
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        file = Path(tmp) / target.name
        if local is not None:
            shutil.copyfile(local, file)
        else:
            with (
                urllib.request.urlopen(url, timeout=90) as response,
                file.open("wb") as dest,
            ):
                require(
                    urllib.parse.urlsplit(response.url).scheme == "https",
                    "HTTPS required",
                )
                shutil.copyfileobj(response, dest)
        require(digest(file) == sha, f"SHA-256 mismatch: {target.name}")
        file.replace(target)


def wheels(args, vendor):
    if args.wheelhouse:
        folder = args.wheelhouse.resolve()
        require(folder.is_dir(), "Wheelhouse does not exist")
        return folder
    folder = vendor / "wheels"
    require(plain(folder), "Linked wheel cache")
    if not args.offline:
        folder.mkdir(parents=True, exist_ok=True)
        cmd = [
            sys.executable,
            "-m",
            "pip",
            "--isolated",
            "--disable-pip-version-check",
            "--no-input",
            "--no-cache-dir",
            "download",
            "--dest",
            str(folder),
            "--only-binary=:all:",
            "--no-deps",
            "--platform",
            "win_amd64",
            "--python-version",
            "3.12",
            "--implementation",
            "cp",
            "--abi",
            "cp312",
        ]
        if args.index_url:
            require(args.index_url.startswith("https://"), "Use an HTTPS wheel index")
            cmd.extend(["--index-url", args.index_url])
        pins = sorted({p for group, _ in TREES.values() for p in group.split()})
        with tempfile.TemporaryDirectory(dir=vendor) as tmp:
            env = dict(os.environ, TEMP=tmp, TMP=tmp, TMPDIR=tmp)
            subprocess.run(cmd + pins, check=True, env=env)
    return folder


def unpack_wheels(folder, target, requirements, expected):
    target.mkdir(parents=True)
    available = [
        file for file in folder.glob("*.whl") if file.is_file() and plain(file)
    ]
    for pin in requirements.split():
        name, version = pin.lower().replace("-", "_").split("==")
        prefix = f"{name}-{version}-"
        matches = [
            f
            for f in available
            if f.name.lower().startswith(prefix)
            and f.name.lower().endswith(("-win_amd64.whl", "-any.whl"))
        ]
        require(
            len(matches) == 1,
            f"Expected exactly one Windows-compatible wheel for {pin}",
        )
        with zipfile.ZipFile(matches[0]) as whl:
            for info in whl.infolist():
                rel = PurePosixPath(info.filename)
                require(
                    rel.parts
                    and not rel.is_absolute()
                    and ".." not in rel.parts
                    and not re.search(r"[\\:\x00-\x1f]", info.filename),
                    "Unsafe wheel path",
                )
                if info.is_dir() or ignored(info.filename):
                    continue
                if rel.parts[0].endswith(".data"):
                    require(
                        len(rel.parts) > 2 and rel.parts[1] in {"purelib", "platlib"},
                        "Unexpected wheel layout",
                    )
                    rel = PurePosixPath(*rel.parts[2:])
                require(
                    all(
                        not p.endswith((".", " "))
                        and not re.fullmatch(
                            r"(?i)(con|nul|prn|aux|com[1-9]|lpt[1-9])(\..*)?", p
                        )
                        for p in rel.parts
                    ),
                    "Unsupported Windows path",
                )
                dest = target.joinpath(*rel.parts)
                dest.parent.mkdir(parents=True, exist_ok=True)
                with whl.open(info) as src, dest.open("xb") as out:
                    shutil.copyfileobj(src, out)
    require(
        tree_digest(target) == expected,
        f"Unexpected deployed wheel contents: {target.name}",
    )


def brand_files():
    packages = json.loads((PROJECT / "package-lock.json").read_text("utf-8"))[
        "packages"
    ]
    yield "tools/brand.mjs", PROJECT / "tools/brand.mjs"
    for package in ("resedit", "pe-library"):
        name = "node_modules/" + package
        root = PROJECT / name
        spec = json.loads((root / "package.json").read_text("utf-8"))
        require(
            spec["version"] == packages[name]["version"],
            f"Run npm ci in windows first: {name}",
        )
        for rel, file in files(root):
            if rel in {"LICENSE", "package.json", "cjs.cjs"} or rel.startswith("dist/"):
                yield name + "/" + rel, file


def payload_entries():
    root = PROJECT / "artifacts/resources"
    for rel in (
        "app/package.json",
        "app/desktop/main.cjs",
        "app/dist/index.html",
        "app/dist/icons/jarvis.ico",
        "app/node_modules/node-pty/prebuilds/win32-x64/conpty.node",
        "service/sources.py",
        "service/voice_service.py",
    ):
        require(
            (root / rel).is_file(),
            f"Missing {rel}; run npm run build and npm run package first",
        )
    for part in ("app", "service"):
        for rel, file in files(root / part):
            yield f"resources/{part}/{rel}", file


def write_manifest(root, names, filename):
    text = "".join(f"{digest(root / name)}  {name}\n" for name in names)
    (root / filename).write_bytes(text.encode())


def input_hash():
    fingerprint = hashlib.sha256()
    for src in (
        "package-lock.json",
        "tools/cache-win.py",
        "tools/brand.mjs",
        "tools/stage.ps1",
    ):
        fingerprint.update((PROJECT / src).read_bytes().replace(b"\r\n", b"\n"))
        fingerprint.update(b"\0")
    return fingerprint.hexdigest()


def verify(root, names, filename):
    expected = (root / filename).read_text("utf-8").splitlines()
    require(len(expected) == len(names), f"Invalid {filename}")
    for line, name in zip(expected, names):
        file = root / name
        require(plain(file) and file.is_file(), f"Missing or linked file: {name}")
        sha = digest(file)
        require(line == f"{sha}  {name}", f"Cache changed: {name}")
        if name == ELECTRON:
            require(sha == ELECTRON_SHA, "Unexpected Electron release")
        if name == "inputs.sha256":
            require(
                file.read_text("ascii") == input_hash(),
                "Build inputs changed. Refresh cache.",
            )


def build(args, root, tools):
    vendor = root / "vendor"
    require(plain(vendor), "Linked vendor directory")
    vendor.mkdir(exist_ok=True)
    py = vendor / PYTHON
    electron = vendor / ELECTRON
    get_zip(args, py, PY_SHA, "https://www.python.org/ftp/python/3.12.10/" + PYTHON)
    get_zip(
        args,
        electron,
        ELECTRON_SHA,
        "https://github.com/electron/electron/releases/download/v45.8.2/" + ELECTRON,
    )
    folder = wheels(args, vendor)
    with tempfile.TemporaryDirectory(dir=root) as scratch:
        work = Path(scratch)
        shutil.copyfile(electron, work / ELECTRON)
        shutil.copyfile(PROJECT / "tools/stage.ps1", work / "stage.ps1")
        archive(work / "brand.tar.gz", brand_files())
        for name, (pins, sha) in TREES.items():
            src = work / name
            if name == "py":
                src = work / "runtime"
                with zipfile.ZipFile(py) as z:
                    z.extractall(src)
                (src / "python312._pth").write_bytes(
                    b"python312.zip\n.\nLib/site-packages\nimport site\n"
                )
                unpack_wheels(folder, src / "Lib/site-packages", pins, sha)
            else:
                unpack_wheels(folder, src, pins, sha)
            prefix = "runtime/" if name == "py" else ""
            archive(
                work / (name + ".tar.gz"),
                ((prefix + rel, file) for rel, file in files(src)),
            )
        (work / "inputs.sha256").write_text(input_hash(), "ascii")
        write_manifest(work, ASSETS, "SHA256SUMS")
        for name in (*ASSETS, "SHA256SUMS"):
            (work / name).replace(tools / name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        required=True,
        help="Dedicated build directory, outside the source tree",
    )
    parser.add_argument(
        "--source", help="Local directory or HTTPS mirror for Python and Electron ZIPs"
    )
    parser.add_argument(
        "--wheelhouse",
        type=Path,
        help="Read only these local wheels instead of invoking pip",
    )
    parser.add_argument("--index-url", help="HTTPS Python index for pip download")
    parser.add_argument(
        "--offline", action="store_true", help="No downloads or pip calls"
    )
    parser.add_argument(
        "--payload",
        action="store_true",
        help="Also package windows/artifacts/resources",
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--refresh",
        action="store_true",
        help="Regenerate the staging archives from pinned inputs",
    )
    mode.add_argument(
        "--check", action="store_true", help="Only verify cache manifests"
    )
    args = parser.parse_args()
    root = args.root.resolve()
    tools = root / "tools"
    require(
        root != PROJECT and not root.is_relative_to(PROJECT),
        "Keep build outputs outside windows/",
    )
    require(plain(tools), "Linked tools directory")
    if not args.check:
        tools.mkdir(parents=True, exist_ok=True)
        if args.refresh or not (tools / "SHA256SUMS").exists():
            require(
                args.refresh or not any((tools / name).exists() for name in ASSETS),
                "Existing cache without manifest. Use a fresh root or --refresh.",
            )
            build(args, root, tools)
    verify(tools, ASSETS, "SHA256SUMS")
    if args.payload:
        name = "payload.tar.gz"
        if not args.check:
            with tempfile.TemporaryDirectory(dir=root) as scratch:
                out = Path(scratch)
                archive(out / name, payload_entries())
                write_manifest(out, [name], name + ".sha256")
                for file in (name, name + ".sha256"):
                    (out / file).replace(root / file)
        verify(root, [name], name + ".sha256")
    print(f"Verified {tools}")


if __name__ == "__main__":
    try:
        main()
    except (
        OSError,
        ValueError,
        zipfile.BadZipFile,
        subprocess.CalledProcessError,
    ) as error:
        raise SystemExit(f"Cache preparation failed: {error}") from None
