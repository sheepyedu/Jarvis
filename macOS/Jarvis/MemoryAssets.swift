import Darwin
import Foundation
import SwiftUI

/// 9 strict investment lifecycle stages (PDF p.7).
enum InvestmentStage: String, Codable, CaseIterable, Identifiable, Sendable {
    case industryResearch      // 行业调研
    case initialScreening      // 项目初筛
    case projectResearch       // 项目调研
    case dueDiligence          // 尽职调查
    case icMeeting             // 上会
    case investmentDecision    // 投决
    case closing               // 交割
    case postInvestment        // 投后管理
    case exit                  // 退出

    var id: String { rawValue }

    func label(_ english: Bool) -> String {
        switch self {
        case .industryResearch: return english ? "Industry Research" : "行业调研"
        case .initialScreening: return english ? "Initial Screening" : "项目初筛"
        case .projectResearch: return english ? "Project Research" : "项目调研"
        case .dueDiligence: return english ? "Due Diligence" : "尽职调查"
        case .icMeeting: return english ? "IC Meeting" : "上会"
        case .investmentDecision: return english ? "Investment Decision" : "投决"
        case .closing: return english ? "Closing" : "交割"
        case .postInvestment: return english ? "Post-Investment" : "投后管理"
        case .exit: return english ? "Exit" : "退出"
        }
    }

    var color: Color {
        switch self {
        case .industryResearch: return .cyan
        case .initialScreening: return .teal
        case .projectResearch: return .blue
        case .dueDiligence: return .indigo
        case .icMeeting: return .purple
        case .investmentDecision: return .orange
        case .closing: return .mint
        case .postInvestment: return .green
        case .exit: return .secondary
        }
    }

    /// Accepts either rawValue or Chinese/English display label for forgiving LLM parsing.
    static func parse(_ raw: String) -> InvestmentStage? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = Self(rawValue: trimmed) { return exact }

        let lowered = trimmed.lowercased()
        let compact = lowered.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")

        for stage in Self.allCases {
            if lowered == stage.rawValue.lowercased()
                || trimmed == stage.label(false)
                || lowered == stage.label(true).lowercased()
                || compact == stage.rawValue.lowercased()
                || compact == stage.label(true).lowercased()
                    .replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "-", with: "")
            {
                return stage
            }
        }

        switch compact {
        case "行业调研", "行业研究", "sectorresearch":
            return .industryResearch
        case "项目初筛", "初筛", "screening":
            return .initialScreening
        case "项目调研", "项目研究", "调研", "research":
            return .projectResearch
        case "尽职调查", "尽调", "dd":
            return .dueDiligence
        case "上会", "投委会", "立项上会", "ic", "investmentcommittee":
            return .icMeeting
        case "投决", "投资决策", "投决会", "decision":
            return .investmentDecision
        case "交割", "打款交割", "签约交割", "settlement":
            return .closing
        case "投后管理", "投后", "portfolio", "portfoliomanagement", "postinvestmentmanagement":
            return .postInvestment
        case "退出", "项目退出", "exited":
            return .exit
        default:
            return nil
        }
    }
}

/// Hard epistemic stratification (MemoraX V4.0 + PDF p.3/p.5/p.8).
enum MemoryEpistemicKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case fact        // 事实
    case inference   // 推断
    case preference  // 偏好
    case opinion     // 观点

    var id: String { rawValue }

    func label(_ english: Bool) -> String {
        switch self {
        case .fact: return english ? "Fact" : "事实"
        case .inference: return english ? "Inference" : "推断"
        case .preference: return english ? "Preference" : "偏好"
        case .opinion: return english ? "Opinion" : "观点"
        }
    }

    var color: Color {
        switch self {
        case .fact: return .blue
        case .inference: return .orange
        case .preference: return .pink
        case .opinion: return .purple
        }
    }

    static func parse(_ raw: String) -> MemoryEpistemicKind? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = Self(rawValue: trimmed) { return exact }

        let lowered = trimmed.lowercased()
        let compact = lowered.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")

        for kind in Self.allCases {
            if lowered == kind.rawValue.lowercased()
                || trimmed == kind.label(false)
                || lowered == kind.label(true).lowercased()
            {
                return kind
            }
        }

        switch compact {
        case "fact", "facts", "factual", "事实", "客观事实":
            return .fact
        case "inference", "inferences", "inferred", "推断", "推理", "推测":
            return .inference
        case "preference", "preferences", "偏好", "喜好":
            return .preference
        case "opinion", "opinions", "view", "viewpoint", "观点", "看法", "判断":
            return .opinion
        default:
            return nil
        }
    }
}

