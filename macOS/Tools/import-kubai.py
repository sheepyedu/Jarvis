"""Build local Apple single-master symbol sets from the official Kubai line SVGs.

python3 -m pip install fonttools==4.60.2 skia-pathops==0.8.0.post2
npm pack kubai-icons-static@0.39.1 --ignore-scripts
python3 Tools/import-kubai.py kubai-icons-static-0.39.1.tgz

Reads native icon mappings and reader icon names. Fixed-size rail templates
also use the original 24-unit view box. Folder templates are left intact.
Keep the original MIT license and THIRD-PARTY-NOTICES.txt alongside the catalog.
"""
import argparse
import base64
import hashlib
import json
import math
from pathlib import Path
import re
import tarfile
import xml.etree.ElementTree as ET

from fontTools.misc.transform import Transform
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.svgLib.path import parse_path
import pathops

VERSION = "0.39.1"
INTEGRITY = "MwslH9B706ogWLrZ0Ijc+5TqTobN/sNqIWwGeMsfW9KhQcSLSQw1zb8Cjc6feI+6nl1Vrw2SxbqluxPryIheWA=="
INFO = {"author": "xcode", "version": 1}
METADATA = {"info": INFO, "symbols": [{"idiom": "universal", "filename": "symbol.svg"}]}
RAIL = {"sidebar", "search", "square-pen", "book-ai", "circle-check", "sunrise",
        "route", "list-view", "message-square-plus", "more-horizontal", "pin-tilt-filled"}


def filled_pin(raw):
    # The package only ships pin-tilt in svg-line. Fill its closed head and
    # preserve the original stroke on the open needle, including its round tip.
    svg = ET.fromstring(raw)
    head, = [p for p in svg.findall("{*}path") if p.attrib["d"].rstrip().upper().endswith("Z")]
    head.set("fill", "currentColor")
    ET.register_namespace("", "http://www.w3.org/2000/svg")
    return ET.tostring(svg, encoding="utf-8")


def transform(value):
    matrix = Transform()
    for op, args in re.findall(r"(\w+)\(([^)]+)\)", value):
        numbers = list(map(float, re.split(r"[, ]+", args)))
        if op == "matrix":
            matrix = matrix.transform(numbers)
        elif op == "translate":
            matrix = matrix.translate(*numbers)
        elif op == "scale":
            matrix = matrix.scale(*numbers)
        elif op == "rotate":
            angle, x, y = numbers
            matrix = matrix.translate(x, y).rotate(math.radians(angle)).translate(-x, -y)
        else:
            raise ValueError("Unsupported transform: " + op)
    return matrix


def merge(paths):
    result = pathops.Path()
    for path in paths:
        if len(path):
            result = pathops.op(result, path, pathops.PathOp.UNION)
    return result


def outline(node):
    # Apple's symbol importer requires closed filled contours, including for
    # round line endings, standalone dots, intersections and masked cutouts.
    line = pathops.Path()
    parse_path(node.attrib["d"], line.getPen())
    parts = []
    if node.get("fill") != "none":
        parts.append(line.transform())
    if node.get("stroke"):
        cap = pathops.LineCap.ROUND_CAP if node.get("stroke-linecap") == "round" else pathops.LineCap.BUTT_CAP
        join = pathops.LineJoin.ROUND_JOIN if node.get("stroke-linejoin") == "round" else pathops.LineJoin.MITER_JOIN
        line.stroke(float(node.attrib["stroke-width"]), cap, join, 4)
        line.convertConicsToQuads(0.003)
        parts.append(line)
    result = merge(parts)
    if node.get("transform"):
        result = result.transform(*transform(node.attrib["transform"]))
    return result


