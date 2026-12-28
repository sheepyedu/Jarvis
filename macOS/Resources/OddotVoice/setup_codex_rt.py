"""One-time private WebRTC runtime. The signed application omits ensurepip."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import venv

PIP = "https://files.pythonhosted.org/packages/44/3c/d717024885424591d5376220b5e836c2d5293ce2011523c9de23ff7bf068/pip-25.3-py3-none-any.whl"
DIGEST = "9655943313a94722b7774661c21049070f6bbb0a1516bf02f7c8d5d9201514cd"
CHECK = "import aiortc,av; assert aiortc.__version__=='1.18.0' and av.__version__=='19.1.0'"


def run(*args):
    with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL) as child:
        try:
            return child.wait(timeout=180)
        finally:
            if child.poll() is None:
                child.kill()


def configure_network():
    # Finder launches do not normally have the shell's proxy or CA environment.
    import urllib.request
    proxies = getattr(urllib.request, "getproxies_macosx_sysconf", urllib.request.getproxies)()
    for key, scheme in (("http", "http"), ("https", "https"), ("all", "socks")):
        name = key + "_proxy"
        if name not in os.environ and name.upper() not in os.environ and proxies.get(scheme):
            url = proxies[scheme]
            if scheme == "socks" and url.startswith("http://"):
                url = "socks5://" + url[7:]
            os.environ[name.upper()] = url
    if not os.environ.get("SSL_CERT_FILE"):
        try:
            import certifi
            if Path(certifi.where()).is_file():
                os.environ["SSL_CERT_FILE"] = certifi.where()
        except ImportError:
            # The signed app keeps Connector dependencies outside the isolated interpreter's path.
            bundled = Path(__file__).resolve().parents[1] / "Connector/dependencies/certifi/cacert.pem"
            if bundled.is_file():
                os.environ["SSL_CERT_FILE"] = str(bundled)
    return os.environ.get("SSL_CERT_FILE")


def preparing(detail):
    print(json.dumps({"type": "preparing", "detail": detail}), flush=True)


def install(root):
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    dest = root / "venv"
    python = dest / "bin/python"
    with (root / ".setup.lock").open("a") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX)
        if python.is_file() and run(python, "-IB", "-c", CHECK) == 0:
            return python
        preparing("Creating the private voice environment")
        ca = configure_network()
        with tempfile.TemporaryDirectory(dir=root) as staging:
            path = Path(staging)
            venv.EnvBuilder(with_pip=False, symlinks=True).create(path)
            exe = path / "bin/python"
            wheel = path / "pip.whl"
            preparing("Downloading the verified pip wheel")
            if run("/usr/bin/curl", "--fail", "--silent", "--show-error", "--location", "--proto", "=https",
                   *(["--cacert", ca] if ca else []),
                   "--retry", "2", "--max-time", "60", "-o", wheel, PIP) or hashlib.sha256(wheel.read_bytes()).hexdigest() != DIGEST:
                raise RuntimeError("pip")
            loader = "import sys,runpy;sys.path.insert(0,sys.argv.pop(1));runpy.run_module('pip',run_name='__main__')"
            preparing("Installing WebRTC and audio codecs")
            if run(exe, "-IB", "-c", loader, wheel, "--isolated", "install", "--disable-pip-version-check",
                   *(["--cert", ca] if ca else []),
                   "--no-cache-dir", "--only-binary=:all:", "--no-compile", "aiortc==1.18.0", "av==19.1.0"):
                raise RuntimeError("install")
            wheel.unlink()
            if run(exe, "-IB", "-c", CHECK):
                raise RuntimeError("import")
            if dest.exists():
                shutil.rmtree(dest)
            path.rename(dest)
        return python


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--launch", action="store_true")
    options = parser.parse_args()
    os.umask(0o077)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        runtime = install(options.root)
        if options.launch:
            print(json.dumps({"type": "launching"}), flush=True)
            os.execv(runtime, [str(runtime), "-IBu", str(Path(__file__).with_name("codex_webrtc.py"))])
        print(json.dumps({"type": "result", "ok": True}))
    except Exception as error:
        print(json.dumps({"type": "error", "code": "bootstrap", "reason": type(error).__name__, "detail": str(error)[:512]}))
        sys.exit(1)
