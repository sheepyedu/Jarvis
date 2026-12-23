// Previous approved archive keeps its own guide offsets and local consent digest.
enum PreviousWeChatPackageIndex {
    static let sha256 = "c240d160dddb87da94ff16cf5d233ee9a3393a20204b14a04e170f02970ee581"
    static let guides = [
        "zh-Hans-human.md": 1772..<3689,
        "zh-Hans-agent.md": 3735..<4619,
        "en-human.md": 4660..<6221,
        "en-agent.md": 6262..<7081,
    ]
}

// Keep the explicitly approved 0.994 archive and its own guide ranges.
enum Released994WeChatPackageIndex {
    static let sha256 = "9a25f2eb62ca686909641de24347757e3c558cf3d33983272ea7b492edfc936d"
    static let guides = [
        "zh-Hans-human.md": 1772..<4120,
        "zh-Hans-agent.md": 4166..<5050,
        "en-human.md": 5091..<7095,
        "en-agent.md": 7136..<7955,
    ]
}

// The first expanded guide pack also shipped with the same manifest version.
// Its offsets refer only to this specific, previously approved ZIP.
enum GuidePack62658610Index {
    static let sha256 = "62658610202eb16939c68d37416fd27b7c46b0678adae9db03e23a57899f7601"
    static let guides = [
        "zh-Hans-human.md": 1772..<5108,
        "zh-Hans-agent.md": 5154..<6038,
        "en-human.md": 6079..<9262,
        "en-agent.md": 9303..<10122,
    ]
}
