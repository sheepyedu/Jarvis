import AppKit
import SwiftUI

@main struct FeatureChecks {
    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "JarvisIsolated-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = JarvisStore(dataFolder: root)
        let store = MemoryStore(folder: root)
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let domain = "test.jarvis." + UUID().uuidString
        let prefs = UserDefaults(suiteName: domain)!
        defer { prefs.removePersistentDomain(forName: domain) }
        let hub = ConnectorHub(defaults: prefs, root: root)
        var browser = ConnectorInfo.catalog.first { $0.id == "browser" }!
        browser.connected = true
        browser.scheduled = true
        browser.timing.minutes = 37
        precondition(hub.setTiming("browser", browser.timing))
        precondition(hub.setTiming("messages", ConnectorTiming(minutes: 0)))
        precondition(hub.setTiming("claude", ConnectorTiming(enabled: false)))
        precondition(hub.setTiming("orca", ConnectorTiming(minutes: 0)))
        precondition(hub.setTiming("antigravity", ConnectorTiming(minutes: 0)))
        let clock = Date(timeIntervalSince1970: 2_000_000_000)
        let attempts = ["browser": 1_999_997_781]
        try JSONEncoder().encode(attempts).write(to: root.appendingPathComponent("jarvis/attempts-v1.json"))
        precondition(!ConnectorTiming.anyDue(["messages", "browser", "local_agents"], root: root, at: clock))
        precondition(ConnectorTiming.anyDue(["browser"], root: root, at: clock.addingTimeInterval(1)))
        precondition(ConnectorTiming.anyDue(["github"], root: root, at: clock))
        print("PASS clock boundaries, individual members, manual and disabled")
        func render<V: View>(_ name: String, _ content: V, _ w: CGFloat, _ h: CGFloat) async throws {
            let view = NSHostingView(
                rootView: content.environmentObject(state).environmentObject(store).frame(width: w, height: h)
                    .background(Color(nsColor: .windowBackgroundColor)))
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: w, height: h), styleMask: .borderless, backing: .buffered,
                defer: false)
            win.contentView = view
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: .darkAqua)
            try await Task.sleep(for: .milliseconds(320))
            view.layoutSubtreeIfNeeded()
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            win.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: image)
            }
            try image.representation(using: .png, properties: [:])!.write(
                to: output.appendingPathComponent(name + ".png"))
            print("PASS", name, view.bounds)
        }
        try await render("timing", TimingControl(hub: hub, item: browser).padding(18), 510, 108)
        var x = ConnectorInfo.catalog.first { $0.id == "x" }!
        x.connected = true
        x.timing.minutes = 20
        try await render("timing-x", TimingControl(hub: hub, item: x).padding(18), 615, 128)
        for (raw, expected) in [("林清然｜技术合作伙伴", "林清然"),("孟南 | 同学", "孟南"),
            ("张锦涵（同事）｜协作方","张锦涵"),("Ana María López — Partner", "Ana María López"),
            ("Mary-Jane Smith", "Mary-Jane Smith"),("林", "林"),("阿卜杜拉·阿里", "阿卜杜拉·阿里")] {
            let person=MemoryRecord(title:raw,body:"",category:.people)
            precondition(person.personName==expected && person.title==raw && person.contactLabel==raw)
            precondition(PersonNameLabel.lines(person.personName).joined().filter{!$0.isWhitespace}==expected.filter{!$0.isWhitespace})
        }
        var friend = MemoryRecord(title: "林晴", body: "", category: .people, state: 2, contactKey: "demo", heatOverride: 95)
        precondition(store.save(friend))
        var family = MemoryRecord(title: "亲人示例", body: "", category: .people)
        family.peopleGroup = .family
        precondition(store.save(family))
        precondition(store.matchesSavedLibrary())
        let names = """
            苏遥 陆宁 韩舟 李想 唐果 丁一 夏荷 路阳 齐悦 周青
            高原 何川 孟辰 吴越 小乔 许星 苏林 乐乐 方圆 林森
            金羽 杨晨 顾安 罗夏 叶秋 陆风 白芷 沐晨 陈露 宋禾
            张未 知夏 江澈 沈楠
            """.split(whereSeparator: { $0.isWhitespace })
        let second = MemoryRecord(title: "亲人示例 2", body: "", category: .people, peopleGroup: .family)
        precondition(store.save(second))
        let annotated=["林清然｜技术合作伙伴","孟南 | 同学","欧阳青云（研究组）","Ana María López — Partner","Mary-Jane Smith","阿卜杜拉·阿里","陈小雨｜设计师"]
        for (i, name) in names.enumerated() {
            let sample = MemoryRecord(
                title: annotated.indices.contains(i) ? annotated[i] : String(name), body: "", category: .people, state: i % 5, heatOverride: 90 - 2 * i)
            precondition(store.save(sample))
            if i == 6 {
                try await render("friends", PeopleView(standaloneSearch: .constant("")).padding(16), 740, 490)
            }
        }
        let people = store.records.filter { $0.category == .people }
        precondition(people.filter { $0.circle == .friends }.count == 35)
        precondition(people.filter { $0.circle == .family }.count == 2)
        try await render("friends-many", PeopleView(standaloneSearch: .constant("")).padding(16), 970, 670)
        try await render("friends-search", PeopleView(query: "林晴", standaloneSearch: .constant("林晴")).padding(16), 560, 405)
        friend.title = "新名字"
        precondition(store.save(friend))
        let updated = MemoryStore(folder: root).records.first { $0.id == friend.id }!
        precondition(updated.contactLabel == "林晴" && updated.circle == .friends && updated.state == 2)
        print("PASS renamed, ID and contact label preserved")
        guard var changed = store.records.first(where: {$0.id == updated.id}) else { preconditionFailure() }
        changed.title += " · revised"
        precondition(store.save(changed))
        precondition(!store.removePerson(updated))
        let saved = store.records.first(where: {$0.id == updated.id})!
        precondition(store.removePerson(saved))
        precondition(!store.allRecords.contains { $0.id == saved.id || $0.links.contains(saved.id) })
        print("PASS person removal and stale confirmation rejected")
    }
}
