"""Build a relocatable Apple Silicon macOS app from the locked virtual environment."""

import shutil
import subprocess
import sys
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


def copy_runtime(resources):
    if sys.version_info[:2] != (3, 12) or sys.platform != "darwin":
        raise RuntimeError("build_with_standalone_python_312_on_mac")
    py = resources / "python"
    (py / "bin").mkdir(parents=True)
    shutil.copy2(Path(sys._base_executable).resolve(), py / "bin/python3.12")
    stdlib = Path(sys.base_prefix) / "lib/python3.12"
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
        data = path.read_text()
        token = "__JARVIS_RUNTIME_PREFIX__"
        if token in data:
            raise ValueError("prefix_collision")
        data = data.replace(str(Path(sys.base_prefix).resolve()), token).replace(
            sys.base_prefix, token
        )
        if str(Path.home()) in data:
            raise ValueError("unmapped_build_path")
        path.write_text(
            data
            + '\nimport sys as _sys\nbuild_time_vars = {k: v.replace("__JARVIS_RUNTIME_PREFIX__", _sys.base_prefix) if isinstance(v, str) else v for k, v in build_time_vars.items()}\n'
        )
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


def stage(path):
    """Produce only the private resources for the Jarvis.app target."""
    if path.name != "Connector" or path.parent.name != ".build":
        raise RuntimeError("invalid_build_directory")
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        resources = Path(tmp) / "Connector"
        resources.mkdir()
        copy_runtime(resources)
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