/// Verbatim provenance quote ("来源与依据", PDF p.7-8).
struct MemoryEvidenceQuote: Codable, Equatable, Identifiable, Sendable {
    var id: String = UUID().uuidString     // stable hash or UUID string
    var source: String                     // e.g. "飞书", "本地文件", "materials", "feishu"
    var title: String                      // human-readable source title e.g. "星原科技 BP.pdf"
    var location: String? = nil            // e.g. "第 4 页" or "L12-L18"
    var quote: String                      // exact verbatim excerpt (bounded <= 400 chars)
    var ref: String? = nil                 // opaque DreamEvidence ref if available
    var at: Date? = nil

    enum CodingKeys: String, CodingKey {
        case id, source, title, location, quote, ref, at
    }
}

extension MemoryEvidenceQuote {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        location = try c.decodeIfPresent(String.self, forKey: .location)
        quote = try c.decodeIfPresent(String.self, forKey: .quote) ?? ""
        ref = try c.decodeIfPresent(String.self, forKey: .ref)
        at = try c.decodeIfPresent(Date.self, forKey: .at)
    }
}

/// Timestamped field/status/content audit trail ("变更记录", PDF p.7-8).
struct MemoryChangeEntry: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case created, updated, statusChanged, reclassified, linked, superseded, merged

        func label(_ english: Bool) -> String {
            switch self {
            case .created: return english ? "Created" : "新建记忆"
            case .updated: return english ? "Updated" : "更新内容"
            case .statusChanged: return english ? "Status changed" : "变更状态"
            case .reclassified: return english ? "Reclassified" : "修改分类"
            case .linked: return english ? "Links updated" : "更新关联"
            case .superseded: return english ? "Superseded" : "被替代"
            case .merged: return english ? "Merged" : "合并记录"
            }
        }
    }

    enum Actor: String, Codable, Sendable {
        case user, dreaming

        func label(_ english: Bool) -> String {
            switch self {
            case .user: return english ? "Manual edit" : "手动编辑"
            case .dreaming: return english ? "Dreaming" : "Dreaming 整理"
            }
        }
    }

    var id: UUID = UUID()
    var at: Date = Date()
    var kind: Kind
    var actor: Actor
    var summary: String          // concise human-readable description
    var before: String? = nil    // optional previous value snippet
    var after: String? = nil     // optional new value snippet
    var source: String? = nil    // optional source/citation label

    enum CodingKeys: String, CodingKey {
        case id, at, kind, actor, summary, before, after, source
    }
}

extension MemoryChangeEntry {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        at = try c.decodeIfPresent(Date.self, forKey: .at) ?? Date()
        kind = try c.decode(Kind.self, forKey: .kind)
        actor = try c.decode(Actor.self, forKey: .actor)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        before = try c.decodeIfPresent(String.self, forKey: .before)
        after = try c.decodeIfPresent(String.self, forKey: .after)
        source = try c.decodeIfPresent(String.self, forKey: .source)
    }
}

/// Structured open investor question on a project ("关注问题", PDF p.7-8).
struct ProjectKeyQuestion: Codable, Equatable, Identifiable, Sendable {
    var id: String = UUID().uuidString
    var question: String
    var suggestedAction: String? = nil
    var source: String? = nil
    var linkedTodoID: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case id, question, suggestedAction, source, linkedTodoID
    }
}

extension ProjectKeyQuestion {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        question = try c.decode(String.self, forKey: .question)
        suggestedAction = try c.decodeIfPresent(String.self, forKey: .suggestedAction)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        linkedTodoID = try c.decodeIfPresent(UUID.self, forKey: .linkedTodoID)
    }
}

/// Structured project sections (PDF p.7-8). All fields optional; empty fields are omitted in UI.
struct ProjectMemoryProfile: Codable, Equatable, Sendable {
    var summary: String? = nil                 // 记忆综述 (<= 200 chars)
    var background: String? = nil              // 项目背景
    var productTech: String? = nil             // 产品技术 (<= 100 chars)
    var marketCompetition: String? = nil       // 市场竞争
    var keyQuestions: [ProjectKeyQuestion]? = nil // 关注问题

