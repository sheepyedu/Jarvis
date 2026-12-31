import Combine
import SwiftUI

enum MemoryCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case people, projects, tasks, knowledge

    // Retired values are accepted only when reading saved data. Raw values
    // used by create/update tools and navigation stay strictly four-way.
    init?(storedValue: String) {
        self.init(rawValue: storedValue == "life" ? "knowledge" : storedValue)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let category = Self(storedValue: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown memory category")
        }
        self = category
    }

    var id: String { rawValue }
    func name(_ english: Bool) -> String {
        switch self {
        case .people: return english ? "People" : "人物"
        case .projects: return english ? "Projects" : "项目"
        case .tasks: return english ? "Tasks" : "任务"
        case .knowledge: return english ? "Knowledge" : "知识"
        }
    }
    var icon: String {
        switch self {
        case .people: return "person.2.fill"
        case .projects: return "folder.fill"
        case .tasks: return "checkmark.circle"
        case .knowledge: return "book.closed.fill"
        }
    }
    var color: Color {
        switch self {
        case .people: return Color(red: 0.56, green: 0.48, blue: 0.74)
        case .projects: return Color(red: 0.34, green: 0.58, blue: 0.71)
        case .tasks: return .orange
        case .knowledge: return .purple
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
        }
    }
}

enum PeopleGroup: String, Codable, CaseIterable, Identifiable, Sendable {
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
    // Generated task sources identify mirrored records during sync. Continue
    // recognizing the old marker without rewriting a user's source notes.
    static let todoSource = "MemoraX Work · To-do"
    var isTodoSource: Bool { source == Self.todoSource || source == "Jarvis · To-do" }
    static func sourceLabel(_ value: String) -> String {
        switch value {
        case "Jarvis": "MemoraX Work"
        case "Jarvis · To-do": todoSource
        case "Jarvis 对话": "MemoraX Work 对话"
        case "Jarvis Chat": "MemoraX Work Chat"
        case "Jarvis Pulse": "MemoraX Work · Apple Watch"
        default: value
        }
    }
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
    var importance: Int? = nil
    var projectType: ProjectType? = nil
    var projectTypeManual: Bool? = nil
    var resolvedProjectType: ProjectType { projectType ?? .unclassified }

    mutating func selectProjectType(_ type: ProjectType) {
        guard category == .projects else { return }
        projectType = type
        projectTypeManual = true
        projectCategoryID = type == .investment ? ProjectCategory.investmentID : ProjectCategory.unclassifiedID
        projectCategoryManual = true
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
    var createdAt: Date? = nil
    var projectCategoryID: String? = nil
    var projectCategoryManual: Bool? = nil
    var sector: String? = nil
    var sectorManual: Bool? = nil
    var investmentStage: InvestmentStage? = nil
    var epistemicKind: MemoryEpistemicKind? = nil
    var derivedFrom: [String]? = nil
    var evidenceQuotes: [MemoryEvidenceQuote]? = nil
    var changeLog: [MemoryChangeEntry]? = nil
    var supersededBy: UUID? = nil
    var exposedSources: [String]? = nil
    var userLockedFields: [String]? = nil
    var projectProfile: ProjectMemoryProfile? = nil

    var effectiveCreatedAt: Date { createdAt ?? occurred ?? updated }

    var resolvedProjectCategoryID: String {
        if let id = projectCategoryID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            return id
        }
        return projectType == .investment ? ProjectCategory.investmentID : ProjectCategory.unclassifiedID
    }

    var isProjectCategoryLocked: Bool {
        projectCategoryManual == true
            || projectTypeManual == true
            || userLockedFields?.contains("projectCategoryID") == true
    }

    var resolvedSector: String? {
        guard let value = sector?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    var resolvedEpistemicKind: MemoryEpistemicKind? {
        if let epistemicKind { return epistemicKind }
        guard category == .knowledge else { return nil }
        switch state {
        case 1: return .fact
        case 3: return .preference
        case 4: return .opinion
        case 6: return .inference
        default: return nil
        }
    }

    var displayProjectSummary: String {
        if let summary = projectProfile?.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            return summary
        }
        return readingBody
    }

    mutating func selectProjectCategory(_ categoryID: String, manual: Bool = true) {
        guard category == .projects else { return }
        let trimmed = categoryID.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.isEmpty ? ProjectCategory.unclassifiedID : trimmed
        projectCategoryID = normalized
        if manual { projectCategoryManual = true }
        projectType = normalized == ProjectCategory.investmentID ? .investment : .unclassified
        if manual { projectTypeManual = true }
    }

    mutating func selectSector(_ name: String?, manual: Bool = true) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        sector = (trimmed?.isEmpty == false) ? trimmed : nil
        if manual { sectorManual = true }
    }

    mutating func appendChange(_ entry: MemoryChangeEntry) {
        var log = changeLog ?? []
        log.append(entry)
        if log.count > 100 {
            log = Array(log.suffix(100))
        }
        changeLog = log
    }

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
        var parts = [title, body, source, category.name(en), stateName(en)]
        parts += formerNames ?? []
        parts += Array(fields.values)
        if let sector = resolvedSector { parts.append(sector) }
        if let stage = investmentStage {
            parts.append(stage.label(en))
            parts.append(stage.label(!en))
        }
        if let kind = resolvedEpistemicKind {
            parts.append(kind.label(en))
            parts.append(kind.label(!en))
        }
        if let profile = projectProfile {
            for value in [profile.summary, profile.background, profile.productTech, profile.marketCompetition] {
                if let text = value, !text.isEmpty { parts.append(text) }
            }
            for item in profile.keyQuestions ?? [] {
                if !item.question.isEmpty { parts.append(item.question) }
                if let action = item.suggestedAction, !action.isEmpty { parts.append(action) }
            }
        }
        return parts.joined(separator: " ")
    }
    var previewText: String {
        if category == .projects,
           let summary = projectProfile?.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty
        {
            return summary
        }
        if !body.isEmpty { return readingBody }
        return category.prompts.indices.compactMap { fields[String($0)] }.joined(separator: " · ")
    }
}

extension MemoryRecord {
    func related(in list: [MemoryRecord]) -> [MemoryRecord] {
        guard !list.isEmpty else { return [] }
        let outgoing = Set(links)
        return list.filter { outgoing.contains($0.id) || $0.links.contains(id) }
    }

    func formattedDate(_ en: Bool) -> String {
        (occurred ?? updated).formatted(
            Date.FormatStyle().month(.abbreviated).day().locale(Locale(identifier: en ? "en_US" : "zh_CN")))
    }
}

// The old journal and Knowledge use the same numeric field and state keys
// with different meanings. Convert them once at the decoding boundary, also
// for backups, read-only tools and the optimistic disk comparison.
extension MemoryRecord {
    private enum LegacyTaskKeys: String, CodingKey { case taskDomain }

