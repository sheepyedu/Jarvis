"""Read-only English UI resource and source checks. Pass a release zip to verify the distribution."""
from pathlib import Path
from zipfile import ZipFile
import json
import plistlib
import re
import subprocess
import sys

mac = Path(__file__).resolve().parents[1]
cjk = re.compile(r'[\u3400-\u9fff\u3001\u3002\uff0c\uff01\uff1f]')

def english(text, label):
    assert not cjk.search(text), label

def verify(resources, label):
    pages = [p for p in resources if re.fullmatch(r"Guides/[^/]+/en-(human|agent)\.md", p)]
    catalog = (mac / "Oddot/ConnectorHub.swift").read_text().split("static let catalog:")[1].split("enum ConnectorBridge")[0]
    sources = {"oddot", *re.findall(r'\.init\(\s*"([a-z-]+)"', catalog)}
    expected = {f"Guides/{source}/en-{role}.md" for source in sources for role in ("human", "agent")}
    assert len(sources) >= 22 and set(pages) == expected, (label, set(pages) ^ expected)
    pages += [p for p in resources if re.fullmatch(r"SourceGuides/[^/]+/en-(human|agent)\.md", p)]
    for page in pages + ["QuickStart-en.html"]:
        english(resources[page].decode("utf-8"), page)
    assert '<html lang="en">' in resources["QuickStart-en.html"].decode()
    for lang in ("en", "zh-Hans"):
        data = resources[lang + ".lproj/InfoPlist.strings"]
        values = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", "--", "-"], input=data))
        for name in ["NSCalendarsFullAccessUsageDescription", "NSDocumentsFolderUsageDescription", "NSDesktopFolderUsageDescription"]:
            assert values[name]
            if lang == "en":
                english(values[name], name)
            else:
                assert cjk.search(values[name]), name
    print("PASS", label, len(pages), "English guides, quick start and localized system prompts")

verify({p.relative_to(mac / "Resources").as_posix():p.read_bytes()
        for p in (mac / "Resources").rglob("*") if p.is_file() and p.suffix in (".html",".md",".strings")}, "source")
for src in (mac / "Oddot").glob("*.swift"):
    code = src.read_text()
    # Detect direct UI literals and the second argument of single-line localized pairs.
    for n,line in enumerate(code.splitlines(),1):
        for match in re.finditer(r'(?:\b(?:Label|Text|TextField|Button|Toggle|Picker|accessibilityLabel|help|alert)\s*\(\s*|\b(?:notice|error)\s*=\s*)"([^"\\]*)"', line):
            english(match[1], (src.name,n))
        for match in re.finditer(r'\bt\("[^"\\]*",\s*"([^"\\]*)"',line):
            english(match[1], (src.name,n))
print("PASS literal UI labels, notices and English string pairs")
if len(sys.argv)>1:
    with ZipFile(sys.argv[1]) as archive:
        root = "Oddot.app/Contents/Resources/"
        entries = {n[len(root):]:archive.read(n) for n in archive.namelist()
                   if n.startswith(root) and n.endswith((".html",".md",".strings"))}
        verify(entries, "release")
        plist = plistlib.loads(archive.read("Oddot.app/Contents/Info.plist"))
        for key in plist:
            if key.endswith("UsageDescription"):
                english(plist[key],key)
        print("PASS release fallback permission language")
