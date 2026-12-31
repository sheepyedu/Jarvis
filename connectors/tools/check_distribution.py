"""Release gate for a built .app or distribution ZIP. Never dump inspected bytes."""

import hashlib
import json
import os
import plistlib
import re
import secrets
import stat
import unicodedata
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

FORBIDDEN = {
    ".m4a",
    ".db",
    ".sqlite",
    ".sqlite3",
    ".log",
    ".p12",
    ".pfx",
    ".token",
    ".key",
    ".env",
    ".keychain-db",
    ".mobileprovision",
    ".ref",
}
PRIVATE_PEM = re.compile(
    rb"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----\s+[a-zA-Z0-9+/=\r\n]{80,}-----END (?:[A-Z0-9]+ )*PRIVATE KEY-----"
)
TOKENS = re.compile(
    rb"(?:ghp_|github_pat_|ya29\.|sk-proj-|xox[bp]-|ntn_)[A-Za-z0-9_./-]{22,}"
)



BUILTINS = set(("antigravity browser calendar claude codex eml feishu github gmail "
                "imap jarvis jarvis-pulse just-press-record messages notion orca tencent-meeting "
                "usage whatsapp x zoom").split())
EXTRAS = set(("apple-notes apple-reminders apple-weather google-workspace "
              "linear ms-teams slack wechat-export wecom").split())


def audit_demo(root):
    """A usable demo needs both the cards and their original documents."""
    demo = root / "DemoLibrary"
    records = json.loads((demo / "records.json").read_text(encoding="utf-8"))
    if not isinstance(records, list) or not records:
        raise ValueError("Missing demo records")
    materials = {p.name for p in (demo / "Materials").iterdir() if p.is_file() and p.stat().st_size}
    formats = {Path(name).suffix.lower() for name in materials}
    if not {".md", ".txt", ".csv", ".tsv", ".json", ".rtf", ".docx", ".xlsx", ".pdf", ".html", ".eml"} <= formats:
        raise ValueError("Incomplete demo material formats")
    cited = {q["title"] for row in records for q in row.get("evidenceQuotes", [])}
    if not cited or not cited.issubset(materials):
        raise ValueError("Missing cited demo materials")
    print(f"PASS demo library: {len(records)} records, {len(materials)} materials, {len(formats)} formats")


def audit_resources(root):
    """Prevent a validly signed build shipping a menu without a reader or walkthrough."""
    removed = {"dreamhost", "dreaming", "dreamlite", "memorax-dreaming", "ResearchLibrary.swift"}
    if any(path.name in removed for path in root.rglob("*")):
        raise ValueError("Retired research host found in the application bundle")
    required = {"JarvisID/connector_sources.py"}
    required.update(("QuickStart-en.html", "Connector/QuickStart.html", "Connector/run.py",
                     "Connector/modules/jarvis_connectors/x/legacy_origin.txt",
                     "Connector/wecom/wecom-cli", "Connector/wecom/LICENSE",
                     "Connector/modules/jarvis_connectors/wecom/__init__.py"))
    for tag in ("en", "zh-Hans"):
        for key in BUILTINS:
            for audience in ("human", "agent"):
                required.add(f"Guides/{key}/{tag}-{audience}.md")
        for key in EXTRAS:
            required.add(f"SourceGuides/{key}/{tag}-human.md")
            required.add(f"GuideImages/{key}/{tag}.svg")
    for page in ("QuickStart-en.html", "Connector/QuickStart.html"):
        html = (root / page).read_text(encoding="utf-8")
        for image in re.findall(r'<img\b[^>]*\bsrc="([^"]+)"', html):
            if not re.fullmatch(r"illustrations/[a-z0-9-]+\.png", image):
                raise ValueError("unexpected guide asset " + image)
            required.add(str(Path(page).parent / image))
    for folder in BUILTINS:
        if not list((root / "GuideImages" / folder).glob("*.png")):
            raise ValueError("missing setup image for " + folder)
    missing = sorted(name for name in required
                     if not (root / name).is_file() or not (root / name).stat().st_size)
    if missing:
        raise ValueError("missing connector resources: " + ", ".join(missing))
    if (root / "Connector/modules/jarvis_connectors/x/extension").exists():
        raise ValueError("legacy extension should not be distributed")
    helper = root / "Connector/wecom/wecom-cli"
    if not os.access(helper, os.X_OK) or hashlib.sha256(helper.read_bytes()).hexdigest() != "9cf61b1cae96dc4eb27d83321bcdad7c02fa56f94dc22b1789dbdddfe33f6d86":
        raise ValueError("WeCom helper missing, not executable, or wrong version")
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", helper],check=True)
    print(f"PASS {len(BUILTINS)} bundled guides, {len(EXTRAS)} additional sources, both languages, standalone readers and illustrations")


