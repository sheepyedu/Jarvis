#!/bin/bash
set -euo pipefail
umask 077
export PYTHONDONTWRITEBYTECODE=1
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
out="$root/e2e-sandbox/.build"
app="$out/JarvisSandbox.app"
[[ ! -L "$out" ]] || { echo 'Refusing a linked build directory.' >&2; exit 1; }
mkdir -p "$out"
[[ ! -L "$app" && ! -L "$out/build.lock" && ! -L "$out/build.sha256" ]] || exit 1
case "${1:-}" in
    ''|--force) ;;
    *) echo "Usage: $0 [--force]" >&2; exit 64 ;;
esac

# Concurrent world launches share one build. Hold the lock across compilation,
# signing and publication, and release it automatically even on interruption.
if [[ ${JARVIS_SANDBOX_BUILD_LOCKED:-} != 1 ]]; then
    exec /usr/bin/python3 -B -c '
import fcntl, os, sys
lock = open(sys.argv[1], "a")
fcntl.flock(lock, fcntl.LOCK_EX)
os.set_inheritable(lock.fileno(), True)
os.environ["JARVIS_SANDBOX_BUILD_LOCKED"] = "1"
os.execv("/bin/bash", ["bash", *sys.argv[2:]])
' "$out/build.lock" "$root/e2e-sandbox/app/build_sandbox_app.sh" "$@"
fi
DEVELOPER_DIR=$(bash macOS/Tools/developer-dir.sh)
export DEVELOPER_DIR
SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
export SDKROOT
zstd="${ZSTD_LIBRARY:-${JARVIS_ZSTD_LIBRARY:-}}"
if [[ -z "$zstd" ]]; then
    zstd=/opt/homebrew/opt/zstd/lib/libzstd.a
    [[ -f "$zstd" ]] || zstd=/usr/local/opt/zstd/lib/libzstd.a
