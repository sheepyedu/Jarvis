"""Archive the standalone application only, never a QA profile or local settings."""

import argparse
import hashlib
import os
import re
import struct
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

QA_FIXTURES = frozenset({"agents-fixture.cjs", "desktop-channel-fixture.cjs"})
NATIVE_BINARY_SUFFIXES = frozenset({".exe", ".dll", ".node", ".pyd"})
PE_MACHINE_AMD64 = 0x8664
PE_MACHINE_ARM64 = 0xAA64
MACHO_MAGICS = frozenset(
    {
        b"\xfe\xed\xfa\xce",
        b"\xce\xfa\xed\xfe",
        b"\xfe\xed\xfa\xcf",
        b"\xcf\xfa\xed\xfe",
        b"\xca\xfe\xba\xbe",
        b"\xbe\xba\xfe\xca",
    }
)
ELF_MAGIC = b"\x7fELF"
FORBIDDEN_GLOBAL_SEGMENTS = (
    "third_party/conpty",
    "win32-arm64",
    "win10-arm64",
    "darwin-arm64",
    "darwin-x64",
    "linux-arm64",
    "linux-x64",
    "deps/winpty",
    "certifi/tests/",
)
FORBIDDEN_APP_SEGMENTS = (
    "/third_party/",
    "/__tests__/",
    "/tests/",
    "/test/",
)
JS_TEST_FILE_RE = re.compile(r"(?:\.test|\.spec)\.[cm]?[jt]s$", re.IGNORECASE)
PY_TEST_FILE_RE = re.compile(r"/(?:test_[^/]+|[^/]+_test)\.py$", re.IGNORECASE)
DEV_NOTICE_RE = re.compile(
    r"(?mi)^(?:node_modules/)?(?:[^\s]*/node_modules/)?"
    r"(playwright-core|vite|typescript|esbuild|@vitejs/[^\s]+|@esbuild/[^\s]+|electron|prettier|eslint|resedit|jsqr)(?:\s|$)"
)


def check_forbidden_dir(rel: str) -> None:
    rel_l = rel.lower().rstrip("/") + "/"
    for seg in FORBIDDEN_GLOBAL_SEGMENTS:
        needle = seg if seg.endswith("/") else seg + "/"
        if needle in rel_l:
            raise ValueError("Forbidden artifact directory in package: " + rel)
    if rel_l.startswith(("jarvis/resources/app/", "jarvis/resources/service/")):
        for seg in FORBIDDEN_APP_SEGMENTS:
            if seg in rel_l:
                raise ValueError("Forbidden test/third_party directory in package: " + rel)


def check_package_hygiene(path: Path, rel: str) -> None:
    name_l = path.name.lower()
    if name_l in QA_FIXTURES:
        raise ValueError("QA fixture not allowed in package: " + rel)
    rel_l = rel.lower()
    for seg in FORBIDDEN_GLOBAL_SEGMENTS:
        if seg in rel_l:
            raise ValueError("Forbidden artifact in package: " + rel)
    if rel_l.startswith(("jarvis/resources/app/", "jarvis/resources/service/")):
        for seg in FORBIDDEN_APP_SEGMENTS:
            if seg in rel_l:
                raise ValueError("Forbidden test/third_party path in package: " + rel)
        if JS_TEST_FILE_RE.search(rel_l) or PY_TEST_FILE_RE.search(rel_l):
            raise ValueError("Test file not allowed in package: " + rel)


def inspect_native_binary(path: Path, rel: str) -> None:
    size = path.stat().st_size
    with path.open("rb") as f:
        head = f.read(64)
        if len(head) >= 4:
            magic4 = head[:4]
            if magic4 in MACHO_MAGICS:
                raise ValueError("Mach-O binary not allowed in Windows package: " + rel)
            if magic4 == ELF_MAGIC:
                raise ValueError("ELF binary not allowed in Windows package: " + rel)
        if len(head) < 0x40 or head[:2] != b"MZ":
            raise ValueError("Non-PE native binary in Windows package: " + rel)
        e_lfanew = struct.unpack_from("<I", head, 0x3C)[0]
        if e_lfanew < 0x40 or e_lfanew + 6 > size:
            raise ValueError("Truncated or invalid PE header in " + rel)
        f.seek(e_lfanew)
        pe_hdr = f.read(6)
    if len(pe_hdr) < 6 or pe_hdr[:4] != b"PE\x00\x00":
        raise ValueError("Invalid PE signature in " + rel)
    machine = struct.unpack_from("<H", pe_hdr, 4)[0]
    if machine == PE_MACHINE_ARM64:
        raise ValueError("ARM64 PE binary (0xAA64) not allowed in x64 package: " + rel)
    if machine != PE_MACHINE_AMD64:
        raise ValueError(
            f"Non-x64 PE binary (machine=0x{machine:04X}) not allowed in x64 package: {rel}"
        )