def audit(app):
    if app.name != "MemoraX Work.app" or not (app / "Contents/MacOS/MemoraX Work").is_file():
        raise ValueError("Missing MemoraX Work release executable")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info.get("CFBundleIdentifier") != "local.jarvis.desktop" or any(
        info.get(key) != "MemoraX Work"
        for key in ("CFBundleExecutable", "CFBundleDisplayName", "CFBundleName")
    ):
        raise ValueError("Unexpected production app identity")
    icon = "MemoraXWork.icns"
    bundled = app / "Contents/Resources" / icon
    original = Path(__file__).resolve().parents[2] / "macOS/Resources" / icon
    if info.get("CFBundleIconFile") != icon or bundled.read_bytes() != original.read_bytes():
        raise ValueError("Unexpected MemoraX Work application icon")
    for permission in ("RemindersFullAccess", "CalendarsFullAccess", "AppleEvents", "DocumentsFolder", "DesktopFolder"):
        key = "NS" + permission + "UsageDescription"
        assert info.get(key), key
    runtime = app / "Contents/Resources/Connector"
    host_paths = {
        os.fsencode(p)
        for p in [Path.home(), Path.cwd(), Path(__file__).resolve().parents[2]]
        if len(str(p)) > 5
    }
    failures = []
    binaries = []
    # Include JARVIS_SANDBOX_CONTROL_FILE and every other sandbox-only switch.
    sandbox = ("local.jarvis.sandbox", "JARVIS_SANDBOX", "JarvisSandbox", "SandboxRuntime", "SandboxHUD", "SandboxPermissionToggle", "/v1/sandbox/")
    identifiers = tuple(mark.encode() for mark in sandbox)
    wide_identifiers = tuple(mark.encode(enc) for mark in sandbox for enc in ("utf-16-le", "utf-16-be"))
    if any(marker in plistlib.dumps(info) for marker in identifiers):
        raise ValueError("Sandbox identifier in Info.plist")
    count = 0
    for path in app.rglob("*"):
        if "sandbox" in path.name.lower():
            failures.append((path.name, "sandbox artifact"))
        if path.is_symlink():
            raise ValueError("unexpected symbolic link")
        if not path.is_file():
            continue
        count += 1
        data = path.read_bytes()
        if any(marker in data for marker in identifiers) or (
            any(marker in data for marker in wide_identifiers)
        ):
            failures.append((path.name, "sandbox identifier"))
        if path.suffix in FORBIDDEN or path.name in (
            ".DS_Store",
            "google.json",
            "settings.json",
            "auth.json",
            "credentials.json",
            "client_secret.json",
            "id_ed25519",
            "id_rsa",
        ):
            failures.append((path.name, "personal file type"))
        if any(
            mark in data
            for mark in host_paths
            | {b"Desktop/Jarvis", b".venv/bin/jarvis-connect", b"/private/var/folders/"}
        ):
            failures.append((path.name, "builder path"))
        if PRIVATE_PEM.search(data) or TOKENS.search(data):
            failures.append((path.name, "possible secret"))
        if (
            path.suffix == ".pem"
            and path != runtime / "dependencies/certifi/cacert.pem"
        ):
            failures.append((path.name, "unexpected PEM"))
        if path.suffix in {".so", ".dylib"} or path.name in ("MemoraX Work", "python3.12", "wecom-cli"):
            binaries.append(path)
    if failures:
        raise ValueError(failures)
    libs = subprocess.run(
        ["otool", "-L", *binaries], capture_output=True, text=True, check=True
    )
    for line in libs.stdout.splitlines():
        if line.startswith("\t") and not line.strip().startswith(
            ("/System/", "/usr/lib/", "@rpath/", "@loader_path/", "@executable_path/")
        ):
            raise RuntimeError("nonportable linked library")
    assert (runtime / "dependencies/certifi/cacert.pem").is_file()
    audit_resources(app / "Contents/Resources")
    if int(info["CFBundleVersion"]) >= 77:
        audit_demo(app / "Contents/Resources")
    print(
        "PASS",
        count,
        "files,",
        len(binaries),
        "native executables/libraries, credential and build-path checks",
    )
    return runtime


