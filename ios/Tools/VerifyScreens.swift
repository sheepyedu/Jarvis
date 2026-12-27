#!/usr/bin/env swift
import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Decode the original Retina frames, check the scene area, and build compact review sheets.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let partial = CommandLine.arguments.contains("--partial")
let lines = try String(contentsOf: output.appendingPathComponent("captures.tsv"), encoding: .utf8)
    .split(separator: "\n").dropFirst().map { $0.split(separator: "\t").map(String.init) }
let rgb = CGColorSpaceCreateDeviceRGB()
let textFont = CTFontCreateWithName("Menlo" as CFString, 13, nil)
let rowHeight = 583
let columnWidth = 264
let canvas = CGContext(
    data: nil, width: columnWidth * 5, height: rowHeight * 2, bitsPerComponent: 8,
    bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
canvas.interpolationQuality = .high
var manifest = [[String: Any]]()
var identifiers = Set<String>()
var fingerprints = Set<Data>()
var issues = [String]()

for (index, fields) in lines.enumerated() {
    guard fields.count == 6 else { fatalError("Incomplete capture row") }
    let file = fields[0]
    let bytes = try Data(contentsOf: output.appendingPathComponent(file))
    guard bytes.count > 40000, bytes.prefix(8) == Data([137, 80, 78, 71, 13, 10, 26, 10]),
        let source = CGImageSourceCreateWithData(bytes as CFData, nil),
        CGImageSourceGetStatus(source) == .statusComplete,
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
        image.width >= 1080, image.height >= 2300, image.height > image.width
    else {
        fatalError("Invalid Retina PNG: " + file)
    }
    let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    // Ignore status bar, system gestures and window corners when testing a blank launch screen.
    var pixels = [UInt8](repeating: 0, count: 96 * 160)
    pixels.withUnsafeMutableBytes { p in
        let context = CGContext(
            data: p.baseAddress, width: 96, height: 160, bitsPerComponent: 8, bytesPerRow: 96,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: -2, y: -15, width: 100, height: 190))
    }
    let brightness = pixels.reduce(0.0) { $0 + Double($1) } / Double(pixels.count)
    let deviation = sqrt(pixels.reduce(0.0) { $0 + pow(Double($1) - brightness, 2) } / Double(pixels.count))
    if deviation < 7 { issues.append("Low contrast or blank: " + file) }
    if fields[2] == "dark" ? brightness > 170 : brightness < 88 { issues.append("Check color scheme: " + file) }
    if !fingerprints.insert(Data(SHA256.hash(data: Data(pixels)))).inserted {
        issues.append("Duplicate scene: " + file)
    }
    precondition(identifiers.insert(file).inserted)
    manifest.append([
        "file": file, "route": fields[1], "scheme": fields[2], "locale": fields[3], "pid": fields[4],
        "udid": fields[5], "width": image.width, "height": image.height, "bytes": bytes.count,
        "sha256": hash, "contrast": Int(deviation),
    ])
    if index % 10 == 0 {
        canvas.setFillColor(gray: 0.86, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: columnWidth * 5, height: rowHeight * 2))
    }
    let x = (index % 5) * columnWidth + 8
    let y = (1 - (index % 10) / 5) * rowHeight
    canvas.draw(image, in: CGRect(x: x, y: y + 35, width: 248, height: 539))
    let label = "\(index+1) \(fields[1]) \(fields[2].prefix(1)) \(fields[3])"
    canvas.textPosition = CGPoint(x: x, y: y + 12)
    let string = NSAttributedString(string: label, attributes: [.init(kCTFontAttributeName as String): textFont])
    CTLineDraw(CTLineCreateWithAttributedString(string), canvas)
    if index % 10 == 9 || index == lines.count - 1 {
        let url = output.appendingPathComponent(String(format: "review-%02d.jpg", index / 10 + 1))
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(
            dest, canvas.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.93] as CFDictionary)
        precondition(CGImageDestinationFinalize(dest))
    }
}
if !partial {
    guard lines.count >= 44 else { fatalError("Missing scenes") }
    let routes = Set(lines.filter { $0[3] == "zh" }.map { $0[1] })
    guard routes.count >= 22,
        routes.allSatisfy({ identifiers.contains($0 + "-light-zh.png") && identifiers.contains($0 + "-dark-zh.png") })
    else { fatalError("Missing light/dark coverage") }
    try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        .write(to: output.appendingPathComponent("manifest.json"), options: .atomic)
}
print("\(lines.count) Retina PNGs decoded, \(issues.count) audit flags.")
for issue in issues { print(issue) }
if !partial && !issues.isEmpty { exit(1) }
