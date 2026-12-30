"""The application must not remember the original uv installation path."""

import ast
from pathlib import Path

import pytest
from jarvis_connectors.jarvis.pack import relocate_sysconfig


def test_relocated_managed_interpreter():
    base = Path("/build/copy/python")
    prefix = "/build/original/python"
    build = "/private/var/folders/example/compiler/Python"
    raw = {
        "abs_builddir": build,
        "abs_srcdir": build,
        "prefix": prefix,
        "exec_prefix": prefix,
        "BINDIR": prefix + "/bin",
        "CFLAGS": f"-I{base}/include -L{prefix}/lib",
        "LEVEL": 2,
    }
    script = relocate_sysconfig(f"build_time_vars = {raw!r}\n", base)
    assert str(base) not in script and prefix not in script and build not in script
    values = ast.literal_eval(ast.parse(script).body[0].value)
    assert values["BINDIR"] == "__JARVIS_RUNTIME_PREFIX__/bin"
    assert values["LEVEL"] == 2
    assert values["CFLAGS"].count("__JARVIS_RUNTIME_PREFIX__") == 2


@pytest.mark.parametrize(
    "raw",
    [
        "{}",
        "build_time_vars = make_config()",
        "build_time_vars = {'v':'__JARVIS_RUNTIME_PREFIX__'}",
    ],
)
def test_invalid_generated_module(raw):
    with pytest.raises(ValueError):
        relocate_sysconfig(raw, Path("/build/managed"))
