import SwiftUI

/// Human-only artifacts alongside the test receipt. The scheduler never ingests these files.
enum DreamArchive: String, CaseIterable, Identifiable {
    case review = "review.json"
    case report = "audit.md"
    var id: String { rawValue }
    func title(_ en: Bool) -> String {
        switch self {
        case .review: return en ? "Original review" : "回放时的复盘"
        case .report: return en ? "Audit report" : "审计报告"
        }
    }
    func file(_ home: URL, day: Date) -> URL {
        DreamShowcase.file(home).deletingLastPathComponent()
            .appendingPathComponent("replay-" + DreamHistory.stamp(day) + "-" + rawValue)
    }
    func read(_ home: URL, day: Date) throws -> String {
        let data = try LocalConnector.read(file(home, day: day), max: 524288)
        switch self {
        case .review: return try JSONDecoder().decode(BriefingPage.self, from: data).body
        case .report:
            guard let body = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
            return body
        }
    }
}

struct DreamArchiveButtons: View {
    let test: DreamShowcase
    @EnvironmentObject private var app: JarvisStore
    @State private var selected: DreamArchive?
    var body: some View {
        ForEach(DreamArchive.allCases) { doc in
            if FileManager.default.fileExists(atPath: doc.file(app.home, day: test.day).path) {
                Button(doc.title(app.english)) { selected = doc }
            }
        }.deskSheet(item: $selected) { doc in
            DreamArchiveReader(doc: doc, day: test.day, home: app.home, english: app.english)
        }
    }
}

struct DreamArchiveReader: View {
    let doc: DreamArchive
    let day: Date
    let home: URL
    let english: Bool
    @Environment(\.deskDismiss) private var dismiss
    @State private var document: String?
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(deskIcon: doc == .report ? "checkmark.seal" : "doc.text")
                    .font(.title2).foregroundStyle(.indigo).frame(height: ToolGlyph.side)
                VStack(alignment: .leading, spacing: 3) {
                    Text(doc.title(english)).deskFont(.title3.weight(.semibold)).frame(minHeight: ToolGlyph.side)
                    Text(DreamHistory.stamp(day) + (english ? "  ·  Saved snapshot" : "  ·  历史快照"))
                        .deskFont(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                DeskPanelClose(english ? "Close" : "关闭", shortcut: .defaultAction) { dismiss() }
            }.padding(DeskSurfaceStyle.titledInsets())
            Divider()
            DeskScrollView {
                if let document {
                    WorkReply(source: document, english: english).equatable().padding(DeskSurfaceStyle.contentInset)
                } else {
                    ProgressView().padding()
                }
            }
        }
        .sheetBounds(width: 680, height: 510)
        .task {
            document = (try? doc.read(home, day: day)) ?? (english ? "This snapshot is unavailable." : "无法读取此快照。")
        }
    }
}