    init(from decoder: Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try row.decode(UUID.self, forKey: .id),
            title: try row.decode(String.self, forKey: .title),
            body: try row.decode(String.self, forKey: .body),
            category: try row.decode(MemoryCategory.self, forKey: .category),
            updated: try row.decode(Date.self, forKey: .updated),
            source: try row.decode(String.self, forKey: .source),
            isPrivate: try row.decode(Bool.self, forKey: .isPrivate),
            state: try row.decode(Int.self, forKey: .state),
            fields: try row.decode([String: String].self, forKey: .fields),
            links: try row.decode([UUID].self, forKey: .links),
            pinned: try row.decode(Bool.self, forKey: .pinned),
            occurred: try row.decodeIfPresent(Date.self, forKey: .occurred),
            contactKey: try row.decodeIfPresent(String.self, forKey: .contactKey),
            interactions: try row.decodeIfPresent(Int.self, forKey: .interactions),
            peopleGroup: try row.decodeIfPresent(PeopleGroup.self, forKey: .peopleGroup),
            formerNames: try row.decodeIfPresent([String].self, forKey: .formerNames),
            heatOverride: try row.decodeIfPresent(Int.self, forKey: .heatOverride),
            photo: try row.decodeIfPresent(Data.self, forKey: .photo),
            samplePortraitIndex: try row.decodeIfPresent(Int.self, forKey: .samplePortraitIndex),
            frozenAt: try row.decodeIfPresent(Date.self, forKey: .frozenAt),
            dreamManaged: try row.decodeIfPresent(Bool.self, forKey: .dreamManaged),
            evidenceTrail: try row.decodeIfPresent([String].self, forKey: .evidenceTrail),
            originNotes: try row.decodeIfPresent([String].self, forKey: .originNotes),
            importance: try row.decodeIfPresent(Int.self, forKey: .importance),
            projectType: try row.decodeIfPresent(ProjectType.self, forKey: .projectType),
            projectTypeManual: try row.decodeIfPresent(Bool.self, forKey: .projectTypeManual),
            deadline: try row.decodeIfPresent(Date.self, forKey: .deadline),
            lastActivity: try row.decodeIfPresent(Date.self, forKey: .lastActivity),
            memoryDomain: try row.decodeIfPresent(String.self, forKey: .memoryDomain),
            privateReminder: try row.decodeIfPresent(JournalTodo.self, forKey: .privateReminder),
            reminderArchivedInto: try row.decodeIfPresent(UUID.self, forKey: .reminderArchivedInto),
            reviewedByAgent: try row.decodeIfPresent(Date.self, forKey: .reviewedByAgent),
            finishProposal: try row.decodeIfPresent(TodoCompletionProposal.self, forKey: .finishProposal),
            rejectedFinish: try row.decodeIfPresent(String.self, forKey: .rejectedFinish),
            createdAt: try row.decodeIfPresent(Date.self, forKey: .createdAt),
            projectCategoryID: try row.decodeIfPresent(String.self, forKey: .projectCategoryID),
            projectCategoryManual: try row.decodeIfPresent(Bool.self, forKey: .projectCategoryManual),
            sector: try row.decodeIfPresent(String.self, forKey: .sector),
            sectorManual: try row.decodeIfPresent(Bool.self, forKey: .sectorManual),
            investmentStage: try row.decodeIfPresent(InvestmentStage.self, forKey: .investmentStage),
            epistemicKind: try row.decodeIfPresent(MemoryEpistemicKind.self, forKey: .epistemicKind),
            derivedFrom: try row.decodeIfPresent([String].self, forKey: .derivedFrom),
            evidenceQuotes: try row.decodeIfPresent([MemoryEvidenceQuote].self, forKey: .evidenceQuotes),
            changeLog: try row.decodeIfPresent([MemoryChangeEntry].self, forKey: .changeLog),
            supersededBy: try row.decodeIfPresent(UUID.self, forKey: .supersededBy),
            exposedSources: try row.decodeIfPresent([String].self, forKey: .exposedSources),
            userLockedFields: try row.decodeIfPresent([String].self, forKey: .userLockedFields),
            projectProfile: try row.decodeIfPresent(ProjectMemoryProfile.self, forKey: .projectProfile)
        )
        // Older tasks used the removed selector as an access boundary too.
        // Retain that restriction without writing the old field back on save.
        if category == .tasks {
            let legacy = try decoder.container(keyedBy: LegacyTaskKeys.self)
            switch try legacy.decodeIfPresent(String.self, forKey: .taskDomain) {
            case "life" where memoryDomain == "work": memoryDomain = "mixed"
            case "life" where memoryDomain == nil: memoryDomain = "life"
            case "work" where memoryDomain == nil: memoryDomain = "work"
            default: break
            }
        }
        if category == .knowledge, try row.decode(String.self, forKey: .category) == "life" {
            let labels = ["0": "活动与场景", "1": "频率", "2": "时间与地点", "3": "习惯与变化"]
            let states = [1: "计划", 2: "自述", 3: "观测", 4: "趋势"]
            var details: [String] = []
            if let name = states[state] { details.append("原状态：" + name) }
            for key in fields.keys.sorted() {
                if let text = fields[key], !text.isEmpty { details.append((labels[key] ?? key) + "：" + text) }
            }
            if !details.isEmpty {
                body += (body.isEmpty ? "" : "\n\n") + details.joined(separator: "\n")
            }
            fields = [:]
            state = 0
            // Keep legacy personal entries out of work-only queries.
            if memoryDomain != "mixed" { memoryDomain = "life" }
        }
    }
}

@MainActor
final class MemoryStore: ObservableObject {
    var onActivity: (([JarvisChange]) -> Void)?
    var editingThroughAssistant = false
    @Published private(set) var memoryIndex = FrozenMemoryIndex([])
    @Published private(set) var assets: MemoryAssetsSnapshot = MemoryAssetsSnapshot()
    var records: [MemoryRecord] { memoryIndex.active }

