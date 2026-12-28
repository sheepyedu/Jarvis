import Foundation
import SwiftUI

/// Saved with a conversation. A grant is minted separately for each turn.
struct WorkMemoryScope: Codable, Hashable, Sendable {
    enum Mode: String, CaseIterable, Codable, Sendable {
        case work, combined, selected, off
        func title(_ en: Bool) -> String {
            switch self {
            case .work: return en ? "Work" : "工作"
            case .combined: return en ? "Work & life" : "工作与生活"
            case .selected: return en ? "Selected connectors" : "指定连接器"
            case .off: return en ? "Off" : "不使用记忆"
            }
        }
        var symbol: String {
            switch self {
            case .work: "briefcase"
            case .combined: "rectangle.stack.person.crop"
            case .selected: "switch.2"
            case .off: "eye.slash"
            }
        }
    }
    var mode: Mode = .work
    var sources: Set<String> = []
    static let standard = Self()
    var signature: String { ([mode.rawValue] + sources.sorted()).joined(separator: ",") }
    func contains(_ other: Self) -> Bool {
        if other.mode == .off { return true }
        if mode == .combined && other.mode == .work { return true }
        return other.mode == mode && other.sources.isSubset(of: sources)
    }
    init(mode: Mode = .work, sources: Set<String> = []) {
        self.mode = mode
        self.sources = mode == .selected ? sources : []
    }
    init?(arguments: [String: Any], enabled: Set<String>) {
        guard let mode = Mode(rawValue: arguments["memory_scope"] as? String ?? "work") else { return nil }
        let ids = arguments["memory_sources"] as? [String] ?? []
        guard arguments["memory_sources"] == nil || arguments["memory_sources"] is [String],
            Set(ids).isSubset(of: enabled), Set(ids).count == ids.count,
            mode == .selected ? !ids.isEmpty : arguments["memory_sources"] == nil
        else { return nil }
        self.init(mode: mode, sources: Set(ids))
    }

    var packet: [String: Any] {
        var out: [String: Any] = ["memory_scope": mode.rawValue]
        if mode == .selected { out["memory_sources"] = sources.sorted() }
        return out
    }

    func bounded(by limit: Self) -> Self {
        if limit.contains(self) { return self }
        if contains(limit) { return limit }
        if mode == .selected && limit.mode == .selected {
            let common = sources.intersection(limit.sources)
            if !common.isEmpty { return .init(mode: .selected, sources: common) }
        }
        return .init(mode: .off)
    }

    func permits(_ record: MemoryRecord, enabled: Set<String>) -> Bool {
        guard !record.isFrozen, !record.isPrivate, mode != .off else { return false }
        let references = record.evidenceTrail ?? []
        let ids = Set(
            references.compactMap { raw -> String? in
                let parts = raw.split(separator: "#")
                guard parts.count == 2, parts[1].count == 24, parts[1].allSatisfy(\.isHexDigit) else { return nil }
                return ProfileMigration.sourceID(String(parts[0]))
            })
        guard ids.isSubset(of: enabled.union(["oddot"])) else { return false }
        switch mode {
        case .work:
            return record.memoryDomain != "mixed" && record.memoryDomain != "life" && record.taskDomain != "life"
                && record.category != .life && (record.memoryDomain == "work" || record.taskDomain == "work")
        case .combined: return true
        case .selected:
            // Free-form source labels are not authority. Only original connector rows
            // are returned in this mode, never cross-source conclusions.
            return false
        case .off: return false
        }
    }
}

