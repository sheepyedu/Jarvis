"""Build a relocatable Apple Silicon macOS app from the locked virtual environment."""

import ast
import hashlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
from importlib import metadata
from pathlib import Path

HERE = Path(__file__).resolve().parent
RUNTIME = [
    "requests",
    "keyring",
    "google-auth-oauthlib",
    "beautifulsoup4",
    "openpyxl",
    "defusedxml",
    "jaraco.classes",
    "jaraco.context",
    "jaraco.functools",
    "oauthlib",
    "cryptography",
    "et_xmlfile",
    "packaging",
    "idna",
    "pycparser",
    "google-auth",
    "requests-oauthlib",
    "more-itertools",
    "typing-extensions",
    "pyasn1",
    "pyasn1-modules",
    "cffi",
    "certifi",
    "charset-normalizer",
    "urllib3",
    "soupsieve",
]


def relocate_sysconfig(data: str, base: Path) -> str:
    """Relocate both a live uv installation and a copied managed interpreter."""
    token = "__JARVIS_RUNTIME_PREFIX__"
    if token in data:
        raise ValueError("prefix_collision")
    # uv may already have patched build_time_vars at its original installation
    # site. Parse the generated dictionary as data, without importing a module.
    assignments = [
        node for node in ast.parse(data).body
        if isinstance(node, ast.Assign)
        and any(isinstance(t, ast.Name) and t.id == "build_time_vars" for t in node.targets)
    ]
    if len(assignments) != 1:
        raise ValueError("invalid_sysconfig")
    config = ast.literal_eval(assignments[0].value)
    prefixes = {str(base), str(base.resolve())}
    # The interpreter build directory can be a vendor temp path unrelated
    # to either installation prefix. These fields are never used to build
    # extensions in the desktop runtime, but still travel in its stdlib.
    for name in ("prefix", "exec_prefix", "abs_builddir", "abs_srcdir"):
        prefix = config.get(name)
        if prefix and Path(prefix).is_absolute() and prefix != "/":
            prefixes.add(prefix)
    for prefix in sorted(prefixes, key=len, reverse=True):
        data = data.replace(prefix, token)
    if str(Path.home()) in data or "/Users/" in data or "/private/var/folders/" in data:
        raise ValueError("unmapped_build_path")
    return (
        data
        + "\nimport sys as _sys\n"
        + 'build_time_vars = {k: v.replace("__JARVIS_RUNTIME_PREFIX__", _sys.base_prefix) '
        + 'if isinstance(v, str) else v for k, v in build_time_vars.items()}\n'
    )


def copy_runtime(resources):
    if sys.version_info[:2] != (3, 12) or sys.platform != "darwin":
        raise RuntimeError("build_with_standalone_python_312_on_mac")
    py = resources / "python"
    (py / "bin").mkdir(parents=True)
    binary = py / "bin/python3.12"
    shutil.copy2(Path(sys._base_executable).resolve(), binary)
    stdlib = Path(sys.base_prefix) / "lib/python3.12"
    # Standalone Python builds can link libpython dynamically. Keep their
    # executable-relative rpath and remove the builder's absolute install ID
    # from the copy before the normal signing pass below.
    library = "libpython3.12.dylib"
    install_id = "@rpath/" + library
    if install_id.encode() in binary.read_bytes():
        target = py / "lib" / library
        target.parent.mkdir()
        shutil.copy2(stdlib.parent / library, target)
        subprocess.run(
            ["/usr/bin/install_name_tool", "-id", install_id, target], check=True
        )
    shutil.copytree(
        stdlib,
        py / "lib/python3.12",
        ignore=shutil.ignore_patterns(
            "__pycache__",
            "site-packages",
            "*.pyc",
            "config-3.12-*",
            "idlelib",
            "tkinter",
            "turtledemo",
            "_tkinter.*",
            "ensurepip",
            "test",
            "tests",
            "*.a",
        ),
    )
    # uv rewrites installation prefixes inside the generated sysconfig module.
    # Resolve at runtime in the relocated interpreter, never against the build host.
    for path in (py / "lib/python3.12").glob("_sysconfigdata*.py"):
        path.write_text(relocate_sysconfig(path.read_text(), Path(sys.base_prefix)))
    dest = resources / "dependencies"
    for name in RUNTIME:
        dist = metadata.distribution(name)
        for file in dist.files or []:
            if (
                ".." in file.parts
                or file.is_absolute()
                or file.name in {"direct_url.json", "RECORD"}
                or "__pycache__" in file.parts
            ):
                continue
            src = Path(dist.locate_file(file))
            if src.is_file() and file.suffix != ".pyc":
                path = dest / file
                path.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src, path)
    for file in resources.rglob("*"):
        if (
            file.suffix in {".so", ".dylib"}
            or file.name == "python3.12"
            and file.is_file()
        ):
            subprocess.run(
                ["/usr/bin/codesign", "--force", "--sign", "-", file],
                check=True,
                capture_output=True,
            )