    /// Visible locally. Only an explicit material lookup may supply
    /// imported content to Home, where we can bind the chat to the source.
    var modelRecords: [MemoryRecord] {
        let home = file.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("desktop")
        guard !DreamTransaction.hasPending(home: home), let history = try? DreamHistory.read(home) else { return [] }
        let blocked = history.automaticExclusions
        return blocked.isEmpty ? records : records.filter { $0.sourceReferences.isDisjoint(with: blocked) }
    }
    var allRecords: [MemoryRecord] { memoryIndex.allRecords }
    var projectCategories: [ProjectCategory] { ProjectCategory.normalized(assets.projectCategories) }
    var pendingChanges: [PendingMemoryChange] { assets.pendingChanges }
    var usageStats: MemoryUsageStats { assets.usage }
    @Published var error = false
    private var canWrite = true
    private var canWriteAssets = true
    private let file: URL
    private let assetsFile: URL
    init(folder: URL? = nil) {
        let dir =
            folder
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Jarvis/memory", isDirectory: true)
        file = dir.appendingPathComponent("library-v1.json")
        assetsFile = MemoryAssetsSnapshot.file(in: dir)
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
        do {
            assets = try MemoryAssetsSnapshot.read(from: assetsFile).normalized()
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            assets = MemoryAssetsSnapshot()
        } catch {
            canWriteAssets = false
            assets = MemoryAssetsSnapshot()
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

    func adoptAssets(_ value: MemoryAssetsSnapshot) { assets = value }

    func revokeAssets(ids: Set<UUID>, refs: Set<String>, purgeReports: Bool) throws {
        guard canWriteAssets else { throw DreamTransaction.Failure.damaged }
        assets.pendingChanges.removeAll { change in
            change.actionKind == .repairNeeded || change.recordID.map(ids.contains) == true ||
                change.sourceRef.map { refs.contains(String($0.suffix(24))) } == true
        }
        for id in ids { assets.usage.viewCountsByRecord[id.uuidString] = nil }
        if purgeReports { assets.customSectors = [:] }
        guard persistAssets() else { throw DreamTransaction.Failure.storage }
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
            // A still-open editor or an old graph undo may hold a complete
            // pre-revocation record even after the live library was exchanged.
            if let revoked = try DreamHistory.read(desktop).revokedRefs, !revoked.isEmpty,
               entries.contains(where: { !$0.sourceReferences.isDisjoint(with: revoked) }) {
                return false
            }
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
    func add(title: String, body: String, category: MemoryCategory = .knowledge, source: String = "MemoraX Work") -> Bool {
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

        var membershipChanged = false
        if item.category == .tasks && membership != .unchanged {
            let activeProjects = allRecords.filter { $0.id != item.id && $0.category == .projects && !$0.isFrozen }
            let projectIDs = Set(activeProjects.map(\.id))
            let previousProjects = Set(
                activeProjects.compactMap { project -> UUID? in
                    let forward = old?.links.contains(project.id) == true
                    let reverse = project.links.contains(item.id)
                    return (forward || reverse) ? project.id : nil
                }
            )
            let nextProjects: Set<UUID>
            switch membership {
            case .unchanged:
                nextProjects = previousProjects
            case .independent:
                nextProjects = []
                item.links.removeAll(where: projectIDs.contains)
            case .project(let targetID):
                guard projectIDs.contains(targetID) else { return false }
                nextProjects = [targetID]
                item.links.removeAll(where: projectIDs.contains)
                item.links.append(targetID)
            }
            membershipChanged = previousProjects != nextProjects
        }

        var pendingToEnqueue: PendingMemoryChange?
        if !editingThroughAssistant {
            let now = Date()
            if old == nil && item.createdAt == nil {
                item.createdAt = now
            }
            if item.category == .projects {
                if old?.projectCategoryID != item.projectCategoryID && old?.projectType == item.projectType {
                    item.projectType = item.resolvedProjectCategoryID == ProjectCategory.investmentID ? .investment : .unclassified
                } else if old?.projectType != item.projectType && old?.projectCategoryID == item.projectCategoryID {
                    item.projectCategoryID = item.projectType == .investment ? ProjectCategory.investmentID : ProjectCategory.unclassifiedID
                }
            }
            pendingToEnqueue = recordUserEditTracking(
                old: old, item: &item, now: now, membershipChanged: membershipChanged
            )
        }

        let saved = saveCompleteRecord(item, assigning: membership)
        if saved, !editingThroughAssistant, let pending = pendingToEnqueue {
            enqueuePendingChange(pending)
        }
        return saved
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
    func archive(_ expected: MemoryRecord, app: JarvisStore) -> Bool {
        do {
            try DreamTransaction.editLibrary(app: app, library: self) { _, store in
                guard store.archive(expected) else { throw DreamTransaction.Failure.conflict }
            }
            return true
        } catch { return false }
    }

    func archive(_ expected: MemoryRecord, at date: Date = Date()) -> Bool {
        var rows = allRecords
        guard canWriteAssets, !expected.isFrozen, records.contains(expected),
              let i = rows.firstIndex(where: { $0.id == expected.id }) else { return false }
        rows[i].frozenAt = date
        rows[i].updated = date
        rows[i].dreamManaged = nil
        guard commit(rows) else { return false }
        assets.pendingChanges.removeAll { $0.recordID == expected.id && $0.actionKind != .repairNeeded }
        return persistAssets()
    }

    func restoreArchived(_ expected: MemoryRecord, app: JarvisStore) throws {
        try DreamTransaction.editLibrary(app: app, library: self) { _, store in
            guard expected.isFrozen, expected.source != "[revoked]", store.allRecords.contains(expected),
                  !store.hasActiveNamesake(expected) else { throw DreamTransaction.Failure.conflict }
            var restored = expected
            restored.frozenAt = nil
            restored.reminderArchivedInto = nil
            restored.dreamManaged = nil
            let before = app.t("已归档", "Archived")
            let after = app.t("活跃", "Active")
            let now = Date()
            restored.appendChange(MemoryChangeEntry(at: now, kind: .statusChanged, actor: .user,
                summary: app.t("从归档库恢复至活跃库", "Restored to active library"), before: before, after: after))
            guard store.saveCompleteRecord(restored),
                  store.enqueuePendingChange(PendingMemoryChange(recordID: restored.id, title: restored.title,
                    category: restored.category, actionKind: .statusUpdated, at: now, beforeSummary: before,
                    afterSummary: after)) else { throw DreamTransaction.Failure.storage }
        }
    }

    func hasActiveNamesake(_ row: MemoryRecord) -> Bool {
        let name = row.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return records.contains {
            $0.id != row.id && $0.category == row.category &&
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name
        }
    }

    func permanentlyRemoveArchived(_ expected: MemoryRecord) -> Bool {
        guard expected.isFrozen, expected.source != "[revoked]", allRecords.contains(expected) else { return false }
        return removeAndUnlink(expected.id)
    }

    @discardableResult
    func remove(_ id: UUID) -> Bool {
        guard records.contains(where: { $0.id == id }) else { return false }
        return removeAndUnlink(id)
    }

    private func removeAndUnlink(_ id: UUID) -> Bool {
        let kept = allRecords.filter { $0.id != id }.map { old in
            var item = old
            item.links.removeAll { $0 == id }
            return item
        }
        guard commit(kept) else { return false }
        let hadPending = assets.pendingChanges.contains { $0.recordID == id }
        let hadViews = assets.usage.viewCountsByRecord[id.uuidString] != nil
        if hadPending || hadViews {
            assets.pendingChanges.removeAll { $0.recordID == id }
            assets.usage.viewCountsByRecord.removeValue(forKey: id.uuidString)
            guard persistAssets() else { return false }
        }
        return true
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

    // MARK: - V4.0 Memory Asset Store, Categories, Pending Changes & Analytics

    @discardableResult
    private func persistAssets() -> Bool {
        guard canWriteAssets else { return false }
        let normalized = assets.normalized()
        do {
            try normalized.save(to: assetsFile)
            assets = normalized
            return true
        } catch {
            return false
        }
    }

    private func categoryDisplayName(_ id: String, english: Bool = false) -> String {
        projectCategories.first(where: { $0.id == id })?.displayName(english)
            ?? (id == ProjectCategory.investmentID
                ? (english ? "Investments" : "投资项目")
                : (english ? "Unclassified" : "未分类项目"))
    }

    nonisolated private static func textSnippet(_ raw: String, limit: Int = 80) -> String? {
        let singleLine = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !singleLine.isEmpty else { return nil }
        if singleLine.count <= limit { return singleLine }
        return String(singleLine.prefix(limit)) + "…"
    }

    /// Keep the first difference in view even when two long descriptions start alike.
    private static func profileChanges(from old: ProjectMemoryProfile?, to new: ProjectMemoryProfile?)
        -> [(field: String, before: String, after: String)]
    {
        guard old != new else { return [] }
        func questions(_ profile: ProjectMemoryProfile?) -> String? {
            profile?.keyQuestions?.map { item in
                [item.question, item.suggestedAction, item.source, item.linkedTodoID?.uuidString]
                    .compactMap { $0 }.joined(separator: " · ")
            }.joined(separator: " / ")
        }
        let fields = [
            ("记忆综述", old?.summary, new?.summary),
            ("项目背景", old?.background, new?.background),
            ("产品技术", old?.productTech, new?.productTech),
            ("市场竞争", old?.marketCompetition, new?.marketCompetition),
            ("关注问题", questions(old), questions(new)),
        ]
        return fields.compactMap { name, left, right in
            let before = left?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let after = right?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard before != after else { return nil }
            let offset = max(0, before.commonPrefix(with: after).count - 18)
            func value(_ text: String) -> String {
                let snippet = textSnippet(String(text.dropFirst(offset)), limit: 100) ?? "未设置"
                return (offset > 0 ? "…" : "") + snippet
            }
            return (name, value(before), value(after))
        }
    }

    private func recordUserEditTracking(
        old: MemoryRecord?, item: inout MemoryRecord, now: Date, membershipChanged: Bool = false
    ) -> PendingMemoryChange? {
        let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = item.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }

        guard let old else {
            item.appendChange(
                MemoryChangeEntry(
                    at: now,
                    kind: .created,
                    actor: .user,
                    summary: "新建\(item.category.name(false))：\(trimmedTitle)"
                )
            )
            return PendingMemoryChange(
                recordID: item.id,
                title: trimmedTitle,
                category: item.category,
                actionKind: .created,
                at: now,
                afterSummary: Self.textSnippet(trimmedBody)
            )
        }

        let titleChanged = old.title != trimmedTitle
        let bodyTextChanged = old.body != trimmedBody
        let fieldsChanged = old.fields != item.fields
        let bodyChanged = bodyTextChanged || fieldsChanged
        let profileChanges = Self.profileChanges(from: old.projectProfile, to: item.projectProfile)
        let profileChanged = !profileChanges.isEmpty
        let stateChanged = old.state != item.state
        let stageChanged = old.investmentStage != item.investmentStage
        let categoryChanged = old.resolvedProjectCategoryID != item.resolvedProjectCategoryID
            || old.projectType != item.projectType
        let sectorChanged = old.resolvedSector != item.resolvedSector
        let linksChanged = Set(old.links) != Set(item.links) || membershipChanged
        let deadlineChanged = old.taskDeadline != item.taskDeadline
        let otherChanged = old.importance != item.importance
            || old.peopleGroup != item.peopleGroup
            || old.epistemicKind != item.epistemicKind
            || old.pinned != item.pinned
            || old.isPrivate != item.isPrivate
            || old.occurred != item.occurred
            || old.source != item.source

        guard titleChanged || bodyChanged || profileChanged || stateChanged || stageChanged
            || categoryChanged || sectorChanged || linksChanged || deadlineChanged || otherChanged
        else {
            return nil
        }

        var locked = item.userLockedFields ?? []
        func lock(_ field: String) {
            if !locked.contains(field) { locked.append(field) }
        }
        if titleChanged { lock("title") }
        if bodyTextChanged { lock("body") }
        if sectorChanged {
            lock("sector")
            if item.sectorManual == nil { item.sectorManual = true }
        }
        if categoryChanged {
            lock("projectCategoryID")
            if item.projectCategoryManual == nil { item.projectCategoryManual = true }
        }
        if stageChanged { lock("investmentStage") }
        if profileChanged { lock("projectProfile") }
        if !locked.isEmpty { item.userLockedFields = locked }

        var parts: [String] = []
        if titleChanged { parts.append("标题") }
        if bodyChanged { parts.append("内容") }
        parts += profileChanges.map(\.field)
        if stateChanged { parts.append("状态") }
        if stageChanged { parts.append("投资阶段") }
        if categoryChanged { parts.append("分类") }
        if sectorChanged { parts.append("行业") }
        if linksChanged { parts.append("关联") }
        if deadlineChanged { parts.append("截止时间") }
        if otherChanged && parts.isEmpty { parts.append("属性") }

        let contentChanged = titleChanged || bodyChanged || profileChanged || deadlineChanged || otherChanged
        let statusChanged = stateChanged || stageChanged
        let classificationChanged = categoryChanged || sectorChanged

        let entryKind: MemoryChangeEntry.Kind
        let actionKind: PendingMemoryChange.ActionKind
        var before: String?
        var after: String?

        if classificationChanged && !contentChanged && !statusChanged {
            entryKind = .reclassified
            actionKind = .reclassified
            if categoryChanged {
                before = categoryDisplayName(old.resolvedProjectCategoryID)
                after = categoryDisplayName(item.resolvedProjectCategoryID)
            } else {
                before = old.resolvedSector ?? "未设置"
                after = item.resolvedSector ?? "未设置"
            }
        } else if statusChanged && !contentChanged && !classificationChanged {
            entryKind = .statusChanged
            actionKind = .statusUpdated
            if stageChanged {
                before = old.investmentStage?.label(false) ?? "未设置"
                after = item.investmentStage?.label(false) ?? "未设置"
            } else {
                before = old.stateName(false)
                after = item.stateName(false)
            }
        } else if linksChanged && !contentChanged && !statusChanged && !classificationChanged {
            entryKind = .linked
            actionKind = .linked
            before = "\(old.links.count) 条关联"
            after = "\(item.links.count) 条关联"
        } else {
            entryKind = .updated
            actionKind = .contentEdited
            if profileChanged {
                var changes = profileChanges
                if titleChanged { changes.append(("标题", Self.textSnippet(old.title) ?? "未设置", Self.textSnippet(trimmedTitle) ?? "未设置")) }
                if bodyTextChanged {
                    changes.append(("正文", Self.textSnippet(old.body) ?? "未设置", Self.textSnippet(trimmedBody) ?? "未设置"))
                }
                before = changes.map { $0.field + " · " + $0.before }.joined(separator: " / ")
                after = changes.map { $0.field + " · " + $0.after }.joined(separator: " / ")
            } else if titleChanged {
                before = old.title
                after = trimmedTitle
            } else if old.body != trimmedBody {
                before = Self.textSnippet(old.body)
                after = Self.textSnippet(trimmedBody)
            }
        }

        let summary = "更新" + parts.joined(separator: "、")
        item.appendChange(
            MemoryChangeEntry(
                at: now,
                kind: entryKind,
                actor: .user,
                summary: summary,
                before: before,
                after: after
            )
        )
        return PendingMemoryChange(
            recordID: item.id,
            title: trimmedTitle,
            category: item.category,
            actionKind: actionKind,
            at: now,
            beforeSummary: before,
            afterSummary: after
        )
    }

    func isPendingDream(_ id: UUID) -> Bool {
        assets.pendingChanges.contains { $0.recordID == id }
    }

    func recordView(_ id: UUID) {
        assets.usage.detailViews += 1
        assets.usage.viewCountsByRecord[id.uuidString, default: 0] += 1
        persistAssets()
    }

    func recordChatAttach(_ id: UUID) {
        _ = id
        assets.usage.chatAttachments += 1
        persistAssets()
    }

    func recordOrganizeCompleted(at date: Date) {
        assets.usage.lastOrganizedAt = date
        assets.usage.organizeCount += 1
        persistAssets()
    }

    var localWork: [PendingMemoryChange] { pendingChanges.filter { $0.actionKind != .repairNeeded } }

    /// No model, connector, prompt or digest. Leave consent-dependent repairs alone.
    func organizeLocal(at now: Date, english: Bool) throws {
        guard !localWork.isEmpty else { return }
        guard canWriteAssets, canWrite, !error, matchesSavedLibrary() else { throw DreamTransaction.Failure.storage }
        var rows = allRecords
        let seeds = modelRecords.filter { !$0.isPrivate && $0.category == .projects && $0.isProjectCategoryLocked }
        var changed = false
        for i in rows.indices where !rows[i].isFrozen && rows[i].category == .projects {
            guard let category = matchCustomProjectCategory(for: rows[i], seeds: seeds) else { continue }
            let name = categoryDisplayName(category, english: english)
            rows[i].selectProjectCategory(category, manual: false)
            rows[i].updated = now
            rows[i].appendChange(MemoryChangeEntry(at: now, kind: .reclassified, actor: .dreaming,
                summary: english ? "Automatically classified as \(name)" : "自动归类至「\(name)」",
                before: english ? "Unclassified" : "未分类项目", after: name, source: "MemoraX Work"))
            changed = true
        }
        if changed, !commit(rows) { throw DreamTransaction.Failure.storage }
        let previous = assets
        assets.pendingChanges.removeAll { $0.actionKind != .repairNeeded }
        assets.usage.lastOrganizedAt = now
        assets.usage.organizeCount += 1
        guard persistAssets() else {
            assets = previous
            throw DreamTransaction.Failure.storage
        }
    }

    @discardableResult
    func createProjectCategory(name: String, keywords: [String], editing original: ProjectCategory? = nil) -> ProjectCategory? {
        guard canWriteAssets else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let normalizedName = trimmedName.lowercased()
        let existing = projectCategories
        if let original, original.isSystem || !existing.contains(original) { return nil }
        guard !existing.filter({ $0.id != original?.id }).contains(where: { cat in
            cat.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedName
                || cat.displayName(true).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedName
        }) else {
            return nil
        }

        var seenKeywords = Set<String>()
        let cleanedKeywords = keywords.compactMap { raw -> String? in
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, seenKeywords.insert(token.lowercased()).inserted else { return nil }
            return token
        }

        let created = ProjectCategory(
            id: original?.id ?? UUID().uuidString,
            name: trimmedName,
            englishName: nil,
            keywords: cleanedKeywords,
            isSystem: false,
            createdAt: original?.createdAt ?? Date()
        )
        let previous = assets
        let updated = original == nil ? existing + [created] : existing.map { $0.id == created.id ? created : $0 }
        assets.projectCategories = ProjectCategory.normalized(updated)
        if created != original && records.contains(where: {
            $0.category == .projects && !$0.isProjectCategoryLocked && $0.resolvedProjectCategoryID == ProjectCategory.unclassifiedID
        }) {
            let ref = "category/" + created.id
            assets.pendingChanges.removeAll { $0.sourceRef == ref }
            assets.pendingChanges.insert(PendingMemoryChange(title: created.name, category: .projects,
                actionKind: .reclassified, sourceRef: ref), at: 0)
        }
        guard persistAssets() else {
            assets = previous
            return nil
        }
        return created
    }

    @discardableResult
    func deleteProjectCategory(_ id: String) -> Bool {
        guard canWriteAssets, id != ProjectCategory.investmentID, id != ProjectCategory.unclassifiedID else {
            return false
        }
        let current = projectCategories
        guard let removed = current.first(where: { $0.id == id && !$0.isSystem }) else { return false }

        let affectedIndices = allRecords.indices.filter { idx in
            let row = allRecords[idx]
            return row.category == .projects && row.resolvedProjectCategoryID == id
        }
        var pending: [PendingMemoryChange] = []
        if !affectedIndices.isEmpty {
            let now = Date()
            var updated = allRecords
            for idx in affectedIndices {
                if updated[idx].isFrozen {
                    updated[idx].projectCategoryID = nil
                    updated[idx].projectType = .unclassified
                    updated[idx].projectCategoryManual = nil
                    updated[idx].projectTypeManual = nil
                    if var locked = updated[idx].userLockedFields {
                        locked.removeAll { $0 == "projectCategoryID" || $0 == "projectType" }
                        updated[idx].userLockedFields = locked.isEmpty ? nil : locked
                    }
                    continue
                }
                updated[idx].selectProjectCategory(ProjectCategory.unclassifiedID, manual: false)
                updated[idx].projectCategoryManual = nil
                updated[idx].projectTypeManual = nil
                if var locked = updated[idx].userLockedFields {
                    locked.removeAll { $0 == "projectCategoryID" || $0 == "projectType" }
                    updated[idx].userLockedFields = locked.isEmpty ? nil : locked
                }
                updated[idx].updated = now
                if !editingThroughAssistant {
                    updated[idx].dreamManaged = nil
                    updated[idx].appendChange(
                        MemoryChangeEntry(
                            at: now,
                            kind: .reclassified,
                            actor: .user,
                            summary: "删除分类「\(removed.name)」，移回未分类项目",
                            before: removed.name,
                            after: categoryDisplayName(ProjectCategory.unclassifiedID)
                        )
                    )
                    pending.append(
                        PendingMemoryChange(
                            recordID: updated[idx].id,
                            title: updated[idx].title,
                            category: updated[idx].category,
                            actionKind: .reclassified,
                            at: now,
                            beforeSummary: removed.name,
                            afterSummary: categoryDisplayName(ProjectCategory.unclassifiedID)
                        )
                    )
                }
            }
            guard commit(updated) else { return false }
        }

        let previous = assets
        assets.projectCategories = ProjectCategory.normalized(current.filter { $0.id != id })
        assets.pendingChanges.removeAll { $0.sourceRef == "category/" + id }
        guard persistAssets() else {
            assets = previous
            return false
        }
        for change in pending { enqueuePendingChange(change) }
        return true
    }

    @discardableResult
    func assignProjects(_ ids: Set<UUID>, to categoryID: String, manual: Bool = true) -> Bool {
        guard !ids.isEmpty, projectCategories.contains(where: { $0.id == categoryID }) else { return false }
        let matchingIndices = allRecords.indices.filter { idx in
            let row = allRecords[idx]
            return !row.isFrozen && row.category == .projects && ids.contains(row.id)
        }
        guard !matchingIndices.isEmpty else { return false }

        let targetName = categoryDisplayName(categoryID)
        let now = Date()
        var updated = allRecords
        var modified = false
        var pending: [PendingMemoryChange] = []

        for idx in matchingIndices {
            let previousID = updated[idx].resolvedProjectCategoryID
            let alreadyLocked = updated[idx].isProjectCategoryLocked
            if previousID == categoryID && (!manual || alreadyLocked) {
                continue
            }
            let previousName = categoryDisplayName(previousID)
            updated[idx].selectProjectCategory(categoryID, manual: manual)
            updated[idx].updated = now
            modified = true
            if !editingThroughAssistant {
                updated[idx].dreamManaged = nil
                if manual {
                    var locked = updated[idx].userLockedFields ?? []
                    if !locked.contains("projectCategoryID") { locked.append("projectCategoryID") }
                    updated[idx].userLockedFields = locked
                }
                updated[idx].appendChange(
                    MemoryChangeEntry(
                        at: now,
                        kind: .reclassified,
                        actor: .user,
                        summary: "修改分类：\(previousName) → \(targetName)",
                        before: previousName,
                        after: targetName
                    )
                )
                pending.append(
                    PendingMemoryChange(
                        recordID: updated[idx].id,
                        title: updated[idx].title,
                        category: updated[idx].category,
                        actionKind: .reclassified,
                        at: now,
                        beforeSummary: previousName,
                        afterSummary: targetName
                    )
                )
            }
        }

        guard modified else { return true }
        guard commit(updated) else { return false }
        for change in pending { enqueuePendingChange(change) }
        return true
    }

    // The other card's log and pending edit can outlive this edge, and may
    // participate in an unrelated model run. Never copy protected titles there.
    private static func linkLabel(_ row: MemoryRecord) -> String {
        row.isPrivate || !row.sourceReferences.isEmpty ? row.category.name(false) : row.title
    }

    @discardableResult
    func addLink(between a: UUID, and b: UUID) -> Bool {
        guard a != b else { return false }
        guard let idxA = allRecords.firstIndex(where: { $0.id == a && !$0.isFrozen }),
              let idxB = allRecords.firstIndex(where: { $0.id == b && !$0.isFrozen })
        else { return false }

        var updated = allRecords
        let needA = !updated[idxA].links.contains(b)
        let needB = !updated[idxB].links.contains(a)
        guard needA || needB else { return true }

        let now = Date()
        let titleA = Self.linkLabel(updated[idxA])
        let titleB = Self.linkLabel(updated[idxB])
        if needA {
            updated[idxA].links.append(b)
            updated[idxA].updated = now
            if !editingThroughAssistant {
                updated[idxA].dreamManaged = nil
                updated[idxA].appendChange(
                    MemoryChangeEntry(
                        at: now,
                        kind: .linked,
                        actor: .user,
                        summary: "添加关联：\(titleB)",
                        after: titleB
                    )
                )
            }
        }
        if needB {
            updated[idxB].links.append(a)
            updated[idxB].updated = now
            if !editingThroughAssistant {
                updated[idxB].dreamManaged = nil
                updated[idxB].appendChange(
                    MemoryChangeEntry(
                        at: now,
                        kind: .linked,
                        actor: .user,
                        summary: "添加关联：\(titleA)",
                        after: titleA
                    )
                )
            }
        }

        guard commit(updated) else { return false }
        if !editingThroughAssistant {
            enqueuePendingChange(
                PendingMemoryChange(
                    recordID: a,
                    title: updated[idxA].title,
                    category: updated[idxA].category,
                    actionKind: .linked,
                    at: now,
                    afterSummary: "添加关联：\(titleB)"
                )
            )
        }
        return true
    }

    @discardableResult
    func removeLink(between a: UUID, and b: UUID) -> Bool {
        guard a != b else { return false }
        guard let idxA = allRecords.firstIndex(where: { $0.id == a && !$0.isFrozen }),
              let idxB = allRecords.firstIndex(where: { $0.id == b && !$0.isFrozen })
        else { return false }

        var updated = allRecords
        let hasA = updated[idxA].links.contains(b)
        let hasB = updated[idxB].links.contains(a)
        guard hasA || hasB else { return false }

        let now = Date()
        let titleA = Self.linkLabel(updated[idxA])
        let titleB = Self.linkLabel(updated[idxB])
        if hasA {
            updated[idxA].links.removeAll { $0 == b }
            updated[idxA].updated = now
            if !editingThroughAssistant {
                updated[idxA].dreamManaged = nil
                updated[idxA].appendChange(
                    MemoryChangeEntry(
                        at: now,
                        kind: .linked,
                        actor: .user,
                        summary: "移除关联：\(titleB)",
                        before: titleB
                    )
                )
            }
        }
        if hasB {
            updated[idxB].links.removeAll { $0 == a }
            updated[idxB].updated = now
            if !editingThroughAssistant {
                updated[idxB].dreamManaged = nil
                updated[idxB].appendChange(
                    MemoryChangeEntry(
                        at: now,
                        kind: .linked,
                        actor: .user,
                        summary: "移除关联：\(titleA)",
                        before: titleA
                    )
                )
            }
        }

        guard commit(updated) else { return false }
        if !editingThroughAssistant {
            enqueuePendingChange(
                PendingMemoryChange(
                    recordID: a,
                    title: updated[idxA].title,
                    category: updated[idxA].category,
                    actionKind: .linked,
                    at: now,
                    beforeSummary: "移除关联：\(titleB)"
                )
            )
        }
        return true
    }

    func upsertSectorOverview(_ sector: IndustrySector) {
        let key = sector.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var copy = sector
        copy.name = key
        assets.customSectors[key] = copy
        persistAssets()
    }

    func clearPendingChanges(upTo cutoff: Date? = nil, processedRecordIDs: Set<UUID>? = nil) {
        guard !assets.pendingChanges.isEmpty else { return }
        let beforeCount = assets.pendingChanges.count
        if cutoff == nil && processedRecordIDs == nil {
            assets.pendingChanges.removeAll()
        } else {
            assets.pendingChanges.removeAll { item in
                let timeMatches = cutoff.map { item.at <= $0 } ?? true
                let recordMatches: Bool
                if let ids = processedRecordIDs {
                    recordMatches = item.recordID.map { ids.contains($0) } ?? false
                } else {
                    recordMatches = true
                }
                return timeMatches && recordMatches
            }
        }
        if assets.pendingChanges.count != beforeCount {
            persistAssets()
        }
    }

    func clearPendingChanges(ids: Set<UUID>) {
        guard !ids.isEmpty, !assets.pendingChanges.isEmpty else { return }
        let beforeCount = assets.pendingChanges.count
        assets.pendingChanges.removeAll { ids.contains($0.id) }
        if assets.pendingChanges.count != beforeCount {
            persistAssets()
        }
    }

    func clearRepairPendingChanges(refs: Set<String>) {
        let normalizedRefs = Set(refs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        guard !normalizedRefs.isEmpty, !assets.pendingChanges.isEmpty else { return }
        let beforeCount = assets.pendingChanges.count
        assets.pendingChanges.removeAll { item in
            guard item.actionKind == .repairNeeded,
                  let ref = item.sourceRef?.trimmingCharacters(in: .whitespacesAndNewlines)
            else { return false }
            return normalizedRefs.contains(ref)
        }
        if assets.pendingChanges.count != beforeCount {
            persistAssets()
        }
    }

    @discardableResult
    func enqueuePendingChange(_ change: PendingMemoryChange) -> Bool {
        if let recordID = change.recordID,
           let idx = assets.pendingChanges.firstIndex(where: {
               $0.recordID == recordID && $0.actionKind == change.actionKind
           })
        {
            var merged = assets.pendingChanges[idx]
            merged.title = change.title
            merged.category = change.category ?? merged.category
            merged.at = max(merged.at, change.at)
            // Consecutive edits can describe different fields of the same record.
            if merged.actionKind == .contentEdited, change.beforeSummary != nil || change.afterSummary != nil {
                if merged.afterSummary != change.beforeSummary { merged.beforeSummary = change.beforeSummary }
                merged.afterSummary = change.afterSummary
            } else {
                if merged.beforeSummary == nil { merged.beforeSummary = change.beforeSummary }
                if let after = change.afterSummary { merged.afterSummary = after }
            }
            if let ref = change.sourceRef {
                merged.sourceRef = ref
            }
            assets.pendingChanges.remove(at: idx)
            assets.pendingChanges.insert(merged, at: 0)
        } else if change.recordID == nil, let ref = change.sourceRef,
                  let idx = assets.pendingChanges.firstIndex(where: {
                      $0.recordID == nil && $0.actionKind == change.actionKind && $0.sourceRef == ref
                  })
        {
            var merged = assets.pendingChanges[idx]
            merged.title = change.title
            merged.at = max(merged.at, change.at)
            if merged.beforeSummary == nil { merged.beforeSummary = change.beforeSummary }
            if let after = change.afterSummary { merged.afterSummary = after }
            assets.pendingChanges.remove(at: idx)
            assets.pendingChanges.insert(merged, at: 0)
        } else {
            assets.pendingChanges.insert(change, at: 0)
        }
        if assets.pendingChanges.count > 500 {
            assets.pendingChanges = Array(assets.pendingChanges.prefix(500))
        }
        return persistAssets()
    }

    private static func isASCIIAlphanumeric(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (48...57).contains(v) || (65...90).contains(v) || (97...122).contains(v)
    }

    private static func keywordMatches(_ rawKeyword: String, in haystack: String) -> Bool {
        let token = rawKeyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !token.isEmpty else { return false }
        let isShortASCII = token.utf8.allSatisfy { $0 < 0x80 } && token.count <= 3
        guard isShortASCII else { return haystack.contains(token) }

        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: token, range: searchStart..<haystack.endIndex)
        {
            let beforeOK: Bool
            if range.lowerBound == haystack.startIndex {
                beforeOK = true
            } else {
                beforeOK = !isASCIIAlphanumeric(haystack[haystack.index(before: range.lowerBound)])
            }
            let afterOK: Bool
            if range.upperBound == haystack.endIndex {
                afterOK = true
            } else {
                afterOK = !isASCIIAlphanumeric(haystack[range.upperBound])
            }
            if beforeOK && afterOK { return true }
            searchStart = haystack.index(after: range.lowerBound)
        }
        return false
    }

    /// Deterministic PDF p.4 custom category matcher for unclassified projects without manual locks.
    /// Returns matched categoryID only when unambiguous (exactly 1 match); nil on 0 or >=2 (conflict -> keep as-is).
    func matchCustomProjectCategory(for record: MemoryRecord, seeds: [MemoryRecord]? = nil) -> String? {
        guard record.category == .projects,
              !record.isProjectCategoryLocked,
              record.resolvedProjectCategoryID == ProjectCategory.unclassifiedID
        else {
            return nil
        }

        let customCategories = projectCategories.filter { !$0.isSystem }
        guard !customCategories.isEmpty else { return nil }

        let haystack = [
            record.title,
            record.resolvedSector,
            record.body,
            record.projectProfile?.summary,
            record.projectProfile?.background,
            record.projectProfile?.productTech,
            record.projectProfile?.marketCompetition,
        ]
        .compactMap { $0 }
        .joined(separator: "\n")
        .lowercased()

        let recordSector = record.resolvedSector?.lowercased()

        var manualSectorsByCategory: [String: Set<String>] = [:]
        if recordSector != nil {
            for existing in seeds ?? modelRecords where existing.category == .projects && !existing.isPrivate
                && existing.id != record.id
                && existing.isProjectCategoryLocked
            {
                if let sector = existing.resolvedSector?.lowercased() {
                    manualSectorsByCategory[existing.resolvedProjectCategoryID, default: []].insert(sector)
                }
            }
        }

        var matches: [String] = []
        if let recordSector,
           manualSectorsByCategory[ProjectCategory.investmentID]?.contains(recordSector) == true
        {
            matches.append(ProjectCategory.investmentID)
        }
        for category in customCategories {
            let keywordHit = category.keywords.contains { Self.keywordMatches($0, in: haystack) }
            let sectorHit = recordSector.map { sector in
                manualSectorsByCategory[category.id]?.contains(sector) == true
            } ?? false
            if keywordHit || sectorHit {
                matches.append(category.id)
            }
        }

        guard matches.count == 1, matches[0] != ProjectCategory.investmentID else { return nil }
        return matches[0]
    }

    /// Deterministic source display label for stats/recent memory cards.
    nonisolated static func sourceDisplayName(_ rawSource: String, english: Bool) -> String {
        let trimmed = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return english ? "Manual" : "手动记录" }

        if trimmed.hasPrefix("Dreaming · ") {
            var resolved = Set<String>()
            for match in trimmed.matches(of: #/([a-z0-9_:-]+)#[0-9a-f]{24}\b/#) {
                resolved.insert(sourceDisplayName(String(match.1), english: english))
            }
            if resolved.count == 1, let only = resolved.first {
                return only
            }
            return "Dreaming"
        }
        if trimmed.hasPrefix("Just Press Record · ") {
            return english ? "Just Press Record" : "录音"
        }

        let head: String
        if let hash = trimmed.firstIndex(of: "#") {
            head = String(trimmed[..<hash])
        } else {
            head = trimmed
        }
        let loweredHead = head.lowercased()
        let baseHead = loweredHead.firstIndex(of: ":").map { String(loweredHead[..<$0]) } ?? loweredHead
        let provider = ConnectorAccount.provider(baseHead)

        switch provider {
        case "feishu", "lark", "飞书": return english ? "Feishu" : "飞书"
        case "wechat", "wechat-export", "微信": return english ? "WeChat" : "微信"
        case "wecom", "企业微信": return english ? "WeCom" : "企业微信"
        case "materials", "material", "local-files", "local_files", "local", "本地文件", "资料库":
            return english ? "Local Files" : "本地文件"
        case "gmail": return "Gmail"
        case "imap", "eml", "email", "mail", "邮件", "邮箱", "其他邮箱", "本地邮件":
            return english ? "Email" : "邮件"
        case "calendar", "日历": return english ? "Calendar" : "日历"
        case "notion": return "Notion"
        case "github": return "GitHub"
        case "just-press-record", "recording", "audio", "录音", "语音录音":
            return english ? "Just Press Record" : "录音"
        case "jarvis-pulse", "pulse", "jarvis pulse": return "MemoraX Work · Apple Watch"
        case "messages", "imessage", "信息": return english ? "Messages" : "信息"
        case "whatsapp": return "WhatsApp"
        case "browser", "safari", "chrome", "浏览器": return english ? "Browser" : "浏览器"
        case "zoom": return "Zoom"
        case "tencent-meeting", "腾讯会议": return english ? "Tencent Meeting" : "腾讯会议"
        case "x", "twitter": return "X"
        case "slack": return "Slack"
        case "linear": return "Linear"
        case "ms-teams", "teams": return "Microsoft Teams"
        case "google-workspace": return "Google Workspace"
        case "codex": return "Codex"
        case "codex-remote": return english ? "Remote Codex" : "远程 Codex"
        case "claude": return "Claude"
        case "antigravity": return "Antigravity"
        case "orca": return "Orca"
        case "usage": return english ? "App Usage" : "应用使用"
        case "jarvis", "jarvis 对话", "jarvis chat", "memorax work", "memorax work 对话", "memorax work chat":
            return english ? "MemoraX Work Chat" : "MemoraX Work 对话"
        case "jarvis · to-do", "memorax work · to-do": return MemoryRecord.todoSource
        case "todos", "done", "待办": return english ? "To-Dos" : "待办"
        case "notes", "笔记": return english ? "Notes" : "笔记"
        case "dreaming": return "Dreaming"
        case "manual", "user", "手动", "手动记录", "手动补充": return english ? "Manual" : "手动记录"
        case "sample", "演示资料": return english ? "Sample" : "演示资料"
        default:
            if let catalog = ConnectorInfo.catalog.first(where: { $0.id == provider }) {
                return catalog.title(english)
            }
            if let sep = trimmed.range(of: " · ") {
                let first = String(trimmed[..<sep.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !first.isEmpty { return first }
            }
            return trimmed
        }
    }

    /// Deterministic 7-day new memory counts [(dayStart, label, count)].
    func sevenDayNewCounts(endingOn now: Date, calendar: Calendar = .current) -> [(date: Date, label: String, count: Int)] {
        let endDay = calendar.startOfDay(for: now)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "M/d"

        var countsByDay: [Date: Int] = [:]
        for record in records {
            let day = calendar.startOfDay(for: record.effectiveCreatedAt)
            countsByDay[day, default: 0] += 1
        }

        return (0..<7).reversed().compactMap { offset -> (date: Date, label: String, count: Int)? in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: endDay) else { return nil }
            let start = calendar.startOfDay(for: day)
            return (date: start, label: formatter.string(from: start), count: countsByDay[start, default: 0])
        }
    }

    /// Deterministic source distribution [(sourceLabel, count)] sorted descending.
    func sourceDistribution(english: Bool) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for record in records {
            var labels = Set<String>()
            if let quotes = record.evidenceQuotes, !quotes.isEmpty {
                for quote in quotes {
                    labels.insert(Self.sourceDisplayName(quote.source, english: english))
                }
            } else if let trail = record.evidenceTrail, !trail.isEmpty {
                for token in trail {
                    if let hash = token.firstIndex(of: "#") {
                        labels.insert(Self.sourceDisplayName(String(token[..<hash]), english: english))
                    }
                }
                if labels.isEmpty {
                    labels.insert(Self.sourceDisplayName(record.source, english: english))
                }
            } else {
                labels.insert(Self.sourceDisplayName(record.source, english: english))
            }
            for label in labels {
                counts[label, default: 0] += 1
            }
        }
        return counts
            .map { (name: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                lhs.count == rhs.count ? lhs.name < rhs.name : lhs.count > rhs.count
            }
    }

    /// Deterministic top projects by linked memory count [(project, count)] sorted descending.
    func linkedCountsByProject() -> [(project: MemoryRecord, count: Int)] {
        let active = records
        let activeIDs = Set(active.map(\.id))
        var neighbors: [UUID: Set<UUID>] = [:]
        for row in active {
            for target in row.links where target != row.id && activeIDs.contains(target) {
                neighbors[row.id, default: []].insert(target)
                neighbors[target, default: []].insert(row.id)
            }
        }
        return active
            .filter { $0.category == .projects }
            .map { (project: $0, count: neighbors[$0.id]?.count ?? 0) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                if lhs.project.updated != rhs.project.updated { return lhs.project.updated > rhs.project.updated }
                return lhs.project.title < rhs.project.title
            }
    }

    /// Deterministic top viewed memories [(record, views)] sorted descending.
    func mostViewedMemories(limit: Int = 5) -> [(record: MemoryRecord, views: Int)] {
        guard limit > 0 else { return [] }
        let viewCounts = assets.usage.viewCountsByRecord
        return records
            .compactMap { record -> (record: MemoryRecord, views: Int)? in
                let views = viewCounts[record.id.uuidString] ?? 0
                return views > 0 ? (record: record, views: views) : nil
            }
            .sorted { lhs, rhs in
                if lhs.views != rhs.views { return lhs.views > rhs.views }
                if lhs.record.updated != rhs.record.updated { return lhs.record.updated > rhs.record.updated }
                return lhs.record.id.uuidString < rhs.record.id.uuidString
            }
            .prefix(limit)
            .map { $0 }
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
                    source: pair("演示资料", "Sample"), state: state,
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
            .knowledge, pair("周末城市漫步", "Weekend city walks"),
            pair(
                "沿江步道到旧仓库，带相机和便携录音笔。",
                "Follow the river path to the old warehouse. Pack a camera and a field recorder."), 0, [1, 5])
        rows[11].isPrivate = true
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
        rows[8].sector = pair("城市影像策展", "Urban Photography Curation")
        rows[8].projectProfile = ProjectMemoryProfile(
            summary: pair(
                "春季影像展，已选定六组作品，当前推进展场动线与入口设计确认。",
                "Spring photography exhibition with six sets selected, currently finalizing venue flow and entrance design."
            ),
            background: pair(
                "联合策展人、摄影师与设备工程师筹备的春季专题影像展。",
                "Spring photography exhibition co-organized with curators, photographers, and prototype engineers."
            )
        )
        rows[12].sector = pair("社区独立出版", "Community Zine Publishing")
        rows[12].projectProfile = ProjectMemoryProfile(
            summary: pair(
                "以沿江街区口述史与老照片为核心素材筹备第一期小志。",
                "First zine issue pairing waterfront neighborhood oral histories with archival photographs."
            )
        )
        rows[9].importance = 2
        rows[10].importance = 2
        rows[13].importance = 1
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