@MainActor final class WorkMemoryGrant {
    static var enabled: Set<String> {
        Set(ConnectorHub.shared.items.filter(\.dreamEnabled).map(\.id))
    }
    weak var app: OddotStore?
    let scope: WorkMemoryScope
    let issuedSources: Set<String>
    private let selection: [String: WorkSourceScope]
    let sourceKey: String
    private func validSelection(_ app: OddotStore) -> Bool {
        let active = Self.enabled
        let selected = scope.mode == .selected ? scope.sources.intersection(active) : active
        return issuedSources == selected
            && selection == WorkSourceScope.snapshot(selected, root: app.home.deletingLastPathComponent())
    }
    let owner: UUID
    let turn: UUID
    let expiry = ContinuousClock.now + .seconds(86400)
    init(_ app: OddotStore, scope: WorkMemoryScope, owner: UUID, turn: UUID) {
        self.app = app
        self.scope = scope
        self.owner = owner
        self.turn = turn
        let allowed = scope.mode == .off ? Set<String>() : Self.enabled
        issuedSources = scope.mode == .selected ? scope.sources.intersection(allowed) : allowed
        selection = WorkSourceScope.snapshot(issuedSources, root: app.home.deletingLastPathComponent())
        let settings = selection.map { $0.key + "=" + $0.value.signature }.sorted()
        sourceKey = WorkLaunch.digest(
            [scope.signature, WorkLaunch.profileID(app.home), app.homeAccess.rawValue] + settings)
    }
    func search(
        _ target: String, _ query: String, _ offset: String,
        owner: UUID, turn: UUID
    ) async -> String {
        let denied = "Memory access unavailable in this grant"
        guard let app, app.homeAccess != .selected, !app.storageProblem, owner == self.owner, turn == self.turn,
            expiry > .now, scope.mode != .off, query.utf8.count <= 512,
            let skip = Int(offset.isEmpty ? "0" : offset), (0...100000).contains(skip)
        else { return denied }
        guard validSelection(app) else { return denied }
        let allowed = issuedSources.intersection(Set(selection.keys))
        let result: [String: Any]
        if scope.mode == .selected {
            let candidates = scope.sources.intersection(allowed)
            if target.isEmpty { return "Allowed sources: " + candidates.sorted().joined(separator: ", ") }
            guard candidates.contains(target), app.homeAccess == .full, !query.isEmpty else { return denied }
            let root = app.home.deletingLastPathComponent()
            let text = await Task.detached {
                let tool = MemoryTools(root: root, includePrivate: target == "wechat", sources: [target])
                let data = tool.invoke([
                    "name": "database_search",
                    "arguments": [
                        "source": target, "query": query, "offset": skip, "limit": 6,
                    ] as [String: Any],
                ])
                return Self.encode(data)
            }.value
            guard validSelection(app), expiry > .now, app.homeAccess == .full, !app.storageProblem, !Task.isCancelled
            else { return denied }
            return text
        }
        guard let store = app.assistantLibrary, !store.error else { return denied }
        var rows = [[String: Any]]()
        func add(_ kind: String, _ title: String, _ body: String) {
            guard target.isEmpty || target == kind,
                query.isEmpty || title.localizedCaseInsensitiveContains(query)
                    || body.localizedCaseInsensitiveContains(query)
            else { return }
            rows.append(["category": kind, "title": String(title.prefix(200)), "text": String(body.prefix(2800))])
        }
        for record in store.records where scope.permits(record, enabled: allowed) {
            add(
                record.category.rawValue, record.title,
                record.readingBody + "\n"
                    + record.fields.keys.sorted().compactMap { record.fields[$0] }.joined(separator: "\n"))
        }
        for todo in app.desk.todos
        where todo.privateTaskID == nil && (scope.mode == .combined || todo.taskDomain == "work") {
            add("todos", todo.text, todo.finished == nil ? "open" : "completed")
        }
        result = [
            "items": Array(rows.dropFirst(skip).prefix(6)),
            "next_offset": skip + 6 < rows.count ? String(skip + 6) : "",
        ]
        return Self.encode(result)
    }
    nonisolated static func encode(_ result: [String: Any]) -> String {
        guard let bytes = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
            bytes.count < 88000
        else { return "Narrow the query" }
        return String(decoding: bytes, as: UTF8.self)
    }
}

