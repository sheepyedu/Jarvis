import Foundation
import Vision
import CoreGraphics
import ImageIO
import CryptoKit
import UniformTypeIdentifiers

// All image processing stays on device. Drop the status and home bars before hashing.
let raw = URL(fileURLWithPath: CommandLine.arguments[1])
let out = URL(fileURLWithPath: CommandLine.arguments[2])
let count = Int(CommandLine.arguments[3])!
let space = CGColorSpaceCreateDeviceRGB()
let gray = CGColorSpaceCreateDeviceGray()
let manager = FileManager.default
let formatter = JSONSerialization.WritingOptions.sortedKeys
let latin = ["en-US"]
let chinese = ["zh-Hans", "en-US"]
func process(_ key: String) throws {
    let info = raw.appendingPathComponent(key + ".json")
    let record = try JSONSerialization.jsonObject(with: Data(contentsOf: info)) as! [String: Any]
    let url = raw.appendingPathComponent(key + ".png")
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src,0,nil)
    else { throw CocoaError(.fileReadCorruptFile) }
    let w = image.width, h = image.height
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = record["locale"] as? String == "zh" ? chinese : latin
    request.usesLanguageCorrection = false
    request.minimumTextHeight = 0.008
    try VNImageRequestHandler(cgImage:image, options:[:]).perform([request])
    let regions: [[String:Any]] = (request.results ?? []).compactMap { item in
        let r = item.boundingBox
        guard r.midY < 0.934, r.midY > 0.024, let top = item.topCandidates(1).first else { return nil }
        return ["text": top.string, "confidence": Double(top.confidence),
                "box": [r.minX, 1-r.maxY, r.maxX, 1-r.minY].map { Int(($0 * 1000).rounded()) }]
    }
    let frame = image.cropping(to: CGRect(x: 0, y: Int(Double(h)*0.075), width:w, height:Int(Double(h)*0.891)))!
    var pixels = [UInt8](repeating:0,count:96*184)
    pixels.withUnsafeMutableBytes { storage in
        let c = CGContext(data: storage.baseAddress,width:96,height:184,bitsPerComponent:8,bytesPerRow:96,
                          space:gray,bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        c.interpolationQuality = .high
        c.draw(frame,in:CGRect(x:0,y:0,width:96,height:184))
    }
    let fingerprint = SHA256.hash(data:Data(pixels)).map { String(format:"%02x",$0) }.joined()
    let mean = pixels.reduce(0.0) { $0 + Double($1) } / Double(pixels.count)
    let dev = sqrt(pixels.reduce(0.0) { $0 + pow(Double($1)-mean,2) } / Double(pixels.count))
    // A sheet can have a dark frame yet contain a white editor or a stray light list section.
    // Probe 50 × 19 pt blocks across the status-free content and five full-width bands.
    var brightBlocks = 0
    var brightest = 0
    for y in stride(from: 0, through: 180, by: 2) {
        for x in stride(from: 0, through: 84, by: 3) {
            var sum = 0
            for dy in 0..<4 {
                for dx in 0..<12 { sum += Int(pixels[(y+dy)*96+x+dx]) }
            }
            brightest = max(brightest, sum/48)
            if sum/48 > 195 { brightBlocks += 1 }
        }
    }
    let bands = (0..<5).map { i -> Int in
        let begin = i*184/5*96
        let end = (i+1)*184/5*96
        return pixels[begin..<end].reduce(0) { $0 + Int($1) } / (end-begin)
    }
    let lights = pixels.filter { $0 > 195 }.count
    let thumb = CGContext(data:nil,width:402,height:874,bitsPerComponent:8,bytesPerRow:0,space:space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    thumb.interpolationQuality = .high
    thumb.draw(image,in:CGRect(x:0,y:0,width:402,height:874))
    let jpg = out.appendingPathComponent(key + ".jpg")
    let dest = CGImageDestinationCreateWithURL(jpg as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
    CGImageDestinationAddImage(dest, thumb.makeImage()!,[kCGImageDestinationLossyCompressionQuality:0.82] as CFDictionary)
    precondition(CGImageDestinationFinalize(dest))
    let meta: [String:Any] = ["width":w,"height":h,"mean":Int(mean),"deviation":Int(dev),
        "content_sha256":fingerprint,"regions":regions, "brightBlocks":brightBlocks,
        "brightestBlock":brightest,"lightPermille":1000*lights/pixels.count,"bandMeans":bands]
    try Data(pixels).write(to: raw.appendingPathComponent(key+".gray"),options:.atomic)
    try JSONSerialization.data(withJSONObject:meta,options:formatter).write(to:raw.appendingPathComponent(key+".ocr"), options:.atomic)
    print(key,regions.count, Int(mean), Int(dev))
    fflush(stdout)
}

for i in 1...count {
    let key = String(format:"IPH-%03d", i)
    let input = raw.appendingPathComponent(key+".json")
    let result = raw.appendingPathComponent(key+".ocr")
    for _ in 0..<900 {
        if manager.fileExists(atPath:input.path) { break }
        Thread.sleep(forTimeInterval:0.1)
    }
    guard manager.fileExists(atPath:input.path) else { break }
    if let existing = try? result.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
       let source = try? input.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
       existing > source { continue }
    try autoreleasepool { try process(key) }
}