    var isEmpty: Bool {
        let texts = [summary, background, productTech, marketCompetition]
        let hasText = texts.contains { value in
            guard let value else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let hasQuestions = !(keyQuestions?.isEmpty ?? true)
        return !hasText && !hasQuestions
    }

    enum CodingKeys: String, CodingKey {
        case summary, background, productTech, marketCompetition, keyQuestions
    }
}

extension ProjectMemoryProfile {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        background = try c.decodeIfPresent(String.self, forKey: .background)
        productTech = try c.decodeIfPresent(String.self, forKey: .productTech)
        marketCompetition = try c.decodeIfPresent(String.self, forKey: .marketCompetition)
        keyQuestions = try c.decodeIfPresent([ProjectKeyQuestion].self, forKey: .keyQuestions)
    }
}

/// System & user-defined project category ("项目分类", PDF p.4-5).
struct ProjectCategory: Codable, Equatable, Identifiable, Sendable {
    static let investmentID = "investment"
    static let unclassifiedID = "unclassified"

    var id: String                       // "investment", "unclassified", or UUID string
    var name: String                     // e.g. "投资项目", "投研工具", "未分类项目"
    var englishName: String? = nil       // optional English display name
    var keywords: [String] = []          // comma-separated user keywords for next Dreaming auto-match
    var isSystem: Bool = false
    var createdAt: Date = Date()

    func displayName(_ english: Bool) -> String {
        if english {
            if let englishName, !englishName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return englishName
            }
            if id == Self.investmentID { return "Investments" }
            if id == Self.unclassifiedID { return "Unclassified" }
        }
        return name
    }

    static var builtIn: [ProjectCategory] {
        [
            ProjectCategory(
                id: investmentID,
                name: "投资项目",
                englishName: "Investments",
                keywords: [],
                isSystem: true,
                createdAt: Date(timeIntervalSince1970: 0)
            ),
            ProjectCategory(
                id: unclassifiedID,
                name: "未分类项目",
                englishName: "Unclassified",
                keywords: [],
                isSystem: true,
                createdAt: Date(timeIntervalSince1970: 0)
            ),
        ]
    }

    /// Guarantees investment first, custom categories middle (deduplicated), unclassified last.
    static func normalized(_ list: [ProjectCategory]) -> [ProjectCategory] {
        var investment = builtIn[0]
        var unclassified = builtIn[1]
        var custom: [ProjectCategory] = []
        var seen = Set<String>([investmentID, unclassifiedID])

        for item in list {
            if item.id == investmentID {
                var copy = item
                copy.isSystem = true
                if copy.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    copy.name = builtIn[0].name
                }
                if copy.englishName == nil { copy.englishName = builtIn[0].englishName }
                investment = copy
            } else if item.id == unclassifiedID {
                var copy = item
                copy.isSystem = true
                if copy.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    copy.name = builtIn[1].name
                }
                if copy.englishName == nil { copy.englishName = builtIn[1].englishName }
                unclassified = copy
            } else {
                let id = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, !name.isEmpty, seen.insert(id).inserted else { continue }
                var copy = item
                copy.id = id
                copy.name = name
                copy.isSystem = false
                custom.append(copy)
            }
        }
        return [investment] + custom + [unclassified]
    }

    enum CodingKeys: String, CodingKey {
        case id, name, englishName, keywords, isSystem, createdAt
    }
}

extension ProjectCategory {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        englishName = try c.decodeIfPresent(String.self, forKey: .englishName)
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        isSystem = try c.decodeIfPresent(Bool.self, forKey: .isSystem)
            ?? (id == Self.investmentID || id == Self.unclassifiedID)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
    }
}

/// Fine-grained industry sub-sector synthesis ("行业综述", PDF p.5-6).
struct IndustrySector: Codable, Equatable, Identifiable, Sendable {
    var id: String { name }
    var name: String                     // specific sub-sector e.g. "工业机器人", NEVER broad umbrella
    var overview: String                 // <= 200 chars multi-dimensional synthesis
    var updatedAt: Date = Date()
    var evidenceRefs: [String] = []
    var sources: [String] = []

