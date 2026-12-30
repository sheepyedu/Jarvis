"""Measure the union of source files imported by clean per-track processes."""

import ast
import hashlib
import sys
import tokenize
from pathlib import Path

from freeze import HERE, ROOT, digest
from judge_wire import pack, require


def loaded():
    files = set()
    for module in tuple(sys.modules.values()):
        filename = getattr(module, "__file__", None)
        if not filename:
            continue
        p = Path(filename).resolve()
        if (
            p.suffix == ".py"
            and p.is_relative_to(ROOT)
            and not p.is_relative_to(HERE)
            and not set(p.parts) & {".venv", ".race_ref", "site-packages"}
        ):
            files.add(str(p.relative_to(ROOT)))
    return sorted(files)


def count(names):
    lines = statements = nodes = lexemes = chars = 0
    deps = set()
    hashes = {}
    for path in sorted(names):
        p = ROOT / path
        require(p.resolve().is_relative_to(ROOT) and p.suffix == ".py")
        src = p.read_text()
        hashes[path] = digest(p)
        chars += len(src)
        with p.open() as stream:
            ts = list(tokenize.generate_tokens(stream.readline))
        comments = {
            t.start[0]
            for t in ts
            if t.type == tokenize.COMMENT and not t.line[: t.start[1]].strip()
        }
        lines += sum(
            bool(x.strip()) and n not in comments
            for n, x in enumerate(src.splitlines(), 1)
        )
        lexemes += sum(
            t.type
            not in (
                tokenize.COMMENT,
                tokenize.NL,
                tokenize.NEWLINE,
                tokenize.INDENT,
                tokenize.DEDENT,
                tokenize.ENDMARKER,
            )
            for t in ts
        )
        for node in ast.walk(ast.parse(src)):
            nodes += 1
            statements += isinstance(node, ast.stmt)
            if isinstance(node, ast.Import):
                deps.update(v.name.split(".")[0] for v in node.names)
            if isinstance(node, ast.ImportFrom) and not node.level:
                deps.add(node.module.split(".")[0])
    return {
        "files": len(names),
        "sloc": lines,
        "statements": statements,
        "nodes": nodes,
        "lexemes": lexemes,
        "python_chars": chars,
        "sha256": digest(hashes),
        "paths": hashes,
        "dependencies": sorted(
            deps
            - sys.stdlib_module_names
            - {"dreaming", "dreamlite", "jarvis_connectors"}
        ),
    }


def measure(manifests):
    sets = {k: set(v["modules"]) for k, v in manifests.items()}
    union = set.union(*sets.values())
    shared = set.intersection(*sets.values())
    result = {"shared": count(shared), "active_union": count(union)}
    trees = ["memorax-dreaming/src", "connectors/jarvis_connectors/dreamhost"]
    result["all_runtime"] = count(
        union
        | {str(f.relative_to(ROOT)) for t in trees for f in (ROOT / t).rglob("*.py")}
    )
    for k, m in manifests.items():
        prompt = m["prompts"]
        schema = m["schemas"]
        result[k] = {
            **count(sets[k]),
            "exclusive": count(sets[k] - shared),
            "prompt_chars": sum(map(len, prompt)) + len(pack(schema)),
            "tool_names": sorted({s["name"] for s in schema}),
            "external": m["external"],
            "assets_sha256": digest([prompt, schema]),
        }
    return result


def fingerprint():
    import subprocess

    # All tracked Python files plus first-party prompt assets, independent of package name.
    names = (
        subprocess.check_output(
            ["git", "ls-files", "-co", "--exclude-standard", "-z"], cwd=ROOT
        )
        .decode()
        .split("\0")
    )
    files = sorted(
        {
            s
            for s in names
            if s
            and not s.startswith("benchmarks/")
            and (s.endswith(".py") or s.startswith("memorax-dreaming/src/"))
            and (ROOT / s).is_file()
        }
    )
    return digest(
        [[s, hashlib.sha256((ROOT / s).read_bytes()).hexdigest()] for s in files]
    )
