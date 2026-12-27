#!/usr/bin/env python3
"""Run the production contact layout with collision, bounds and ranking checks."""
import subprocess
import tempfile
from pathlib import Path

source = (Path(__file__).resolve().parents[2] / "JarvisMobile/MobilePeopleMap.swift").read_text()
layout = source[source.index("private struct MobileContactLayout"):source.index("private struct MobilePeopleMap")]
checks = r"""
var n = 0
var points = 0
let samples = [1,2,3,4,5,6,7,8,9,10,11,13,17,19,21,30,50,90,100]
for count in samples {
 for width:CGFloat in [250,282,300,324,360,368,396,500,624] {
  for scale:CGFloat in [0.8,0.9,1,1.05,1.15] {
   for style in 0...2 {
    let scores:[Double?] = (0..<count).map{ i in
        if style == 0 { return nil }
        if style == 1 { return 1.0 }
        return Double(count-i)/Double(count)
    }
    let layout = MobileContactLayout(side:width,scores:scores,scale:scale)
    let d = layout.diameter
    precondition(d >= 44 && layout.positions.count == count)
    var previous: CGFloat = 0
    for i in layout.positions.indices {
     let p = layout.positions[i]
     let r = hypot(layout.center.x - p.x,layout.center.y - p.y)
     precondition(r >= 44 + d/2 && r + 0.001 >= previous)
     previous = r
     precondition(min(p.x,p.y,layout.extent-p.x,layout.extent-p.y) >= d/2)
     for j in 0..<i {
      let q=layout.positions[j]
      precondition(hypot(p.x-q.x,p.y-q.y) > d)
     }
     points += 1
    }
    n += 1
   }
  }
 }
}
print("PASS layouts=\(n) points=\(points) hit-target bounds hub-clearance ranking collision")
"""

with tempfile.TemporaryDirectory(prefix="jarvis-people-layout-") as folder:
    path = Path(folder) / "LayoutCheck.swift"
    path.write_text("import Foundation\n" + layout + checks)
    subprocess.run(["xcrun", "swift", str(path)], check=True)
