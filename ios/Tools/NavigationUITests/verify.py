#!/usr/bin/env python3
"""Check native XCTest receipts, map the original PNG files to readable names."""
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import sys

def verify(out, *, legacy_four=False, legacy_five=False, people_only=False):
    summary = json.loads((out / "summary.json").read_text())
    receipt = json.loads((out / "device.json").read_text())
    devices = {"Jarvis-AppChecks72", "Jarvis-PeopleTest103"} if people_only else {"Jarvis-AppChecks72"}
    assert receipt["name"] in devices and receipt["state"] == "Shutdown"
    assert sum((legacy_four, legacy_five, people_only)) <= 1
    dark = not (legacy_four or people_only)
    people = not (legacy_four or legacy_five)
    count = 2 if people_only else 4 + int(dark) + 2 * int(people)
    assert summary["passedTests"] == count and summary["failedTests"] == 0 and summary["totalTestCount"] == count
    tests = json.loads((out / "attachments/manifest.json").read_text())
    names = ["memory-01-home", "memory-02-overview", "memory-03-category", "memory-04-restored",
             "memory-05-preserved", "chat-01-existing", "chat-02-landing"]
    expected = {language + "-" + n for n in names for language in ["zh","en"]}
    if people_only: expected.clear()
    if dark: expected.add("zh-dark-04-home")
    if people:
        expected.update({"zh-memory-overview", "zh-people-category", "zh-people-map",
                         "zh-selected", "zh-list", "zh-family", "en-people-map", "en-legend"})
    frames = {}
    directory = out / "screens"
    directory.mkdir(exist_ok=True)
    for item in tests:
        for attachment in item["attachments"]:
            label = attachment.get("suggestedHumanReadableName", "")
            name = next((n for n in expected if n in label), None)
            if not name:
                continue
            src = out / "attachments" / attachment["exportedFileName"]
            raw = src.read_bytes()
            assert raw[:8] == b'\x89PNG\r\n\x1a\n' and name not in frames
            size = struct.unpack(">II", raw[16:24])
            assert size[0] > 1000 and size[1] > 2000
            dest = directory / (name+".png")
            if not dest.exists():
                os.link(src,dest)
            assert raw == dest.read_bytes()
            frames[name] = {"size":size,"source":src.name,"case":item["testIdentifier"],
                            "sha256":hashlib.sha256(raw).hexdigest()}
    assert set(frames) == expected, expected - frames.keys()
    assert len({tuple(x["size"]) for x in frames.values()}) == 1
    log = (out/"xcodebuild.log").read_text()
    raw_taps = re.findall(r'\bTap "([^"]+)" Button',log)
    # XCTest can report the accessibility label before SwiftUI attaches the
    # identifier to a native tab. Preserve the original log strings as well.
    tab_names = {"记忆":"tab.memory","Memory":"tab.memory","Work":"tab.work","设置":"tab.settings",
                 "Settings":"tab.settings","Jarvis":"tab.jarvis"}
    taps = [tab_names.get(x,x) for x in raw_taps]
    if dark:
        cycle = ["tab.memory", "tab.work", "tab.settings", "tab.jarvis"] * 4
        assert any(taps[i:i+16] == cycle for i in range(len(taps)-15))
    if not people_only:
        assert taps.count("tab.memory") == (10 if dark else 6) and taps.count("home.newChat") == 2
        assert taps.count("memory.category.projects") == 4 and taps.count("tab.jarvis") == (6 if dark else 2)
    if people:
        assert taps.count("memory.category.people") == 1 and taps.count("memory.map") == 1
        assert taps.count("people.layout") == 2 and taps.count("people.info") == 1
        assert sum(x.startswith("people.node.") for x in taps) == 1
        assert taps.count("memory.back") == 1
    assert len(taps) == (0 if people_only else 30 if dark else 14) + (9 if people else 0)
    (out/"receipt.json").write_text(json.dumps(dict(passed=summary["passedTests"], device=receipt["name"],
            simulator=receipt["state"], taps=taps, rawTaps=raw_taps, frames=frames), indent=2, ensure_ascii=False))
    print(f"PASS {summary['passedTests']} XCTest methods, {len(taps)} taps, {len(frames)} named full-size PNGs, {receipt['name']} shut down")

if __name__ == "__main__":
    verify(Path(sys.argv[1]), legacy_four="--legacy-four" in sys.argv[2:],
           legacy_five="--legacy-five" in sys.argv[2:], people_only="--people-only" in sys.argv[2:])
