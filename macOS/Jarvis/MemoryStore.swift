import Combine
import SwiftUI

enum MemoryCategory: String, Codable, CaseIterable, Identifiable {
    case people, projects, tasks, knowledge, life
    var id: String { rawValue }
    func name(_ english: Bool) -> String {
        switch self {
        case .people: return english ? "People" : "人物"
        case .projects: return english ? "Projects" : "项目"
        case .tasks: return english ? "Tasks" : "任务"
        case .knowledge: return english ? "Knowledge" : "知识"
        case .life: return english ? "Life" : "生活"
        }
    }
    var icon: String {
        switch self {
        case .people: return "person.2.fill"
        case .projects: return "folder.fill"
        case .tasks: return "checkmark.circle.fill"
        case .knowledge: return "book.closed.fill"
        case .life: return "leaf.fill"
        }
    }
    var color: Color {
        switch self {
        case .people: return Color(red: 0.56, green: 0.48, blue: 0.74)
        case .projects: return Color(red: 0.34, green: 0.58, blue: 0.71)
        case .tasks: return .orange
        case .knowledge: return .purple
        case .life: return .teal
        }
    }

    // UI strings are bilingual; only user-entered values are persisted.
    var prompts: [(String, String)] {
        switch self {
        case .people:
            return [
                ("关系与角色", "Relationship & role"), ("组织与其他身份", "Organization & aliases"),
                ("共同经历", "Shared experiences"), ("双方承诺", "Mutual commitments"),
            ]
        case .projects:
            return [
                ("目标与验收", "Goal & acceptance"), ("成员分工", "Ownership"), ("进度与里程碑", "Progress & milestones"),
                ("阻塞与下一步", "Blockers & next step"), ("文档与仓库", "Documents & repositories"),
            ]
        case .tasks:
            return [
                ("提出人", "Requested by"), ("负责人", "Owner"), ("交付给", "Deliver to"),
                ("截止与提醒", "Due & reminder"), ("依赖与等待", "Dependencies"), ("完成依据", "Evidence of completion"),
            ]
        case .knowledge:
            return [
                ("适用范围", "Scope"), ("证据与反例", "Evidence & counterexamples"), ("备选方案", "Alternatives"),
                ("取舍原因", "Rationale"), ("失效条件", "Invalidation"),
            ]
        case .life:
            return [
                ("活动与场景", "Activity & setting"), ("频率", "Frequency"), ("时间与地点", "Time & place"),
                ("习惯与变化", "Habits & changes"),
            ]
        }
    }

    var states: [(String, String)] {
        switch self {
        case .people:
            return [
                ("未分类", "Unsorted"), ("亲友", "Friends & family"), ("同事", "Colleague"), ("师生", "Academic"),
                ("合作者", "Collaborator"),
            ]
        case .projects:
            return [
                ("规划中", "Planned"), ("进行中", "In progress"), ("遇阻", "Blocked"), ("已完成", "Done"), ("已归档", "Archived"),
            ]
        case .tasks:
            return [
                ("待确认", "Unconfirmed"), ("待办", "To do"), ("进行中", "In progress"), ("等待", "Waiting"), ("完成", "Done"),
                ("取消", "Canceled"),
            ]
        case .knowledge:
            return [
                ("笔记", "Note"), ("事实", "Fact"), ("经验", "Experience"), ("偏好", "Preference"), ("观点", "Opinion"),
                ("决策", "Decision"), ("推断", "Inference"),
            ]
        case .life:
            return [
                ("个人记录", "Personal note"), ("计划", "Plan"), ("自述", "Reported"), ("观测", "Observed"), ("趋势", "Trend"),
            ]
        }
    }
}

enum PeopleGroup: String, Codable, CaseIterable, Identifiable {
    case friends, family
    var id: Self { self }
    func name(_ en: Bool) -> String {
        switch self {
        case .friends: return en ? "Friends" : "朋友"
        case .family: return en ? "Family" : "亲人"
        }
    }
}

enum ProjectType: String, Codable, CaseIterable, Sendable {
    case investment, unclassified

    func label(_ en: Bool) -> String {
        switch self {
        case .investment: return en ? "Investment" : "投资项目"
        case .unclassified: return en ? "Unclassified" : "未分类"
        }
    }
}