    enum CodingKeys: String, CodingKey {
        case name, overview, updatedAt, evidenceRefs, sources
    }
}

extension IndustrySector {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        overview = try c.decodeIfPresent(String.self, forKey: .overview) ?? ""
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        evidenceRefs = try c.decodeIfPresent([String].self, forKey: .evidenceRefs) ?? []
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? []
    }
}

/// Structured key event inside 今日综述 (PDF p.2-3).
struct DailyKeyEvent: Codable, Equatable, Identifiable, Sendable {
    var id: String = UUID().uuidString
    var at: Date
    var title: String
    var detail: String
    var projectTitle: String? = nil
    var projectID: UUID? = nil
    var epistemicKind: MemoryEpistemicKind = .fact
    var refs: [String] = []
    var sources: [String] = []
    var recordID: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case id, at, title, detail, projectTitle, projectID, epistemicKind, refs, sources, recordID
    }
}

extension DailyKeyEvent {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        at = try c.decodeIfPresent(Date.self, forKey: .at) ?? Date()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        projectTitle = try c.decodeIfPresent(String.self, forKey: .projectTitle)
        projectID = try c.decodeIfPresent(UUID.self, forKey: .projectID)
        epistemicKind = try c.decodeIfPresent(MemoryEpistemicKind.self, forKey: .epistemicKind) ?? .fact
        refs = try c.decodeIfPresent([String].self, forKey: .refs) ?? []
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? []
        recordID = try c.decodeIfPresent(UUID.self, forKey: .recordID)
    }
}

/// Daily memory overview synthesis ("今日综述", PDF p.2).
struct DailyMemoryDigest: Codable, Equatable, Sendable {
    var day: String                      // "yyyy-MM-dd"
    var generatedAt: Date = Date()
    var summary: String                  // <= 300 chars, omit absent content, never pad
    var highlightedProjects: [String] = [] // project titles to render as clickable blue links
    var keyEvents: [DailyKeyEvent] = []
    var newMemoryCount: Int = 0

    enum CodingKeys: String, CodingKey {
        case day, generatedAt, summary, highlightedProjects, keyEvents, newMemoryCount
    }
}

extension DailyMemoryDigest {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(String.self, forKey: .day)
        generatedAt = try c.decodeIfPresent(Date.self, forKey: .generatedAt) ?? Date()
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        highlightedProjects = try c.decodeIfPresent([String].self, forKey: .highlightedProjects) ?? []
        keyEvents = try c.decodeIfPresent([DailyKeyEvent].self, forKey: .keyEvents) ?? []
        newMemoryCount = try c.decodeIfPresent(Int.self, forKey: .newMemoryCount) ?? 0
    }
}

/// Weekly memory synthesis ("周报历史", PDF p.2-3).
struct WeeklyMemoryDigest: Codable, Equatable, Identifiable, Sendable {
    var id: String { weekStart + "_" + weekEnd }
    var weekStart: String                // "yyyy-MM-dd" (Monday)
    var weekEnd: String                  // "yyyy-MM-dd" (Sunday)
    var generatedAt: Date = Date()
    var summary: String                  // <= 300 chars
    var followUps: [String] = []         // "跟进事项" bullet list
    var newMemoryCount: Int = 0

    func markdown(_ english: Bool) -> String {
        var sections: [String] = []
        let heading = english
            ? "# Weekly Memory Digest (\(weekStart) – \(weekEnd))"
            : "# 周报汇总（\(weekStart) ~ \(weekEnd)）"
        sections.append(heading)

        let countLine = english
            ? "- New memories: \(newMemoryCount)"
            : "- 新增记忆：\(newMemoryCount) 条"
        sections.append(countLine)

        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSummary.isEmpty {
            let title = english ? "## Summary" : "## 本周综述"
            sections.append("\(title)\n\n\(trimmedSummary)")
        }

        let cleanedFollowUps = followUps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanedFollowUps.isEmpty {
            let title = english ? "## Follow-ups" : "## 跟进事项"
            let bullets = cleanedFollowUps.map { "- \($0)" }.joined(separator: "\n")
            sections.append("\(title)\n\n\(bullets)")
        }

        return sections.joined(separator: "\n\n") + "\n"
    }