# Executed only by this test with the bundled interpreter, in synthetic homes.
# Keychain probes are restricted to one random throw-away service per invocation.
CANARY = r"""
import json,sys,sysconfig
from pathlib import Path
base=Path(sys.argv[1])
sys.path.insert(0,str(base/"modules"))
sys.path.append(str(base/"dependencies"))
assert Path(sys.base_prefix).resolve()==(base/"python").resolve()
assert Path(sysconfig.get_config_var("BINDIR")).resolve()==(base/"python/bin").resolve()
from jarvis_connectors import auth
from jarvis_connectors.jarvis import vault
from jarvis_connectors import core
# Use the OS login Keychain, but bind both app stores exclusively to empty test roots.
core.ROOT=Path.cwd()/"connectors"
assert not (core.ROOT/"records.sqlite3").exists()
auth.use_app_vault()
d=json.load(sys.stdin)
vault.SERVICE="local.jarvis.temporary-test."+d["nonce"]
vault.LEGACY="local.jarvis.temporary-test.unused."+d["nonce"]
profile="temporary"+d["nonce"]
op=d["op"]
if op=="write":
    auth.save("notion",profile,{"token":d["value"]})
elif op=="verify":
    assert auth.load("notion",profile)=={"token":d["value"]}
elif op=="absent":
    try:auth.load("notion",profile)
    except RuntimeError as exc: assert str(exc)=="not_connected"
    else:raise AssertionError("unexpected binding")
elif op=="delete":
    auth.disconnect("notion",profile)
else:raise AssertionError("unknown test")
"""


def canary(runtime, tmp):
    one, two = tmp / "First User", tmp / "用户 乙"
    one.mkdir()
    two.mkdir()
    values = {one: secrets.token_hex(24), two: secrets.token_hex(24)}
    nonce = secrets.token_hex(16)

    def run(home, op):
        result = subprocess.run(
            [
                runtime / "python/bin/python3.12",
                "-I",
                "-B",
                "-S",
                "-c",
                CANARY,
                runtime,
            ],
            env={"HOME": str(Path.home()), "PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"},
            cwd=home,
            input=json.dumps(
                {"nonce": nonce, "op": op, "value": values[home]}
            ).encode(),
            capture_output=True,
            timeout=20,
            check=False,
        )
        if result.returncode:
            # No credentials, home paths, traceback content or auth details go to logs.
            kind = (
                result.stderr.splitlines()[-1].split(b":")[0]
                if result.stderr
                else b"error"
            )
            raise RuntimeError(
                (op, kind if re.fullmatch(rb"[a-zA-Z._]{1,70}", kind) else b"error")
            )

    try:
        run(one, "absent")
        run(one, "write")
        run(two, "absent")
        run(two, "write")
        for home, canary_value in values.items():
            run(home, "verify")
            assert all(
                canary_value.encode() not in f.read_bytes()
                for f in home.rglob("*")
                if f.is_file()
            )
    finally:
        for home in values:
            if list(home.rglob("*.ref")):
                run(home, "delete")
                run(home, "absent")
    print(
        "PASS two synthetic homes, macOS Keychain write, new-process read, independent bindings, cleanup"
    )


def validate_archive(archive):
    """Reject ambiguous entries and links before ditto has a chance to follow them."""
    seen = set()
    for member in archive.infolist():
        # Without the ZIP UTF-8 flag, standard readers decode Chinese titles
        # as CP437. Renaming even one bundled file invalidates the signature.
        if (member.filename.startswith("MemoraX Work.app/Contents/Resources/DemoLibrary/")
                and not member.filename.isascii() and not (member.flag_bits & 0x800)):
            raise ValueError("Use UTF-8 ZIP entry names for demo materials")
        path = member.filename.rstrip("/")
        kind = stat.S_IFMT(member.external_attr >> 16)
        key = unicodedata.normalize("NFD", path).casefold()
        if (not member.filename.startswith("MemoraX Work.app/") or
                member.orig_filename != member.filename or "\\" in path or
                any(part in {"", ".", ".."} for part in path.split("/")) or
                kind not in (0, stat.S_IFDIR if member.is_dir() else stat.S_IFREG) or
                key in seen):
            raise ValueError("Untrusted or duplicate bundle path")
        seen.add(key)
    if not seen or archive.testzip() is not None:
        raise ValueError("Damaged distribution")


def main():
    if not __debug__:
        raise RuntimeError("Run distribution checks without -O")
    path = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="Jarvis distribution ") as td:
        tmp = Path(td)
        if path.suffix == ".zip":
            with zipfile.ZipFile(path) as z:
                validate_archive(z)
            subprocess.run(["ditto", "-x", "-k", path, tmp], check=True)
            print("SHA256", hashlib.sha256(path.read_bytes()).hexdigest())
            path = tmp / "MemoraX Work.app"
        runtime = audit(path)
        if "--keychain-canary" in sys.argv[2:]:
            canary(runtime, tmp)


if __name__ == "__main__":
    main()