struct MemoryRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var body: String
    var category: MemoryCategory
    var updated = Date()
    var source = ""
    var isPrivate = false
    var state = 0
    var fields: [String: String] = [:]
    var links: [UUID] = []
    var pinned = false
    var occurred: Date? = nil
    var contactKey: String? = nil
    var interactions: Int? = nil
    // Optional for compatibility with records created before people groups.
    var peopleGroup: PeopleGroup? = nil
    // A display name is independent of the source connector's identity and UUID.
    var formerNames: [String]? = nil
    var contactLabel: String { formerNames?.first ?? title }
    var heatOverride: Int? = nil
    var photo: Data? = nil
    var samplePortraitIndex: Int? = nil
    // Older libraries are active and protected against background changes.
    var frozenAt: Date? = nil
    var dreamManaged: Bool? = nil
    var evidenceTrail: [String]? = nil
    var originNotes: [String]? = nil
    // nil is an unclassified legacy record. Sorting must not silently assign a domain.
    var importance: Int? = nil
    var taskDomain: String? = nil
    var projectType: ProjectType? = nil
    var projectTypeManual: Bool? = nil
    var resolvedProjectType: ProjectType { projectType ?? .unclassified }

    mutating func selectProjectType(_ type: ProjectType) {
        guard category == .projects else { return }
        projectType = type
        projectTypeManual = true
    }
    var deadline: Date? = nil
    var lastActivity: Date? = nil
    // A scope for this assertion, independent of the person's display group.
    var memoryDomain: String? = nil
    // Local-only task metadata for private reminders. The public desk must never mirror it.
    var privateReminder: JournalTodo? = nil
    var reminderArchivedInto: UUID? = nil
    var reviewedByAgent:Date?
    var finishProposal: TodoCompletionProposal?
    var rejectedFinish:String?

    var activityDate: Date {
        if dreamManaged != true { return max(updated, occurred ?? updated) }
        return max(lastActivity ?? occurred ?? updated, occurred ?? .distantPast)
    }
    func dormantProject(at date: Date, calendar: Calendar = .current) -> Bool {
        guard category == .projects, state < 3, !pinned,
            let cutoff = calendar.date(byAdding: .day, value: -45, to: date)
        else { return false }
        return activityDate <= cutoff
    }
    var isDormantProject: Bool { dormantProject(at: Date()) }

    var circle: PeopleGroup { peopleGroup ?? .friends }

    func stateName(_ en: Bool) -> String {
        let values = category.states
        let label = values.indices.contains(state) ? values[state] : values[0]
        return en ? label.1 : label.0
    }

    func searchText(_ en: Bool) -> String {
        ([title, body, source, category.name(en), stateName(en)] + (formerNames ?? []) + Array(fields.values)).joined(
            separator: " ")
    }
    var previewText: String {
        if !body.isEmpty { return readingBody }
        return category.prompts.indices.compactMap { fields[String($0)] }.joined(separator: " · ")
    }
}

extension MemoryRecord {
    func related(in list: [MemoryRecord]) -> [MemoryRecord] {
        list.filter { links.contains($0.id) || $0.links.contains(id) }
    }

    func formattedDate(_ en: Bool) -> String {
        (occurred ?? updated).formatted(
            Date.FormatStyle().month(.abbreviated).day().locale(Locale(identifier: en ? "en_US" : "zh_CN")))
    }
}

@MainActor
final class MemoryStore: ObservableObject {
    var onActivity: (([JarvisChange]) -> Void)?
    var editingThroughAssistant = false
    @Published private(set) var memoryIndex = FrozenMemoryIndex([])
    var records: [MemoryRecord] { memoryIndex.active }
    var allRecords: [MemoryRecord] { memoryIndex.allRecords }
    @Published var error = false
    private var canWrite = true
    private let file: URL
    init(folder: URL? = nil) {
        let dir =
            folder
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Jarvis/memory", isDirectory: true)
        file = dir.appendingPathComponent("library-v1.json")
        do {
            let data = try Data(contentsOf: file)
            let loaded = try JSONDecoder().decode([MemoryRecord].self, from: data)
            guard Set(loaded.map(\.id)).count == loaded.count else { throw CocoaError(.fileReadCorruptFile) }
            memoryIndex = FrozenMemoryIndex(loaded)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            // First launch. The preview never creates a file.
        } catch {
            canWrite = false
            self.error = true
        }
    }

