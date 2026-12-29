"""Physical nonblank, non-comment Python lines. Include glue, prompts in strings and optional paths."""

import ast
import hashlib
import json
import sys
import tokenize
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TREES = ("memorax-dreaming/src/dreaming", "connectors/jarvis_connectors/dreamhost")


def size():
    lines = {}
    tools = set()
    mcp = set()
    dependencies = set()
    fingerprint = hashlib.sha256()
    for tree in TREES:
        for path in sorted((ROOT / tree).rglob("*")):
            if path.suffix not in (".py", ".md"):
                continue
            rel = path.relative_to(ROOT).as_posix()
            fingerprint.update(
                rel.encode() + b"\0" + hashlib.sha256(path.read_bytes()).digest()
            )
            if path.suffix != ".py":
                continue
            with path.open() as src:
                comments = {
                    t.start[0]
                    for t in tokenize.generate_tokens(src.readline)
                    if t.type == tokenize.COMMENT and not t.line[: t.start[1]].strip()
                }
            lines[rel] = sum(
                bool(line.strip()) and n not in comments
                for n, line in enumerate(path.read_text().splitlines(), 1)
            )
            for node in ast.walk(ast.parse(path.read_text())):
                if (
                    isinstance(node, ast.Call)
                    and isinstance(node.func, ast.Name)
                    and node.func.id == "tool"
                ):
                    tools.add(node.args[0].value)
                if isinstance(node, ast.AsyncFunctionDef) and any(
                    isinstance(d, ast.Call)
                    and isinstance(d.func, ast.Attribute)
                    and d.func.attr == "tool"
                    for d in node.decorator_list
                ):
                    mcp.add(node.name)
                if isinstance(node, ast.Import):
                    dependencies.update(m.name.split(".")[0] for m in node.names)
                elif isinstance(node, ast.ImportFrom) and not node.level:
                    dependencies.add(node.module.split(".")[0])
    return {
        "files": len(lines),
        "sloc": sum(lines.values()),
        "trees": {
            tree: sum(v for k, v in lines.items() if k.startswith(tree + "/"))
            for tree in TREES
        },
        "by_file": lines,
        "offline_tools": sorted(tools),
        "mcp_tools": sorted(mcp),
        "imports": sorted(
            dependencies - sys.stdlib_module_names - {"dreaming", "jarvis_connectors"}
        ),
        "runtime_sha256": fingerprint.hexdigest(),
    }


if __name__ == "__main__":
    print(json.dumps(size(), indent=2, sort_keys=True))