fi
[[ "$zstd" = /* && -f "$zstd" ]] || { echo 'Install static zstd or set ZSTD_LIBRARY or JARVIS_ZSTD_LIBRARY.' >&2; exit 1; }
connector=macOS/.build/Connector
if [[ ! -x "$connector/python/bin/python3.12" || ! -f "$connector/run.py" ]]; then
    (cd connectors && .venv/bin/python -B -m jarvis_connectors.jarvis.pack ../macOS/.build/Connector) >&2
fi
plist=macOS/Jarvis/Info.plist
[[ -f "$plist" ]] || plist=macOS/Info.plist
wechat=connectors/jarvis_connectors/wechat_local.py
identity=$(e2e-sandbox/cert/ensure_dev_cert.sh --print-identity)
stage=$(mktemp -d "$out/staging.XXXXXXXX")
cleanup() {
    if [[ -d "$stage/previous.app" && ! -e "$app" ]]; then
        mv "$stage/previous.app" "$app" || return 1
    fi
    rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
# Other teams may edit the live tree during the whole-module compile. Hash and
# build the same unmodified snapshot, never a mixture of successive reads.
mkdir "$stage/sources"
cp macOS/Jarvis/*.swift e2e-sandbox/app/SandboxOverlay.swift "$stage/sources/"
compiler_key=$({
    xcrun swiftc --version 2>&1
    printf '%s\n' "$SDKROOT"
    (cd "$stage/sources" && shasum -a 256 *.swift)
    shasum -a 256 "$zstd" e2e-sandbox/app/build_sandbox_app.sh
    uname -m
} | shasum -a 256 | cut -d' ' -f1)
# Check the same inputs after copying, before publishing a cross-revision bundle.
package_fingerprint() {
/usr/bin/python3 -B -c '
import hashlib, pathlib, sys
h = hashlib.sha256(sys.argv[1].encode())
for base in map(pathlib.Path, sys.argv[2:]):
    for path in sorted(base.rglob("*")) if base.is_dir() else [base]:
        if "__pycache__" in path.parts or not path.is_file():
            continue
        h.update(str(path).encode() + b"\0" + str(path.stat().st_mode).encode())
        h.update(hashlib.sha256(path.read_bytes()).digest())
print(h.hexdigest())
' "$identity" "$plist" macOS/Resources "$wechat" "$connector"
}
package_key=$(package_fingerprint)
stamp="$out/build.sha256"
if [[ ${1:-} != --force && -f "$stamp" && -x "$app/Contents/MacOS/JarvisSandbox" ]] &&
    [[ $(cat "$stamp") == "$compiler_key $package_key" ]] && codesign --verify --deep --strict "$app"; then
    printf '%s\n' "$app"
    exit 0
fi
bundle="$stage/JarvisSandbox.app"
resources="$bundle/Contents/Resources"
binary="$bundle/Contents/MacOS/JarvisSandbox"
mkdir -p "$resources/Connector" "$bundle/Contents/MacOS"
if [[ ${1:-} != --force && -f "$stamp" && -x "$app/Contents/MacOS/JarvisSandbox" ]] &&
    [[ $(cut -d' ' -f1 "$stamp") == "$compiler_key" ]] && codesign --verify --deep --strict "$app"; then
    cp "$app/Contents/MacOS/JarvisSandbox" "$binary"
else
    xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
        -whole-module-optimization -Onone -num-threads 4 -D JARVIS_SANDBOX -D JARVIS_ZSTD \
        "$stage/sources/"*.swift "$zstd" -framework AVKit -Xlinker -needed_framework -Xlinker AVKit -o "$binary"
fi
/usr/bin/python3 -B -c '
import plistlib, sys
from pathlib import Path
info = plistlib.loads(Path(sys.argv[1]).read_bytes())
info.update(CFBundleIdentifier="local.jarvis.sandbox", CFBundleName="JarvisSandbox",
            CFBundleDisplayName="MemoraX Work Sandbox", CFBundleExecutable="JarvisSandbox",
            CFBundlePackageType="APPL", CFBundleVersion="1", CFBundleShortVersionString="1.0",
            LSMinimumSystemVersion="26.0", LSUIElement=True, NSPrincipalClass="NSApplication")
Path(sys.argv[2]).write_bytes(plistlib.dumps(info))
' "$plist" "$bundle/Contents/Info.plist"
rsync -a --exclude='__pycache__' macOS/Resources/ "$resources/"
rsync -a --exclude='__pycache__' "$connector/" "$resources/Connector/"
cp "$wechat" "$resources/"

[[ "$(package_fingerprint)" == "$package_key" ]] || {
    echo "Sandbox resources changed during build. Please retry." >&2; exit 1
}
# A completed older snapshot can never claim to test later edits.
check_sources() {
    /usr/bin/python3 -B - "$stage/sources" <<'PYEND'
from pathlib import Path
import sys
files = [*Path('macOS/Jarvis').glob('*.swift'), Path('e2e-sandbox/app/SandboxOverlay.swift')]
snapshot = Path(sys.argv[1])
if ({f.name for f in files} != {f.name for f in snapshot.glob('*.swift')} or
        any(f.read_bytes() != (snapshot / f.name).read_bytes() for f in files)):
    sys.exit("Sandbox Swift sources changed during build. Please retry.")
PYEND
}

sign() {
    /usr/bin/python3 -B -c '
import subprocess, sys
try:
    sys.exit(subprocess.run(["/usr/bin/codesign", "--force", "--timestamp=none",
                             "--sign", sys.argv[1], sys.argv[2]], timeout=30).returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)
' "$1" "$bundle"
}
if ! sign "$identity"; then
    [[ "$identity" != - ]] || exit 1
    echo 'Jarvis Sandbox: keychain signing unavailable, falling back to ad-hoc.' >&2
    sign -
    package_key=retry-identity
fi
codesign --verify --deep --strict "$bundle"
check_sources
links=$(xcrun otool -L "$binary")
grep -Fq '/AVKit.framework/' <<< "$links" || { echo "AVKit not linked" >&2; exit 1; }
if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
if ! mv "$bundle" "$app"; then
    [[ ! -d "$stage/previous.app" ]] || mv "$stage/previous.app" "$app"
    exit 1
fi
printf '%s %s\n' "$compiler_key" "$package_key" >"$stage/build.sha256"
mv "$stage/build.sha256" "$stamp"
printf '%s\n' "$app"