    /// Refuse an assistant edit if another writer replaced the library since launch.
    /// This checks all records because persistence rewrites the whole document.
    func matchesSavedLibrary() -> Bool {
        guard canWrite else { return false }
        do {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            return try JSONDecoder().decode([MemoryRecord].self, from: data) == allRecords
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return allRecords.isEmpty
        } catch { return false }
    }

    func references(_ location: URL) -> Bool {
        file.resolvingSymlinksInPath().path == location.resolvingSymlinksInPath().path
    }

    /// DreamTransaction has already installed this validated snapshot. Publishing
    /// it must not overwrite a subsequent change or advance record timestamps.
    func adopt(_ entries: [MemoryRecord]) {
        memoryIndex = FrozenMemoryIndex(entries)
    }

    func commitConsolidation(_ rows: [MemoryRecord]) -> Bool {
        let ids = Set(rows.map(\.id))
        guard rows.allSatisfy({ !$0.links.contains($0.id) && Set($0.links).isSubset(of: ids) }) else { return false }
        return commit(rows)
    }

    @discardableResult
    private func commit(_ entries: [MemoryRecord]) -> Bool {
        let desktop = file.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("desktop")
        guard !DreamTransaction.hasPending(home: desktop), matchesSavedLibrary(),
            Set(entries.map(\.id)).count == entries.count
        else {
            error = true
            return false
        }
        do {
            let dir = file.deletingLastPathComponent()
            let fm = FileManager.default
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(entries)
            let temp = dir.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: temp) }
            guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]),
                try Data(contentsOf: temp) == data,
                rename(temp.path, file.path) == 0
            else { throw CocoaError(.fileWriteUnknown) }
            let prior = allRecords
            memoryIndex = FrozenMemoryIndex(entries)
            if let onActivity {
                onActivity(JarvisChange.memoryChanges(prior, entries, assistant: editingThroughAssistant))
            }
            error = false
            return true
        } catch {
            self.error = true
            return false
        }
    }

    @discardableResult
    func add(title: String, body: String, category: MemoryCategory = .knowledge, source: String = "Jarvis") -> Bool {
        save(MemoryRecord(title: title, body: body, category: category, source: source, isPrivate: false))
    }

    @discardableResult
    func save(_ record: MemoryRecord) -> Bool { save(record, assigning: .unchanged) }
    @discardableResult
    func save(_ record: MemoryRecord, assigning membership: TaskMembership) -> Bool {
        let old = allRecords.first { $0.id == record.id }
        // A draft opened before an automatic freeze must not restore the row.
        guard old?.isFrozen != true, !record.isFrozen else { return false }
        var item = record
        item.dreamManaged = nil
        if let old, old.state != item.state || old.title != item.title || old.body != item.body
            || old.taskDeadline != item.taskDeadline || old.fields != item.fields {
            item.finishProposal = nil
            item.reviewedByAgent = nil
            if item.isPrivate && item.category == .tasks, var reminder = item.privateReminder {
                reminder.resolveProposal(completed: false)
                if old.title != item.title || old.taskDeadline != item.taskDeadline {
                    reminder.plan = nil
                    reminder.text = item.title
                    reminder.due = item.taskDeadline
                }
                item.privateReminder = reminder
            }
        }
        item.links = memoryIndex.mergingVisibleLinks(record.links, previous: old?.links ?? [])
        return saveCompleteRecord(item, assigning: membership)
    }

    /// The assistant passes the full row only after checking the disk state,
    /// expectedRevision and whether the current writer may change this record.
    @discardableResult
    func saveCompleteRecord(_ record: MemoryRecord, assigning membership: TaskMembership = .unchanged) -> Bool {
        var item = record
        item.title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        item.body = item.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.title.isEmpty else { return false }
        item.updated = Date()
        item.samplePortraitIndex = nil
        if item.category != .people {
            item.photo = nil
            item.formerNames = nil
        } else if let old = allRecords.first(where: { $0.id == item.id && $0.category == .people }),
            old.title != item.title
        {
            var aliases = old.formerNames ?? []
            if !aliases.contains(old.title) { aliases.append(old.title) }
            item.formerNames = aliases
        }
        var others = allRecords.filter { $0.id != item.id }
        if item.category == .tasks && membership != .unchanged {
            // Ownership is an edge in the existing graph. Keep unrelated and frozen edges intact.
            let projects = Set(others.filter { $0.category == .projects && !$0.isFrozen }.map(\.id))
            item.links.removeAll(where: projects.contains)
            for i in others.indices where projects.contains(others[i].id) {
                others[i].links.removeAll { $0 == item.id }
            }
            if case .project(let id) = membership {
                guard projects.contains(id) else { return false }
                item.links.append(id)
            }
        }
        let valid = Set(others.map(\.id))
        item.links = item.links.filter { valid.contains($0) }
        return commit([item] + others)
    }

    @discardableResult
    func insertContacts(_ incoming: [MemoryRecord]) -> Bool {
        var known = Set(allRecords.compactMap(\.contactKey))
        var ids = Set(allRecords.map(\.id))
        let additions = incoming.compactMap { row -> MemoryRecord? in
            guard row.category == .people, !row.isFrozen, let key = row.contactKey,
                !known.contains(key), ids.insert(row.id).inserted
            else { return nil }
            known.insert(key)
            var contact = row
            contact.dreamManaged = nil
            return contact
        }
        return commit(additions + allRecords)
    }

    @discardableResult
    func removePerson(_ expected: MemoryRecord) -> Bool {
        guard expected.category == .people, records.contains(expected) else { return false }
        return remove(expected.id)
    }

    @discardableResult
    func remove(_ id: UUID) -> Bool {
        guard records.contains(where: { $0.id == id }) else { return false }
        let kept = allRecords.filter { $0.id != id }.map { old in
            var item = old
            item.links.removeAll { $0 == id }
            return item
        }
        return commit(kept)
    }

    // Retrieval candidates only. The host chooses what the user approves for a prompt.
    func matching(_ text: String, limit: Int = 6) -> [MemoryRecord] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty, limit > 0 else { return [] }
        var terms = Set(query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let chars = Array(query.prefix(700))
        for (a, b) in zip(chars, chars.dropFirst()) where !a.isASCII && !b.isASCII && a.isLetter && b.isLetter {
            terms.insert(String([a, b]))
        }
        var scores: [UUID: Int] = [:]
        let pool = records.filter { !$0.isPrivate }
        for row in pool {
            let title = row.title.lowercased()
            let haystack = row.searchText(false).lowercased()
            var rank = query.contains(title) || title.contains(query) ? 12 : 0
            for term in terms where term.count > 1 {
                if title.contains(term) { rank += 4 } else if haystack.contains(term) { rank += 1 }
            }
            if rank > 0 { scores[row.id] = rank }
        }
        let direct = Set(scores.keys)
        let linked = Set(pool.filter { direct.contains($0.id) }.flatMap(\.links))
        for row in pool
        where scores[row.id] == nil && (linked.contains(row.id) || !direct.isDisjoint(with: row.links)) {
            scores[row.id] = 1
        }
        return pool.filter { scores[$0.id] != nil }.sorted {
            let a = scores[$0.id, default: 0]
            let b = scores[$1.id, default: 0]
            return a == b ? $0.updated > $1.updated : a > b
        }.prefix(limit).map { $0 }
    }
}