def convert(raw):
    svg = ET.fromstring(raw)
    if svg.get("viewBox") != "0 0 24 24":
        raise ValueError("Unexpected icon bounds")
    for node in svg.iter():
        node.tag = node.tag.rsplit("}", 1)[-1]
    # This release uses black knockout paths on white rectangular masks.
    cuts = {mask.attrib["id"]: merge(map(outline, mask.findall("path")))
            for mask in svg.findall("defs/mask")}

    def render(node):
        if node.tag == "path":
            return outline(node)
        if node.tag == "g":
            mask = re.fullmatch(r"url\(#([\w-]+)\)", node.attrib["mask"])[1]
            return pathops.op(merge(map(render, node)), cuts[mask], pathops.PathOp.DIFFERENCE)
        raise ValueError("Unsupported element: " + node.tag)

    path = merge(render(n) for n in svg if n.tag != "defs")
    if not len(path) or path.area <= 0:
        raise ValueError("Empty outline")
    # Scale 24 design units to the same 120-unit advance and cap-height
    # midpoint (1160.5) as the app's other custom medium symbols.
    pen = SVGPathPen(None, ntos=lambda n: f"{n:.4f}".rstrip("0").rstrip(".") or "0")
    path.draw(pen)
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="3300" height="2200" viewBox="0 0 3300 2200">
<g id="Guides">
  <line id="Baseline-S" x1="200" y1="696" x2="3100" y2="696" stroke="black"/>
  <line id="Capline-S" x1="200" y1="625" x2="3100" y2="625" stroke="black"/>
  <line id="Baseline-M" x1="200" y1="1196" x2="3100" y2="1196" stroke="black"/>
  <line id="Capline-M" x1="200" y1="1125" x2="3100" y2="1125" stroke="black"/>
  <line id="Baseline-L" x1="200" y1="1696" x2="3100" y2="1696" stroke="black"/>
  <line id="Capline-L" x1="200" y1="1625" x2="3100" y2="1625" stroke="black"/>
  <line id="left-margin-Regular-M" x1="1300" y1="1080" x2="1300" y2="1240" stroke="black"/>
  <line id="right-margin-Regular-M" x1="1420" y1="1080" x2="1420" y2="1240" stroke="black"/>
</g>
<g id="Symbols">
  <g id="Regular-M" transform="matrix(5 0 0 5 1300 1100.5)">
    <path d="{pen.getCommands()}"/>
  </g>
</g>
</svg>
'''


def write(path, content):
    if not path.exists() or path.read_text() != content:
        path.write_text(content)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    src = (root / "Jarvis/DeskIcons.swift").read_text()
    lines = src.split("static let kubai:", 1)[1].split("\n    ]", 1)[0]
    names = set(re.findall(r'^        "[^"]+": "([\w-]+)",', lines, re.M))
    # Include reader-only glyphs for the native UI Kit preview.
    reader = (root / "Jarvis/ReaderHTML.swift").read_text().split("enum ReaderIcon:", 1)[1].split("\n}", 1)[0]
    names.update(alias or key for key, alias in re.findall(r'^    case (\w+)(?: = "([\w-]+)")?$', reader, re.M))
    if not names:
        parser.error("No Kubai symbols referenced")
    if not RAIL <= names:
        parser.error("Missing rail icon mappings: " + ", ".join(sorted(RAIL - names)))
    catalog = root / "Resources/Kubai.xcassets"
    digest = hashlib.sha512(args.archive.read_bytes()).digest()
    if base64.b64encode(digest).decode() != INTEGRITY:
        parser.error("Expected official npm kubai-icons-static@" + VERSION)
    with tarfile.open(args.archive) as package:
        sources = {Path(f.name).stem: f for f in package if f.name.startswith("package/svg-line/") and f.name.endswith(".svg")}
        variants = {"pin-tilt-filled": "pin-tilt"}
        missing = {variants.get(name, name) for name in names} - sources.keys()
        if missing:
            parser.error("Unknown Kubai line icons: " + ", ".join(sorted(missing)))
        files, templates = {}, {}
        for name in sorted(names):
            try:
                svg = package.extractfile(sources[variants.get(name, name)]).read()
                if name == "pin-tilt-filled":
                    svg = filled_pin(svg)
                files[name] = convert(svg)
                if name in RAIL:
                    templates[name] = svg.decode().strip()
            except Exception as exc:
                raise ValueError(f"Failed to convert {name}") from exc
    catalog.mkdir(exist_ok=True, parents=True)
    if not (catalog / "Contents.json").exists():
        write(catalog / "Contents.json", json.dumps({"info": INFO}) + "\n")
    for name, svg in files.items():
        directory = catalog / ("kubai-symbol-" + name + ".symbolset")
        directory.mkdir(exist_ok=True)
        write(directory / "Contents.json", json.dumps(METADATA) + "\n")
        write(directory / "symbol.svg", svg)
    for name, svg in templates.items():
        directory = catalog / ("kubai-" + name + ".imageset")
        directory.mkdir(exist_ok=True)
        metadata = {"images": [{"filename": name + ".svg", "idiom": "universal"}], "info": INFO,
                    "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"}}
        write(directory / "Contents.json", json.dumps(metadata, indent=2) + "\n")
        write(directory / (name + ".svg"), svg + "\n")
    print(f"Generated {len(files)} Kubai line symbols and {len(templates)} rail templates in {catalog}")


if __name__ == "__main__":
    main()
