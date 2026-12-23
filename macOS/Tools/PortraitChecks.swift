import ImageIO
import SwiftUI

@MainActor
func checkPortraits(at test: URL) throws {
    let directory = test.appendingPathComponent("portrait-fixtures")
    let library = MemoryStore(folder: directory)
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let fixture = directory.appendingPathComponent("fictional.png")
    let rendered = ImageRenderer(content: SamplePortrait(index: 6).frame(width: 320, height: 410))
    let picture = rendered.cgImage!
    let png = CGImageDestinationCreateWithURL(fixture as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(
        png, picture,
        [kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "OMIT_SAMPLE_METADATA"]] as CFDictionary)
    precondition(CGImageDestinationFinalize(png))
    let jpeg = try PortraitPhoto.thumbnail(fixture)
    let stored = PortraitPhoto.image(jpeg)!
    precondition(stored.size.width == 192 && stored.size.height == 192 && jpeg.count < 65536)
    precondition(jpeg.range(of: Data("OMIT_SAMPLE_METADATA".utf8)) == nil)
    var record = MemoryRecord(title: "Example", body: "Notes", category: .people)
    precondition(!record.hasPortrait)
    record.photo = jpeg
    precondition(record.hasPortrait && library.save(record))
    let restored = MemoryStore(folder: directory)
    precondition(restored.records.count == 1 && restored.records.first?.photo == jpeg)
    let prompt = PeopleSummaryInput(id: record.id, selected: [], library: restored.records, english: false)!
    precondition(prompt.prompt?.contains(jpeg.base64EncodedString()) == false)
    precondition(JarvisStore.context(record).contains(jpeg.base64EncodedString()) == false)
    record.photo = nil
    precondition(restored.save(record))
    let cleared = MemoryStore(folder: directory)
    precondition(cleared.records.first?.hasPortrait == false && fm.fileExists(atPath: fixture.path))
    let bogus = directory.appendingPathComponent("bad.jpg")
    try Data("bad-file".utf8).write(to: bogus)
    precondition((try? PortraitPhoto.thumbnail(bogus)) == nil)
    for en in [true, false] {
        let faces = MemoryPreview.records(en).filter(\.hasPortrait)
        precondition(faces.count == 8 && Set(faces.compactMap(\.samplePortraitIndex)).count == 8)
    }
    print(
        "Portrait checks passed: 8 illustrations, local preview, opt-in photo save, restart, removal, input and prompt isolation"
    )
}