    enum CodingKeys: String, CodingKey {
        case weekStart, weekEnd, generatedAt, summary, followUps, newMemoryCount
    }
}

extension WeeklyMemoryDigest {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weekStart = try c.decode(String.self, forKey: .weekStart)
        weekEnd = try c.decode(String.self, forKey: .weekEnd)
        generatedAt = try c.decodeIfPresent(Date.self, forKey: .generatedAt) ?? Date()
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        followUps = try c.decodeIfPresent([String].self, forKey: .followUps) ?? []
        newMemoryCount = try c.decodeIfPresent(Int.self, forKey: .newMemoryCount) ?? 0
    }
}

/// Pending user edit / collateral repair item ("待整理项", PDF p.3 + V4.0 repair_queue).
struct PendingMemoryChange: Codable, Equatable, Identifiable, Sendable {
    enum ActionKind: String, Codable, Sendable {
        case created        // 新建记忆
        case contentEdited  // 修改内容
        case statusUpdated  // 更新任务状态 / 更新状态
        case reclassified   // 修改分类
        case linked         // 更新关联
        case repairNeeded   // 撤权连带待复核 (V4.0 repair_queue)

        func label(_ english: Bool) -> String {
            switch self {
            case .created: return english ? "Created" : "新建记忆"
            case .contentEdited: return english ? "Content edited" : "修改内容"
            case .statusUpdated: return english ? "Status updated" : "更新状态"
            case .reclassified: return english ? "Reclassified" : "修改分类"
            case .linked: return english ? "Links updated" : "更新关联"
            case .repairNeeded: return english ? "Needs review" : "撤权待复核"
            }
        }

        var tint: Color {
            switch self {
            case .created: return .green
            case .contentEdited: return .blue
            case .statusUpdated: return .orange
            case .reclassified: return .purple
            case .linked: return .teal
            case .repairNeeded: return .red
            }
        }
    }

    var id: UUID = UUID()
    var recordID: UUID? = nil
    var title: String
    var category: MemoryCategory? = nil
    var actionKind: ActionKind
    var at: Date = Date()
    var beforeSummary: String? = nil
    var afterSummary: String? = nil
    var sourceRef: String? = nil               // set for repairNeeded

    enum CodingKeys: String, CodingKey {
        case id, recordID, title, category, actionKind, at, beforeSummary, afterSummary, sourceRef
    }
}

extension PendingMemoryChange {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        recordID = try c.decodeIfPresent(UUID.self, forKey: .recordID)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        category = try c.decodeIfPresent(MemoryCategory.self, forKey: .category)
        actionKind = try c.decode(ActionKind.self, forKey: .actionKind)
        at = try c.decodeIfPresent(Date.self, forKey: .at) ?? Date()
        beforeSummary = try c.decodeIfPresent(String.self, forKey: .beforeSummary)
        afterSummary = try c.decodeIfPresent(String.self, forKey: .afterSummary)
        sourceRef = try c.decodeIfPresent(String.self, forKey: .sourceRef)
    }
}

/// Usage metrics for "完整统计 -> 记忆使用情况" (PDF p.3-4).
struct MemoryUsageStats: Codable, Equatable, Sendable {
    var detailViews: Int = 0
    var chatAttachments: Int = 0
    var viewCountsByRecord: [String: Int] = [:] // UUID string -> view count
    var lastOrganizedAt: Date? = nil
    var organizeCount: Int = 0

    enum CodingKeys: String, CodingKey {
        case detailViews, chatAttachments, viewCountsByRecord, lastOrganizedAt, organizeCount
    }
}

extension MemoryUsageStats {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        detailViews = try c.decodeIfPresent(Int.self, forKey: .detailViews) ?? 0
        chatAttachments = try c.decodeIfPresent(Int.self, forKey: .chatAttachments) ?? 0
        viewCountsByRecord = try c.decodeIfPresent([String: Int].self, forKey: .viewCountsByRecord) ?? [:]
        lastOrganizedAt = try c.decodeIfPresent(Date.self, forKey: .lastOrganizedAt)
        organizeCount = try c.decodeIfPresent(Int.self, forKey: .organizeCount) ?? 0
    }
}

