"""Smoke-test a locally built release without the checkout, site-packages or CLI tools."""
import os
import subprocess
import sys
import tempfile
from pathlib import Path


def probe(resources):
    import importlib
    import pkgutil
    import runpy
    import ssl
    from importlib import metadata

    runtime = resources / "Connector"
    assert sys.flags.isolated and sys.flags.no_site and sys.dont_write_bytecode
    # ExtraSource launches these files without the connector import paths.
    for file in ("connector_sources.py", "runtime.py", "worker.py"):
        runpy.run_path(str(resources / "JarvisID" / file), run_name="audit_module")
    sys.path.insert(0, str(runtime / "modules"))
    sys.path.append(str(runtime / "dependencies"))
    import sqlite3

    import certifi
    import dreaming
    import dreamlite
    import jarvis_connectors
    import numpy
    import soupsieve
    from bs4 import BeautifulSoup
    from dreamlite.catalog import shifts
    from mcp.server.fastmcp import FastMCP
    from packaging.requirements import Requirement
    from packaging.utils import canonicalize_name

    assert FastMCP and len(list(Path(dreaming.__file__).parent.rglob("*.md"))) == 4
    assert numpy.arange(4).sum() == 6 and isinstance(shifts("data" * 150), list)
    assert soupsieve.select_one("b", BeautifulSoup("<b>ok</b>", "html.parser")).text == "ok"
    assert dreamlite.select("B+").backend.enabled and not dreamlite.select("B-").backend.enabled
    assert dreamlite.select("A").backend.account is None
    with sqlite3.connect(":memory:") as test:
        test.execute("CREATE VIRTUAL TABLE docs USING fts5(body)")

    distributions = {canonicalize_name(d.name): d for d in metadata.distributions()}
    edges = 0
    for dist in distributions.values():
        for req in map(Requirement, dist.requires or ()):
            if req.marker and not req.marker.evaluate({"extra": ""}):
                continue
            target = distributions.get(canonicalize_name(req.name))
            assert target and target.version in req.specifier, (dist.name, str(req))
            edges += 1
    ssl.create_default_context(cafile=certifi.where())
    names = []
    for info in pkgutil.walk_packages(jarvis_connectors.__path__, "jarvis_connectors."):
        if info.name.endswith(".__main__"):
            continue
        importlib.import_module(info.name)
        names.append(info.name)
    for filename in sys.path:
        assert Path(filename).resolve().is_relative_to(resources), filename
    for module in list(sys.modules.values()):
        filename = getattr(module, "__file__", None)
        if filename and os.path.isabs(filename) and module is not sys.modules["__main__"]:
            assert Path(filename).resolve().is_relative_to(resources), filename
    print("PASS isolated runtime:", len(distributions), "distributions,", edges,
          "dependency edges,", len(names), "connector modules, 3 standalone workers and TLS")


def check(app):
    resources = Path(app).resolve() / "Contents/Resources"
    with tempfile.TemporaryDirectory(prefix="Jarvis 干净环境 ") as home:
        subprocess.run(
            [resources / "Connector/python/bin/python3.12", "-I", "-S", "-B", "-",
             "--probe", resources],
            input=Path(__file__).read_bytes(), check=True, cwd=home, timeout=60,
            env={"HOME": home, "CFFIXED_USER_HOME": home, "PATH": "/bin:/usr/bin",
                 "LC_ALL": "en_US.UTF-8", "TMPDIR": home},
        )


if __name__ == "__main__":
    if sys.argv[1] == "--probe":
        probe(Path(sys.argv[2]))
    else:
        check(sys.argv[1])