enum MemoryPreview {
    static func records(_ english: Bool) -> [MemoryRecord] { english ? en : zh }
    private static let en = build(true)
    private static let zh = build(false)
    private static func build(_ en: Bool) -> [MemoryRecord] {
        func id(_ i: Int) -> UUID {
            UUID(uuidString: String(format: "00000000-1234-4556-89AB-%012d", i + 1))!
        }
        func pair(_ zh: String, _ english: String) -> String { en ? english : zh }
        var rows: [MemoryRecord] = []
        func row(
            _ category: MemoryCategory, _ title: String, _ description: String, _ state: Int, _ links: [Int],
            _ role: String = ""
        ) {
            let i = rows.count
            let date = Date().addingTimeInterval(-Double(3 + i * 9) * 3600)
            rows.append(
                MemoryRecord(
                    id: id(i), title: title, body: description, category: category, updated: date,
                    source: pair("演示资料", "Sample"), isPrivate: category == .life, state: state,
                    fields: role.isEmpty ? [:] : ["0": role], links: links.map(id),
                    pinned: [0, 8, 9, 10].contains(i), occurred: date))
        }
        row(
            .people, pair("林一", "Yi Lin"),
            pair(
                "一起筹备春季展览，负责场地和观众动线。下次见面一起确认入口设计。",
                "Planning the spring exhibition together. Yi is reviewing the venue layout and the entrance design."),
            4, [1, 6], pair("策展人", "Curator"))
        row(
            .people, pair("陈亦南", "Yinan Chen"),
            pair("专注城市更新，常在周末一起散步取景。", "Studies urban renewal. We often explore the city on weekend walks."), 1, [2],
            pair("摄影师", "Photographer"))
        row(
            .people, pair("夏宁", "Ning Xia"),
            pair("在收集沿江街区的旧照片，计划做一本小册子。", "Collecting old photos of the waterfront district for a small book."), 3,
            [3], pair("研究员", "Researcher"))
        row(
            .people, pair("周遥", "Yao Zhou"),
            pair("负责互动原型的技术评估和设备清单。", "Reviews prototype feasibility and prepares the equipment list."), 2, [4],
            pair("工程师", "Engineer"))
        row(
            .people, pair("许澄", "Cheng Xu"),
            pair(
                "交流过投影装置的方案，下周一起检查现场光线。",
                "We discussed a projection installation and will check the lighting next week."), 4, [5],
            pair("艺术家", "Artist"))
        row(
            .people, pair("森予", "Sen Yu"),
            pair(
                "周末常一起爬山，约好下次带录音笔去听山里的鸟鸣。",
                "We hike together on weekends and plan to record birdsong on our next trip."), 1, [],
            pair("哥哥", "Brother"))
        row(
            .people, pair("陆晨", "Chen Lu"),
            pair("在出版社工作，常帮我看展览导览的文稿。", "Works in publishing and often helps me proofread exhibition guides."), 1,
            [7],
            pair("表姐 · 编辑", "Cousin · Editor"))
        row(
            .people, pair("叶子", "Zi Ye"),
            pair("每月交换书单，最近在读设计史。", "We exchange reading lists each month and have been reading design history."), 1,
            [0],
            pair("妹妹", "Sister"))
        row(
            .projects, pair("城市切片", "City Fragments"),
            pair(
                "春季影像展，已选定六组作品。下一步确认展场动线。",
                "A spring photography show. Six sets selected. Next up is a walkthrough of the venue."), 1,
            [0, 1, 3, 4, 6])
        row(
            .tasks, pair("确认展览动线", "Review the visitor route"),
            pair("和林一逐一核对入口、出口和无障碍路线。", "Check entrances, exits and step-free routes with Yi."), 1, [0, 8])
        row(
            .knowledge, pair("柔光下的印刷测试", "Prints under soft light"),
            pair(
                "比较了哑光与亮面纸在窗边的反光表现，展览优先选用哑光纸。",
                "Window tests showed less glare on matte paper, our first choice for the exhibition."), 5, [4, 8])
        row(
            .life, pair("周末城市漫步", "Weekend city walks"),
            pair(
                "沿江步道到旧仓库，带相机和便携录音笔。",
                "Follow the river path to the old warehouse. Pack a camera and a field recorder."), 1, [1, 5])
        row(
            .projects, pair("河畔小志", "Riverside zine"),
            pair("用街区口述史和老照片做第一期。", "The first issue pairs neighborhood oral histories with old photographs."), 0,
            [2, 6])
        row(
            .tasks, pair("校对双语导览", "Proofread the guide"),
            pair("等编辑确认第二组图注。", "Waiting for the editor to confirm the second set of captions."), 3, [6, 8])
        row(
            .knowledge, pair("城市声音采集", "Recording city sounds"),
            pair(
                "街边收音时记录风向与时间，便于之后对照。", "Record the wind direction and time for each take to help compare locations."),
            2, [5])
        rows[9].importance = 2
        rows[9].taskDomain = "work"
        rows[10].importance = 2
        rows[13].importance = 1
        rows[13].taskDomain = "work"
        rows[14].importance = 0
        // Fictional direct message totals over 30 days, used only by the sample.
        for (i, count) in [264, 24, 1, 106, 6, 151, 4, 36].enumerated() {
            rows[i].samplePortraitIndex = i
            rows[i].peopleGroup = i < 5 ? .friends : .family
            rows[i].interactions = count
        }
        return rows
    }
}
