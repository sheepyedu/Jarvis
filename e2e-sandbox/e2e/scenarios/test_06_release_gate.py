"""Check the production build boundary without starting an app or any simulators."""

import ast
import hashlib
import plistlib
import re
import subprocess
import sys
import zipfile

from e2e.ax_driver import REPO

SCENARIO_ID = "06"
SCENARIO_NAME = "Release security boundary"
WORLD_PRESET = None
SYMBOL = "JARVIS_SANDBOX"
SEAM = re.compile(
    r"\b(?:SandboxRuntime|SandboxHUD|SandboxPermissionToggle|JARVIS_SANDBOX|JarvisSandbox)\w*\b|local\.jarvis\.sandbox|/v1/sandbox/"
)
DIRECTIVE = re.compile(r"^\s*#(if|elseif|else|endif)\b(.*)")
FORBIDDEN = (b"local.jarvis.sandbox", b"JARVIS_SANDBOX", b"JarvisSandbox")


def project_violations(source):
    """Inspect the generator without executing it (it rewrites the user's project)."""
    tree = ast.parse(source)
    literals = [
        node
        for node in ast.walk(tree)
        if isinstance(node, ast.Constant) and isinstance(node.value, str)
    ]
    if not {"Debug", "Release"} <= {node.value for node in literals}:
        return ["cannot identify both production configurations"]
    # This generator is exclusively for production. Inspect shared flags, target
    # settings, and split literal concatenations as well as the configuration loop.
    issues = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            if SYMBOL in node.value:
                issues.add(node.lineno)
        elif (
            isinstance(node, ast.BinOp)
            and isinstance(node.op, ast.Add)
            and all(
                isinstance(v, ast.Constant) and isinstance(v.value, str)
                for v in (node.left, node.right)
            )
            and SYMBOL in node.left.value + node.right.value
        ):
            issues.add(node.lineno)
    return [f"project.py:{line}" for line in sorted(issues)]


def guarded(condition):
    """Prove that every way to enter this branch requires a positive flag."""
    condition = condition.strip()
    depth = 0
    conjunctions = []
    for match in re.finditer(r"\(|\)|&&|\|\|", condition):
        op = match.group()
        if op == "(":
            depth += 1
        elif op == ")":
            depth -= 1
        elif depth == 0:
            if op == "||":
                return guarded(condition[: match.start()]) and guarded(
                    condition[match.end() :]
                )
            conjunctions.append(match.start())
    if conjunctions:
        pos = conjunctions[0]
        return guarded(condition[:pos]) or guarded(condition[pos + 2 :])
    if condition.startswith("(") and condition.endswith(")"):
        return guarded(condition[1:-1])
    return condition == SYMBOL


def swift_violations(source):
    """A nested #else only negates its own branch, never the enclosing guard."""
    stack, bad = [], []
    for number, line in enumerate(source.splitlines(), 1):
        # Do not interpret a URL inside a Swift string as a line comment.
        for token in re.finditer(r'"(?:\\.|[^"\\])*"|//', line):
            if token.group() == "//":
                line = line[: token.start()]
                break
        directive = DIRECTIVE.match(line)
        if directive:
            kind, condition = directive.groups()
            if kind == "if":
                stack.append(guarded(condition))
            elif not stack:
                bad.append(number)
            elif kind == "endif":
                stack.pop()
            else:
                stack[-1] = kind == "elseif" and guarded(condition)
            continue
        if SEAM.search(line) and not any(stack):
            bad.append(number)
    if stack:
        bad.append("unclosed #if")
    return bad


def run(ctx) -> dict:
    mac = REPO / "macOS"
    issues = project_violations((mac / "Tools/project.py").read_text(encoding="utf-8"))
    ctx.check("Debug and Release do not define JARVIS_SANDBOX", not issues, issues)
    generated = mac / "Jarvis.xcodeproj/project.pbxproj"
    if generated.is_file():
        pbx = generated.read_text()
        ctx.check(
            "Generated project excludes sandbox flags and source files",
            not SEAM.search(pbx) and "SandboxOverlay.swift" not in pbx,
        )
    files = sorted((mac / "Jarvis").rglob("*.swift"))
    violations = []
    for file in files:
        violations.extend(
            f"{file.name}:{n}"
            for n in swift_violations(file.read_text(encoding="utf-8"))
        )
    ctx.metrics["swift_files"] = len(files)
    ctx.check(
        "Swift sandbox references require #if JARVIS_SANDBOX",
        bool(files) and not violations,
        violations,
    )

    app = ctx.release_app or mac / ".build/Derived/Build/Products/Release/MemoraX Work.app"
    app = app.expanduser().resolve()
    if ctx.release_app:
        ctx.check("Explicit distribution exists", app.exists())
    ctx.metrics["release_app_present"] = app.exists()
    if not app.exists():
        ctx.skip(
            "Distribution, executable and Info.plist checks", f"No Release app at {app}"
        )
        return ctx.result()

    ctx.check("Expected an app or distribution archive", app.suffix in {".app", ".zip"})
    audit = subprocess.run(
        [
            sys.executable,
            "-IB",
            str(REPO / "connectors/tools/check_distribution.py"),
            str(app),
        ],
        cwd=REPO,
        capture_output=True,
        text=True,
        timeout=300,
        check=False,
    )
    ctx.metrics["distribution_exit_code"] = audit.returncode
    ctx.check("Distribution audit passed", audit.returncode == 0, audit.stderr[-2000:])
    hits = []
    for name in ("MacOS/MemoraX Work", "Info.plist"):
        if app.suffix == ".zip":
            with zipfile.ZipFile(app) as archive:
                data = archive.read(f"MemoraX Work.app/Contents/{name}")
        else:
            data = (app / "Contents" / name).read_bytes()
        if name == "MacOS/MemoraX Work":
            ctx.metrics["release_sha256"] = hashlib.sha256(data).hexdigest()
        if not data:
            hits.append(f"{name} is empty")
        if name == "Info.plist":
            info = plistlib.loads(data)
            ctx.metrics["release_version"] = info.get("CFBundleShortVersionString")
            ctx.metrics["release_build"] = info.get("CFBundleVersion")
            ctx.check(
                "Production bundle and executable identity",
                info["CFBundleIdentifier"] == "local.jarvis.desktop"
                and info["CFBundleExecutable"] == "MemoraX Work",
            )
            data += plistlib.dumps(info)
        for mark in FORBIDDEN:
            if mark in data or mark.decode().encode("utf-16-le") in data:
                hits.append(f"{name} contains {mark.decode()}")
    ctx.check(
        "Release executable and plist exclude sandbox identifiers and controls",
        not hits,
        hits,
    )
    return ctx.result()