def copy_wecom(resources):
    """Extract only the signed-in-place macOS helper and MIT notice. No npm at build/run time."""
    vendor = HERE.parent / "wecom/vendor"
    archive = vendor / "wecom-cli-darwin-arm64-1.3.6.tgz"
    if hashlib.sha256(archive.read_bytes()).hexdigest() != "2c35b1e143c8e42d40d081ab095aa8d0e3ea23a8c6edc618eccfad05e405b99a":
        raise RuntimeError("wecom_distribution_changed")
    with tarfile.open(archive, "r:gz") as package:
        binary = package.extractfile("package/bin/wecom-cli").read()
        license_text = package.extractfile("package/LICENSE").read()
    if (hashlib.sha256(binary).hexdigest() != "9cf61b1cae96dc4eb27d83321bcdad7c02fa56f94dc22b1789dbdddfe33f6d86"
            or license_text != (vendor / "LICENSE").read_bytes()):
        raise RuntimeError("wecom_payload_changed")
    destination = resources / "wecom"
    destination.mkdir(mode=0o755)
    cli = destination / "wecom-cli"
    cli.write_bytes(binary)
    cli.chmod(0o755)
    (destination / "LICENSE").write_bytes(license_text)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", cli], check=True)


def stage(path):
    """Produce only the private resources for the MemoraX Work.app target."""
    if path.name != "Connector" or path.parent.name != ".build":
        raise RuntimeError("invalid_build_directory")
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        resources = Path(tmp) / "Connector"
        resources.mkdir()
        copy_runtime(resources)
        copy_wecom(resources)
        dest = resources / "modules/jarvis_connectors"
        for source in HERE.parent.rglob("*"):
            rel = source.relative_to(HERE.parent)
            if (
                not source.is_file()
                or source.is_symlink()
                or "__pycache__" in rel.parts
                or source.name
                in (
                    "wechat_db.py",
                    "wechat_local.py",
                    "wechat_verify.py",
                    "portable.py",
                    "pack.py",
                )
                or source.suffix != ".py"
            ):
                continue
            (dest / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, dest / rel)
        # Keep only the public ID for compatibility with an old registered receiver.
        from ..x.native import origin

        (dest / "x/legacy_origin.txt").write_text(origin(), encoding="ascii")
        shutil.copyfile(HERE / "portable.py", resources / "run.py")
        shutil.copyfile(HERE / "QuickStart.html", resources / "QuickStart.html")
        (resources / "illustrations").mkdir()
        for illustration in (HERE / "illustrations").glob("*.png"):
            if illustration.is_symlink():
                raise ValueError("unexpected link")
            shutil.copyfile(
                illustration, resources / "illustrations" / illustration.name
            )
        if path.exists():
            if path.is_symlink() or not (path / "run.py").is_file():
                raise RuntimeError("unknown_build_directory")
            path.rename(Path(tmp) / "old")
        resources.rename(path)


if __name__ == "__main__":
    stage(Path(sys.argv[1]).absolute())
