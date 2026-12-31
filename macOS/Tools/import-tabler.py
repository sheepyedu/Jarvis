"""Refresh Jarvis's vector symbols offline. Only needed when adding/updating icons.

From macOS/, with fonttools available, run
    npm pack @tabler/icons-webfont@3.64.0 --ignore-scripts
    python3 Tools/import-tabler.py tabler-icons-webfont-3.64.0.tgz
The app uses the checked-in symbol catalog. It never loads or installs the font.
"""
import json
from pathlib import Path
import re
import sys
import tarfile

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parents[1]
VERSION = "3.64.0"
CATALOG = ROOT / "Resources/Tabler.xcassets"
INFO = {"author": "xcode", "version": 1}


def symbol(path):
    # One medium master. Tabler's 1000-unit grid is centred on (500,400).
    # Align to the typographic cap height, independently of the ink bounds.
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
  <g id="Regular-M" transform="matrix(0.12 0 0 -0.12 1300 1208.5)">
    <path d="{path}"/>
  </g>
</g>
</svg>
'''


def write(file, value):
    if not file.exists() or file.read_text() != value:
        file.write_text(value)


def main(archive):
    with tarfile.open(archive) as package:
        meta = json.load(package.extractfile("package/package.json"))
        if (meta["name"], meta["version"]) != ("@tabler/icons-webfont", VERSION):
            raise ValueError("Expected @tabler/icons-webfont@" + VERSION)
        css = package.extractfile("package/dist/tabler-icons.css").read().decode()
        font = TTFont(package.extractfile("package/dist/fonts/tabler-icons.ttf"))
        license_text = package.extractfile("package/LICENSE").read().decode()
    codes = dict(re.findall(r'\.ti-([\w-]+):before\s*\{\s*content: "\\([\da-f]+)"', css))
    if font["head"].unitsPerEm != 1000:
        raise ValueError("Unexpected glyph scale")
    glyphs, cmap = font.getGlyphSet(), font.getBestCmap()
    source = (ROOT / "Jarvis/DeskIcons.swift").read_text()
    # Only the retained variants and filled state markers still use Tabler.
    tabler = source.split("static let retained:", 1)[1].split("\n}", 1)[0]
    names = set(re.findall(r'^        "[^"]+": \(?"([\w-]+)",', tabler, re.M))
    if not names:
        raise ValueError("No Tabler icons referenced")
    symbols = {}
    for name in sorted(names):
        pen = SVGPathPen(glyphs)
        glyphs[cmap[int(codes[name], 16)]].draw(pen)
        if not pen.getCommands():
            raise ValueError("Missing outline for " + name)
        symbols[name] = symbol(pen.getCommands())
    CATALOG.mkdir(exist_ok=True)
    write(CATALOG / "Contents.json", json.dumps({"info": INFO}) + "\n")
    write(ROOT / "Resources/Tabler-LICENSE.txt", license_text)
    for name, svg in symbols.items():
        folder = CATALOG / ("tabler-" + name + ".symbolset")
        folder.mkdir(exist_ok=True)
        metadata = {"info": INFO, "symbols": [{"idiom": "universal", "filename": "symbol.svg"}]}
        write(folder / "Contents.json", json.dumps(metadata) + "\n")
        write(folder / "symbol.svg", svg)
    print(f"Imported {len(symbols)} Tabler icons from {VERSION}")


if __name__ == "__main__":
    main(sys.argv[1])