struct WorkMemoryMenu: View {
    @ObservedObject var work: WorkSession
    @ObservedObject private var hub = ConnectorHub.shared
    let en: Bool
    let compact: Bool
    @State private var details = false
    @State private var choices = [String: WorkSourceScope]()
    var body: some View {
        let scope = work.memoryScope
        Menu {
            ForEach(WorkMemoryScope.Mode.allCases, id: \.self) { mode in
                if mode == .selected {
                    Menu {
                        let enabled = hub.items.filter(\.dreamEnabled)
                        if enabled.isEmpty { Text(en ? "No authorized connectors" : "暂无已授权连接器") }
                        ForEach(enabled) { source in
                            Toggle(
                                choices[source.id]?.menuTitle(source, en: en)
                                    ?? (source.title(en) + " · " + source.scope(en)),
                                isOn: Binding(
                                    get: { scope.sources.contains(source.id) },
                                    set: { checked in
                                        var next = scope.sources
                                        if checked { next.insert(source.id) } else { next.remove(source.id) }
                                        work.changeMemory(.init(mode: next.isEmpty ? .off : .selected, sources: next))
                                    }))
                        }
                        Divider()
                        Text(en ? "Uses each connector’s configured scope" : "仅读取连接器设置中已选范围")
                    } label: {
                        Label(mode.title(en), systemImage: scope.mode == mode ? "checkmark" : mode.symbol)
                    }
                } else {
                    Button {
                        work.changeMemory(.init(mode: mode))
                    } label: {
                        Label(mode.title(en), systemImage: scope.mode == mode ? "checkmark" : mode.symbol)
                    }
                }
            }
            Divider()
            Button { details=true } label: {
                Label(en ? "How work memory works" : "工作记忆说明",systemImage:"info.circle")
            }.accessibilityIdentifier("work.memory.details")
            Text(en ? "Read only · this conversation" : "仅当前会话 · 只读")
            Text(en ? "Changing scope clears model context" : "切换范围后不再回填原对话")
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "brain")
                if !compact {
                    Text(
                        (en ? "Memory · " : "记忆 · ")
                            + (scope.mode == .selected
                                ? (en ? "Sources " : "来源 ") + String(scope.sources.count) : scope.mode.title(en))
                    )
                    .lineLimit(1)
                }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }.foregroundStyle(scope.mode == .off ? Color.secondary : Color.accentColor)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .task(
            id: hub.items.filter(\.dreamEnabled).map(\.id).sorted().joined(separator: ",")
                + String(hub.lastRefresh?.timeIntervalSince1970 ?? 0)
        ) {
            let sources = Set(hub.items.filter(\.dreamEnabled).map(\.id))
            let root = work.memoryApp?.home.deletingLastPathComponent() ?? ConnectorBridge.home
            let reads = await Task.detached(priority: .utility) { WorkSourceScope.snapshot(sources, root: root) }
                .value
            if !Task.isCancelled { choices = reads }
        }
        .disabled(work.active || work.sending || work.handling != nil || !work.inbox.isEmpty)
        .help((en ? "Memory access · " : "记忆权限 · ") + scope.mode.title(en))
        .accessibilityLabel((en ? "Memory access · " : "记忆权限 · ") + scope.mode.title(en))
         .popover(isPresented:$details) { WorkMemoryHelp(scope:scope,en:en) }
    }
}

struct WorkMemoryHelp: View {
    let scope: WorkMemoryScope
    let en: Bool
    private func explanation(_ mode: WorkMemoryScope.Mode) -> String {
        switch mode {
        case .work: return en ? "Only memories and to-dos marked as work. Personal, mixed and unclassified memories stay out." :
            "只读明确标为工作的记忆和待办。生活、混合及未分类的记忆不会提供。"
        case .combined: return en ? "Includes work, personal and mixed memories and to-dos. Private and frozen memories stay out." :
            "可查看工作、生活和混合记忆及待办，仍排除私密与冷冻记忆。"
        case .selected: return en ? "Search original records within the selected sources and their authorized scope. No cross-source summaries." :
            "仅检索勾选来源授权范围内的原始记录，不提供跨来源总结。"
        case .off: return en ? "No Oddot memory tools. Messages and files you send remain available." :
            "不提供奇异点记忆工具。你主动发送的消息和文件仍可见。"
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(en ? "Memory access" : "记忆权限").font(.headline)
            Text(en ? "Dreaming classifies memories by topic. You can change a task’s category in Memory." :
                    "Dreaming 根据内容标记记忆归属。任务的工作或生活分类可以在记忆中调整。")
              .font(.callout).foregroundStyle(.secondary)
            ForEach(WorkMemoryScope.Mode.allCases,id:\.self) { choice in
                HStack(alignment:.top,spacing:10) {
                    Image(systemName:choice.symbol).frame(width:20).foregroundStyle(choice == scope.mode ? Color.accentColor : .secondary)
                    VStack(alignment:.leading,spacing:3) {
                        HStack { Text(choice.title(en)).fontWeight(.medium)
                            if choice == scope.mode {Image(systemName:"checkmark").foregroundStyle(Color.accentColor)}
                        }
                        Text(explanation(choice)).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            Text(en ? "Read only for this chat. Switching scopes stops reusing earlier context. File and terminal access are controlled separately." :
                "仅当前会话只读。切换范围后不再回填旧上下文。文件和终端权限由访问设置单独控制。")
                .font(.caption).foregroundStyle(.secondary)
        }.fixedSize(horizontal:false,vertical:true).padding(18).frame(width:345,alignment:.leading)
    }
}