/// Persisted bundle in `memory/assets-v1.json`.
struct MemoryAssetsSnapshot: Codable, Equatable, Sendable {
    static let fileName = "assets-v1.json"
    private static let maxFileBytes = 64 * 1024 * 1024

    var projectCategories: [ProjectCategory] = ProjectCategory.builtIn
    var pendingChanges: [PendingMemoryChange] = []
    var usage: MemoryUsageStats = MemoryUsageStats()
    var customSectors: [String: IndustrySector] = [:]

    enum CodingKeys: String, CodingKey {
        case projectCategories, pendingChanges, usage, customSectors
    }

    func normalized() -> MemoryAssetsSnapshot {
        var copy = self
        copy.projectCategories = ProjectCategory.normalized(projectCategories)
        return copy
    }

    static func file(in memoryDir: URL) -> URL {
        memoryDir.appendingPathComponent(fileName)
    }

    /// Reads `<memoryDir>/assets-v1.json`, rejecting symlinks. Throws `CocoaError(.fileReadNoSuchFile)` if absent.
    static func read(from url: URL) throws -> MemoryAssetsSnapshot {
        let dir = url.deletingLastPathComponent()
        var dirInfo = stat()
        if lstat(dir.path, &dirInfo) == 0 {
            guard (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
                throw CocoaError(.fileReadNoPermission)
            }
        }
        var linkInfo = stat()
        if lstat(url.path, &linkInfo) != 0 {
            if errno == ENOENT {
                throw CocoaError(.fileReadNoSuchFile)
            }
            throw CocoaError(.fileReadUnknown)
        }
        guard (linkInfo.st_mode & S_IFMT) == S_IFREG else {
            throw CocoaError(.fileReadNoPermission)
        }

        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { throw CocoaError(.fileReadNoSuchFile) }
            throw CocoaError(.fileReadNoPermission)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }

        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= maxFileBytes
        else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let data = try handle.readToEnd() ?? Data()
        guard data.count == info.st_size else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONDecoder().decode(MemoryAssetsSnapshot.self, from: data).normalized()
    }

    /// Graceful loader: returns default snapshot on fresh launch (missing file) or invalid state.
    static func load(from url: URL) -> MemoryAssetsSnapshot {
        (try? read(from: url)) ?? MemoryAssetsSnapshot()
    }

    /// Atomic write to `<memoryDir>/assets-v1.json` with 0o600 permissions and symlink rejection.
    func save(to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        var dirInfo = stat()
        if lstat(dir.path, &dirInfo) == 0 {
            guard (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
                throw CocoaError(.fileWriteNoPermission)
            }
        } else if errno == ENOENT {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard lstat(dir.path, &dirInfo) == 0, (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
                throw CocoaError(.fileWriteNoPermission)
            }
        } else {
            throw CocoaError(.fileWriteNoPermission)
        }

        var existingInfo = stat()
        if lstat(url.path, &existingInfo) == 0 {
            guard (existingInfo.st_mode & S_IFMT) == S_IFREG else {
                throw CocoaError(.fileWriteNoPermission)
            }
        } else if errno != ENOENT {
            throw CocoaError(.fileWriteNoPermission)
        }

        let data = try JSONEncoder().encode(normalized())
        let temp = dir.appendingPathComponent(".assets-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: temp) }

        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            var writtenInfo = stat()
            guard fstat(fd, &writtenInfo) == 0,
                  (writtenInfo.st_mode & S_IFMT) == S_IFREG,
                  writtenInfo.st_size == data.count
            else {
                throw CocoaError(.fileWriteUnknown)
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        guard Darwin.rename(temp.path, url.path) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }

        let dirFD = Darwin.open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dirFD >= 0 {
            _ = Darwin.fsync(dirFD)
            Darwin.close(dirFD)
        }
    }
}

extension MemoryAssetsSnapshot {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projectCategories = try c.decodeIfPresent([ProjectCategory].self, forKey: .projectCategories)
            ?? ProjectCategory.builtIn
        pendingChanges = try c.decodeIfPresent([PendingMemoryChange].self, forKey: .pendingChanges) ?? []
        usage = try c.decodeIfPresent(MemoryUsageStats.self, forKey: .usage) ?? MemoryUsageStats()
        customSectors = try c.decodeIfPresent([String: IndustrySector].self, forKey: .customSectors) ?? [:]
    }
}