def verify_notices(app: Path) -> None:
    notices_path = app / "resources/app/notices.txt"
    if not notices_path.is_file():
        raise ValueError("Missing resources/app/notices.txt")
    text = notices_path.read_text(encoding="utf-8")
    match = DEV_NOTICE_RE.search(text)
    if match:
        raise ValueError(
            "Dev-only dependency in resources/app/notices.txt: "
            + match.group(0).strip()
        )


def build(root, source):
    if not re.fullmatch(r"[A-Za-z0-9_-]+", source):
        raise ValueError("Pass an application directory name")
    app = root / source
    if app.is_symlink() or app.resolve().parent != root:
        raise ValueError("Not a local application directory")
    for name in [
        "Jarvis.exe",
        "resources/app/package.json",
        "resources/app/notices.txt",
        "resources/ffmpeg.exe",
        "resources/runtime/python.exe",
        "resources/app/dist/index.html",
        "resources/app/desktop/main.cjs",
        "resources/service/sources.py",
    ]:
        if not (app / name).is_file():
            raise ValueError("Missing " + name)
    verify_notices(app)
    paths = []
    for p in sorted(app.rglob("*")):
        rel = "Jarvis/" + p.relative_to(app).as_posix()
        if p.is_symlink() or not p.resolve().is_relative_to(app.resolve()):
            raise ValueError("Link in package " + rel)
        if p.is_dir():
            check_forbidden_dir(rel)
            continue
        check_package_hygiene(p, rel)
        if p.suffix.lower() in NATIVE_BINARY_SUFFIXES:
            inspect_native_binary(p, rel)
        if (
            p.suffix.lower()
            in {
                ".key",
                ".ppk",
                ".pfx",
                ".db",
                ".sqlite",
                ".sqlite3",
                ".pyc",
                ".jsonl",
                ".log",
                ".map",
            }
            or p.name.lower()
            in {
                "auth.json",
                "credentials.json",
                ".env",
                "id_rsa",
                "id_ed25519",
                ".ds_store",
            }
            or (p.suffix.lower() == ".pem" and not rel.endswith("/certifi/cacert.pem"))
        ):
            raise ValueError("Unexpected path " + rel)
        if rel.startswith(
            (
                "Jarvis/resources/app/desktop/",
                "Jarvis/resources/service/",
                "Jarvis/resources/app/dist/",
            )
        ) and re.search(
            rb"-----BEGIN [A-Z ]*PRIVATE KEY-----|(?-i:/Users/)[^/]+/(?:Desktop|Library|Documents|[.]ssh)/|C:\\JarvisQA\\|[a-z]+_jump_client|gh[pousr]_[A-Za-z0-9]{32,}",
            p.read_bytes(),
            re.IGNORECASE,
        ):
            raise ValueError("Private or QA data in " + rel)
        paths.append((p, rel))
    out = root / "artifacts"
    out.mkdir(exist_ok=True)
    result = out / "Jarvis-Windows-x64-preview.zip"
    part = result.with_suffix(".zip.part")
    with ZipFile(part, "w", ZIP_DEFLATED, compresslevel=6) as archive:
        for p, rel in paths:
            archive.write(p, rel)
    with ZipFile(part) as z:
        if z.testzip() is not None or set(z.namelist()) != {n for _, n in paths}:
            raise RuntimeError("Archive verification failed")
    os.replace(part, result)
    with result.open("rb") as f:
        digest = hashlib.file_digest(f, "sha256").hexdigest()
    result.with_suffix(".zip.sha256").write_text(
        digest + "  " + result.name + "\n", encoding="ascii", newline="\n"
    )
    print(result.name, digest, result.stat().st_size, len(paths), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("root", type=Path)
    parser.add_argument("--source", default="Jarvis")
    opts = parser.parse_args()
    build(opts.root.resolve(), opts.source)
