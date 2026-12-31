import Foundation

public enum MobileWorkAgent: String, Codable, CaseIterable, Sendable {
    case codex, antigravity, claude, dsh
    public var title: String {
        switch self {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .claude: "Claude Code"
        case .dsh: "DSH"
        }
    }
}

public enum MobileAccessLevel: String, Codable, CaseIterable, Sendable {
    case readOnly, workspaceWrite, fullAccess
}

public struct MobileChatEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var user: Bool
    public var text: String
    public var time: Date
    public var contextCount: Int
    public var scope: String?
    public var tools: [String]?
    public var replaySample: Bool?
    public var provider: String?
    public var model: String?
    public var attachments: [String]?
    public var activity: JSONValue?
    public var workReceipts: [String]?
    public var guidance: Bool?
    public var team: JSONValue?
    public var goal: JSONValue?
    public var scheduleReceipts: [String]?
    public var failure: JSONValue?
    public var peer: JSONValue?
    public var voice: Bool?
    public var interrupted: Bool?
    public var seq: Int?

    public init(
        id: String = UUID().uuidString, user: Bool, text: String, time: Date = Date(), contextCount: Int = 0,
        scope: String? = nil, tools: [String]? = nil, replaySample: Bool? = nil, provider: String? = nil,
        model: String? = nil, attachments: [String]? = nil, activity: JSONValue? = nil, workReceipts: [String]? = nil,
        guidance: Bool? = nil, team: JSONValue? = nil, goal: JSONValue? = nil, scheduleReceipts: [String]? = nil,
        failure: JSONValue? = nil, peer: JSONValue? = nil, voice: Bool? = nil, interrupted: Bool? = nil, seq: Int? = nil
    ) {
        self.id = id
        self.user = user
        self.text = text
        self.time = time
        self.contextCount = contextCount
        self.scope = scope
        self.tools = tools
        self.replaySample = replaySample
        self.provider = provider
        self.model = model
        self.attachments = attachments
        self.activity = activity
        self.workReceipts = workReceipts
        self.guidance = guidance
        self.team = team
        self.goal = goal
        self.scheduleReceipts = scheduleReceipts
        self.failure = failure
        self.peer = peer
        self.voice = voice
        self.interrupted = interrupted
        self.seq = seq
    }

    enum CodingKeys: String, CodingKey {
        case id
        case user
        case text
        case time
        case contextCount = "context_count"
        case scope
        case tools
        case replaySample = "replay_sample"
        case provider
        case model
        case attachments
        case activity
        case workReceipts = "work_receipts"
        case guidance
        case team
        case goal
        case scheduleReceipts = "schedule_receipts"
        case failure
        case peer
        case voice
        case interrupted
        case seq
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        user = try c.decode(Bool.self, forKey: .user)
        text = try c.decode(String.self, forKey: .text)
        time = try c.decodeIfPresent(Date.self, forKey: .time) ?? Date()
        contextCount = try c.decodeIfPresent(Int.self, forKey: .contextCount) ?? 0
        scope = try c.decodeIfPresent(String.self, forKey: .scope)
        tools = try c.decodeIfPresent([String].self, forKey: .tools)
        replaySample = try c.decodeIfPresent(Bool.self, forKey: .replaySample)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        attachments = try c.decodeIfPresent([String].self, forKey: .attachments)
        activity = try c.decodeIfPresent(JSONValue.self, forKey: .activity)
        workReceipts = try c.decodeIfPresent([String].self, forKey: .workReceipts)
        guidance = try c.decodeIfPresent(Bool.self, forKey: .guidance)
        team = try c.decodeIfPresent(JSONValue.self, forKey: .team)
        goal = try c.decodeIfPresent(JSONValue.self, forKey: .goal)
        scheduleReceipts = try c.decodeIfPresent([String].self, forKey: .scheduleReceipts)
        failure = try c.decodeIfPresent(JSONValue.self, forKey: .failure)
        peer = try c.decodeIfPresent(JSONValue.self, forKey: .peer)
        voice = try c.decodeIfPresent(Bool.self, forKey: .voice)
        interrupted = try c.decodeIfPresent(Bool.self, forKey: .interrupted)
        seq = try c.decodeIfPresent(Int.self, forKey: .seq)
    }
}

public struct MobileChat: Codable, Equatable, Sendable, Identifiable {
    public var displayTitle: String {
        customTitle
            ?? (title.isEmpty
                ? String((entries.first?.text ?? "").prefix(54)).replacingOccurrences(of: "\n", with: " ") : title)
    }

    public var id: String
    public var title: String
    public var entries: [MobileChatEntry]
    public var peerGroup: JSONValue?
    public var configuration: JSONValue?
    public var customTitle: String?
    public var pinnedAt: Date?
    public var archivedAt: Date?
    public var updated: Date?
    public var preview: String?
    public var entryCount: Int?
    public var running: Bool
    public var hasMore: Bool

    public init(
        id: String = UUID().uuidString, title: String = "", entries: [MobileChatEntry] = [],
        peerGroup: JSONValue? = nil, configuration: JSONValue? = nil, customTitle: String? = nil, pinnedAt: Date? = nil,
        archivedAt: Date? = nil, updated: Date? = nil, preview: String? = nil, entryCount: Int? = nil,
        running: Bool = false, hasMore: Bool = false
    ) {
        self.id = id
        self.title = title
        self.entries = entries
        self.peerGroup = peerGroup
        self.configuration = configuration
        self.customTitle = customTitle
        self.pinnedAt = pinnedAt
        self.archivedAt = archivedAt
        self.updated = updated
        self.preview = preview
        self.entryCount = entryCount
        self.running = running
        self.hasMore = hasMore
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case entries
        case peerGroup = "peer_group"
        case configuration
        case customTitle = "custom_title"
        case pinnedAt = "pinned_at"
        case archivedAt = "archived_at"
        case updated
        case preview
        case entryCount = "entry_count"
        case running
        case hasMore = "has_more"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        entries = try c.decodeIfPresent([MobileChatEntry].self, forKey: .entries) ?? []
        peerGroup = try c.decodeIfPresent(JSONValue.self, forKey: .peerGroup)
        configuration = try c.decodeIfPresent(JSONValue.self, forKey: .configuration)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        pinnedAt = try c.decodeIfPresent(Date.self, forKey: .pinnedAt)
        archivedAt = try c.decodeIfPresent(Date.self, forKey: .archivedAt)
        updated = try c.decodeIfPresent(Date.self, forKey: .updated)
        preview = try c.decodeIfPresent(String.self, forKey: .preview)
        entryCount = try c.decodeIfPresent(Int.self, forKey: .entryCount)
        running = try c.decodeIfPresent(Bool.self, forKey: .running) ?? false
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
    }
}

public struct MobileTodoProposal: Codable, Equatable, Sendable {
    public var signature: String
    public var at: Date
    public var reason: String
    public var sources: [String]

    public init(signature: String = "", at: Date = Date(), reason: String, sources: [String] = []) {
        self.signature = signature
        self.at = at
        self.reason = reason
        self.sources = sources
    }

    enum CodingKeys: String, CodingKey {
        case signature
        case at
        case reason
        case sources
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        signature = try c.decodeIfPresent(String.self, forKey: .signature) ?? ""
        at = try c.decodeIfPresent(Date.self, forKey: .at) ?? Date()
        reason = try c.decode(String.self, forKey: .reason)
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? []
    }
}

public struct MobileTodo: Codable, Equatable, Sendable, Identifiable {
    public var isFinished: Bool { finished != nil }
    public var displayAction: String { plan?["action"]?.string ?? text }
    public var isDreamCompletion: Bool {
        finished != nil && (dreamManaged == true || dreamFinished == finished)
    }

    public var id: String
    public var text: String
    public var due: Date?
    public var priority: Bool
    public var created: Date
    public var finished: Date?
    public var insight: JSONValue?
    public var proofs: [JSONValue]?
    public var dreamManaged: Bool?
    public var dreamFinished: Date?
    public var privateTaskID: String?
    public var proposedCompletion: MobileTodoProposal?
    public var plan: JSONValue?
    public var actionGroup: String?
    public var declinedEvidence: [String]?
    public var rev: Int
    public var fieldRevs: [String: Int]

    public init(
        id: String = UUID().uuidString, text: String, due: Date? = nil, priority: Bool = false, created: Date = Date(),
        finished: Date? = nil, insight: JSONValue? = nil, proofs: [JSONValue]? = nil, dreamManaged: Bool? = nil,
        dreamFinished: Date? = nil, privateTaskID: String? = nil,
        proposedCompletion: MobileTodoProposal? = nil, plan: JSONValue? = nil, actionGroup: String? = nil,
        declinedEvidence: [String]? = nil, rev: Int = 0, fieldRevs: [String: Int] = [:]
    ) {
        self.id = id
        self.text = text
        self.due = due
        self.priority = priority
        self.created = created
        self.finished = finished
        self.insight = insight
        self.proofs = proofs
        self.dreamManaged = dreamManaged
        self.dreamFinished = dreamFinished
        self.privateTaskID = privateTaskID
        self.proposedCompletion = proposedCompletion
        self.plan = plan
        self.actionGroup = actionGroup
        self.declinedEvidence = declinedEvidence
        self.rev = rev
        self.fieldRevs = fieldRevs
    }

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case due
        case priority
        case created
        case finished
        case insight
        case proofs
        case dreamManaged = "dream_managed"
        case dreamFinished = "dream_finished"
        case privateTaskID = "private_task_id"
        case proposedCompletion = "proposed_completion"
        case plan
        case actionGroup = "action_group"
        case declinedEvidence = "declined_evidence"
        case rev
        case fieldRevs = "field_revs"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        due = try c.decodeIfPresent(Date.self, forKey: .due)
        priority = try c.decodeIfPresent(Bool.self, forKey: .priority) ?? false
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        finished = try c.decodeIfPresent(Date.self, forKey: .finished)
        insight = try c.decodeIfPresent(JSONValue.self, forKey: .insight)
        proofs = try c.decodeIfPresent([JSONValue].self, forKey: .proofs)
        dreamManaged = try c.decodeIfPresent(Bool.self, forKey: .dreamManaged)
        dreamFinished = try c.decodeIfPresent(Date.self, forKey: .dreamFinished)
        privateTaskID = try c.decodeIfPresent(String.self, forKey: .privateTaskID)
        proposedCompletion = try c.decodeIfPresent(MobileTodoProposal.self, forKey: .proposedCompletion)
        plan = try c.decodeIfPresent(JSONValue.self, forKey: .plan)
        actionGroup = try c.decodeIfPresent(String.self, forKey: .actionGroup)
        declinedEvidence = try c.decodeIfPresent([String].self, forKey: .declinedEvidence)
        rev = try c.decodeIfPresent(Int.self, forKey: .rev) ?? 0
        fieldRevs = try c.decodeIfPresent([String: Int].self, forKey: .fieldRevs) ?? [:]
    }
}

public struct MobileMemory: Codable, Equatable, Sendable, Identifiable {
    public var isFrozen: Bool { frozen == true || frozenAt != nil }
    public var contactLabel: String { formerNames?.first ?? title }
    public var circle: MobilePeopleGroup { peopleGroup ?? .friends }
    public func stateName(_ english: Bool) -> String {
        let labels = category.states
        let pair = labels[labels.indices.contains(state) ? state : 0]
        return english ? pair.1 : pair.0
    }
    public var previewText: String {
        body.isEmpty ? category.prompts.indices.compactMap { fields[String($0)] }.joined(separator: " · ") : body
    }

    public var id: String
    public var title: String
    public var body: String
    public var category: MobileMemoryCategory
    public var updated: Date
    public var source: String
    public var isPrivate: Bool
    public var state: Int
    public var fields: [String: String]
    public var links: [String]
    public var pinned: Bool
    public var occurred: Date?
    public var contactKey: String?
    public var interactions: Int?
    public var peopleGroup: MobilePeopleGroup?
    public var formerNames: [String]?
    public var heatOverride: Int?
    public var photo: Data?
    public var samplePortraitIndex: Int?
    public var frozenAt: Date?
    public var dreamManaged: Bool?
    public var evidenceTrail: [String]?
    public var originNotes: [String]?
    public var importance: Int?
    public var deadline: Date?
    public var lastActivity: Date?
    public var memoryDomain: String?
    public var privateReminder: MobileTodo?
    public var reminderArchivedInto: String?
    public var reviewedByAgent: Date?
    public var finishProposal: MobileTodoProposal?
    public var rejectedFinish: String?
    public var rev: Int
    public var fieldRevs: [String: Int]
    public var frozen: Bool?

    public init(
        id: String = UUID().uuidString, title: String, body: String = "", category: MobileMemoryCategory,
        updated: Date = Date(), source: String = "", isPrivate: Bool = false, state: Int = 0,
        fields: [String: String] = [:], links: [String] = [], pinned: Bool = false, occurred: Date? = nil,
        contactKey: String? = nil, interactions: Int? = nil, peopleGroup: MobilePeopleGroup? = nil,
        formerNames: [String]? = nil, heatOverride: Int? = nil, photo: Data? = nil, samplePortraitIndex: Int? = nil,
        frozenAt: Date? = nil, dreamManaged: Bool? = nil, evidenceTrail: [String]? = nil, originNotes: [String]? = nil,
        importance: Int? = nil, deadline: Date? = nil, lastActivity: Date? = nil,
        memoryDomain: String? = nil, privateReminder: MobileTodo? = nil, reminderArchivedInto: String? = nil,
        reviewedByAgent: Date? = nil, finishProposal: MobileTodoProposal? = nil, rejectedFinish: String? = nil,
        rev: Int = 0, fieldRevs: [String: Int] = [:], frozen: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.category = category
        self.updated = updated
        self.source = source
        self.isPrivate = isPrivate
        self.state = state
        self.fields = fields
        self.links = links
        self.pinned = pinned
        self.occurred = occurred
        self.contactKey = contactKey
        self.interactions = interactions
        self.peopleGroup = peopleGroup
        self.formerNames = formerNames
        self.heatOverride = heatOverride
        self.photo = photo
        self.samplePortraitIndex = samplePortraitIndex
        self.frozenAt = frozenAt
        self.dreamManaged = dreamManaged
        self.evidenceTrail = evidenceTrail
        self.originNotes = originNotes
        self.importance = importance
        self.deadline = deadline
        self.lastActivity = lastActivity
        self.memoryDomain = memoryDomain
        self.privateReminder = privateReminder
        self.reminderArchivedInto = reminderArchivedInto
        self.reviewedByAgent = reviewedByAgent
        self.finishProposal = finishProposal
        self.rejectedFinish = rejectedFinish
        self.rev = rev
        self.fieldRevs = fieldRevs
        self.frozen = frozen
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case body
        case category
        case updated
        case source
        case isPrivate = "is_private"
        case state
        case fields
        case links
        case pinned
        case occurred
        case contactKey = "contact_key"
        case interactions
        case peopleGroup = "people_group"
        case formerNames = "former_names"
        case heatOverride = "heat_override"
        case photo
        case samplePortraitIndex = "sample_portrait_index"
        case frozenAt = "frozen_at"
        case dreamManaged = "dream_managed"
        case evidenceTrail = "evidence_trail"
        case originNotes = "origin_notes"
        case importance
        case deadline
        case lastActivity = "last_activity"
        case memoryDomain = "memory_domain"
        case privateReminder = "private_reminder"
        case reminderArchivedInto = "reminder_archived_into"
        case reviewedByAgent = "reviewed_by_agent"
        case finishProposal = "finish_proposal"
        case rejectedFinish = "rejected_finish"
        case rev
        case fieldRevs = "field_revs"
        case frozen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        let legacyLife = try c.decode(String.self, forKey: .category) == "life"
        category = legacyLife ? .knowledge : try c.decode(MobileMemoryCategory.self, forKey: .category)
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? Date()
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        state = try c.decodeIfPresent(Int.self, forKey: .state) ?? 0
        fields = try c.decodeIfPresent([String: String].self, forKey: .fields) ?? [:]
        links = try c.decodeIfPresent([String].self, forKey: .links) ?? []
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        occurred = try c.decodeIfPresent(Date.self, forKey: .occurred)
        contactKey = try c.decodeIfPresent(String.self, forKey: .contactKey)
        interactions = try c.decodeIfPresent(Int.self, forKey: .interactions)
        peopleGroup = try c.decodeIfPresent(MobilePeopleGroup.self, forKey: .peopleGroup)
        formerNames = try c.decodeIfPresent([String].self, forKey: .formerNames)
        heatOverride = try c.decodeIfPresent(Int.self, forKey: .heatOverride)
        photo = try c.decodeIfPresent(Data.self, forKey: .photo)
        samplePortraitIndex = try c.decodeIfPresent(Int.self, forKey: .samplePortraitIndex)
        frozenAt = try c.decodeIfPresent(Date.self, forKey: .frozenAt)
        dreamManaged = try c.decodeIfPresent(Bool.self, forKey: .dreamManaged)
        evidenceTrail = try c.decodeIfPresent([String].self, forKey: .evidenceTrail)
        originNotes = try c.decodeIfPresent([String].self, forKey: .originNotes)
        importance = try c.decodeIfPresent(Int.self, forKey: .importance)
        deadline = try c.decodeIfPresent(Date.self, forKey: .deadline)
        lastActivity = try c.decodeIfPresent(Date.self, forKey: .lastActivity)
        memoryDomain = try c.decodeIfPresent(String.self, forKey: .memoryDomain)
        privateReminder = try c.decodeIfPresent(MobileTodo.self, forKey: .privateReminder)
        reminderArchivedInto = try c.decodeIfPresent(String.self, forKey: .reminderArchivedInto)
        reviewedByAgent = try c.decodeIfPresent(Date.self, forKey: .reviewedByAgent)
        finishProposal = try c.decodeIfPresent(MobileTodoProposal.self, forKey: .finishProposal)
        rejectedFinish = try c.decodeIfPresent(String.self, forKey: .rejectedFinish)
        rev = try c.decodeIfPresent(Int.self, forKey: .rev) ?? 0
        fieldRevs = try c.decodeIfPresent([String: Int].self, forKey: .fieldRevs) ?? [:]
        frozen = try c.decodeIfPresent(Bool.self, forKey: .frozen)
        if legacyLife { migrateLegacyLife() }
        if category == .tasks {
            enum LegacyKey: String, CodingKey { case taskDomain = "task_domain" }
            let legacy = try decoder.container(keyedBy: LegacyKey.self)
            migrateTaskScope(try legacy.decodeIfPresent(String.self, forKey: .taskDomain))
        }
    }

    // Retain the old work-only access boundary without storing a task category.
    mutating func migrateTaskScope(_ legacyDomain: String?) {
        if legacyDomain == "life" && memoryDomain == "work" {
            memoryDomain = "mixed"
        } else if memoryDomain == nil && (legacyDomain == "life" || legacyDomain == "work") {
            memoryDomain = legacyDomain
        }
    }

    // Old Mac snapshots and pending edits used these indices for unrelated
    // fields. Keep their original meaning in the note, independent of locale.
    mutating func migrateLegacyLife() {
        var notes: [String] = []
        let labels = ["0": "活动与场景", "1": "频率", "2": "时间与地点", "3": "习惯与变化"]
        let states = [1: "计划", 2: "自述", 3: "观测", 4: "趋势"]
        if let label = states[state] { notes.append("原状态：\(label)") }
        for key in fields.keys.sorted() {
            if let text = fields[key], !text.isEmpty {
                notes.append("\(labels[key] ?? key)：\(text)")
            }
        }
        if !notes.isEmpty {
            if !body.isEmpty { body += "\n\n" }
            body += notes.joined(separator: "\n")
        }
        fields = [:]
        category = .knowledge
        state = 0
        if memoryDomain != "mixed" { memoryDomain = "life" }
    }
}

public struct MobileWorkLine: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var seq: Int
    public var text: String
    public var mine: Bool
    public var sentAt: Date?
    public var origin: JSONValue?
    public var peer: JSONValue?
    public var role: String?

    public init(
        id: String = UUID().uuidString, seq: Int = 0, text: String, mine: Bool = false, sentAt: Date? = nil,
        origin: JSONValue? = nil, peer: JSONValue? = nil, role: String? = nil
    ) {
        self.id = id
        self.seq = seq
        self.text = text
        self.mine = mine
        self.sentAt = sentAt
        self.origin = origin
        self.peer = peer
        self.role = role
    }

    enum CodingKeys: String, CodingKey {
        case id
        case seq
        case text
        case mine
        case sentAt = "sent_at"
        case origin
        case peer
        case role
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        seq = try c.decodeIfPresent(Int.self, forKey: .seq) ?? 0
        text = try c.decode(String.self, forKey: .text)
        mine = try c.decodeIfPresent(Bool.self, forKey: .mine) ?? false
        sentAt = try c.decodeIfPresent(Date.self, forKey: .sentAt)
        origin = try c.decodeIfPresent(JSONValue.self, forKey: .origin)
        peer = try c.decodeIfPresent(JSONValue.self, forKey: .peer)
        role = try c.decodeIfPresent(String.self, forKey: .role)
    }
}

public struct MobileWorkGate: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var question: String
    public var choices: [String]
    public var sender: String?
    public var run: String?
    public var dispatch: String?
    public var owner: String?
    public var allowsText: Bool

    public init(
        id: String = UUID().uuidString, question: String, choices: [String] = [], sender: String? = nil,
        run: String? = nil, dispatch: String? = nil, owner: String? = nil, allowsText: Bool = false
    ) {
        self.id = id
        self.question = question
        self.choices = choices
        self.sender = sender
        self.run = run
        self.dispatch = dispatch
        self.owner = owner
        self.allowsText = allowsText
    }

    enum CodingKeys: String, CodingKey {
        case id
        case question
        case choices
        case sender
        case run
        case dispatch
        case owner
        case allowsText = "allows_text"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        question = try c.decode(String.self, forKey: .question)
        choices = try c.decodeIfPresent([String].self, forKey: .choices) ?? []
        sender = try c.decodeIfPresent(String.self, forKey: .sender)
        run = try c.decodeIfPresent(String.self, forKey: .run)
        dispatch = try c.decodeIfPresent(String.self, forKey: .dispatch)
        owner = try c.decodeIfPresent(String.self, forKey: .owner)
        allowsText = try c.decodeIfPresent(Bool.self, forKey: .allowsText) ?? false
    }
}

public struct MobileWorkSession: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var agent: MobileWorkAgent
    public var title: String
    public var cwd: String
    public var access: MobileAccessLevel
    public var hostID: String?
    public var hostName: String?
    public var remoteHost: String?
    public var isRemote: Bool
    public var status: String
    public var live: Bool
    public var gates: [MobileWorkGate]
    public var questions: [MobileWorkGate]
    public var lines: [MobileWorkLine]
    public var startedAt: Date?
    public var updated: Date?
    public var model: String?
    public var lastSeq: Int?
    public var hasMore: Bool
    public var archived: Bool
    public var liveText: String
    public var hasOlder: Bool

    public init(
        id: String = UUID().uuidString, agent: MobileWorkAgent, title: String = "", cwd: String = "",
        access: MobileAccessLevel = .readOnly, hostID: String? = nil, hostName: String? = nil,
        remoteHost: String? = nil, isRemote: Bool = false, status: String = "idle", live: Bool = false,
        gates: [MobileWorkGate] = [], questions: [MobileWorkGate] = [], lines: [MobileWorkLine] = [],
        startedAt: Date? = nil, updated: Date? = nil, model: String? = nil, lastSeq: Int? = nil, hasMore: Bool = false, archived: Bool = false,
        liveText: String = "", hasOlder: Bool = false
    ) {
        self.id = id
        self.agent = agent
        self.title = title
        self.cwd = cwd
        self.access = access
        self.hostID = hostID
        self.hostName = hostName
        self.remoteHost = remoteHost
        self.isRemote = isRemote
        self.status = status
        self.live = live
        self.gates = gates
        self.questions = questions
        self.lines = lines
        self.startedAt = startedAt
        self.updated = updated
        self.model = model
        self.lastSeq = lastSeq
        self.hasMore = hasMore
        self.archived = archived
        self.liveText = liveText
        self.hasOlder = hasOlder
    }

    enum CodingKeys: String, CodingKey {
        case id
        case agent
        case title
        case cwd
        case access
        case hostID = "host_id"
        case hostName = "host_name"
        case remoteHost = "remote_host"
        case isRemote = "is_remote"
        case status
        case live
        case gates
        case questions
        case lines
        case startedAt = "started_at"
        case updated
        case model
        case lastSeq = "last_seq"
        case hasMore = "has_more"
        case archived
        case liveText = "live_text"
        case hasOlder = "has_older"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        agent = try c.decode(MobileWorkAgent.self, forKey: .agent)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        access = try c.decodeIfPresent(MobileAccessLevel.self, forKey: .access) ?? .readOnly
        hostID = try c.decodeIfPresent(String.self, forKey: .hostID)
        hostName = try c.decodeIfPresent(String.self, forKey: .hostName)
        remoteHost = try c.decodeIfPresent(String.self, forKey: .remoteHost)
        isRemote = try c.decodeIfPresent(Bool.self, forKey: .isRemote) ?? false
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "idle"
        live = try c.decodeIfPresent(Bool.self, forKey: .live) ?? false
        gates = try c.decodeIfPresent([MobileWorkGate].self, forKey: .gates) ?? []
        questions = try c.decodeIfPresent([MobileWorkGate].self, forKey: .questions) ?? []
        lines = try c.decodeIfPresent([MobileWorkLine].self, forKey: .lines) ?? []
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        updated = try c.decodeIfPresent(Date.self, forKey: .updated)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        lastSeq = try c.decodeIfPresent(Int.self, forKey: .lastSeq)
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        liveText = try c.decodeIfPresent(String.self, forKey: .liveText) ?? ""
        hasOlder = try c.decodeIfPresent(Bool.self, forKey: .hasOlder) ?? false
    }
}

public struct MobileDreamProposal: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var body: String
    public var question: String?
    public var reason: String?
    public var kind: String
    public var at: Date?
    public var decision: String?
    public var sources: [String]

    public init(
        id: String = UUID().uuidString, title: String = "", body: String = "", question: String? = nil,
        reason: String? = nil, kind: String = "", at: Date? = nil, decision: String? = nil, sources: [String] = []
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.question = question
        self.reason = reason
        self.kind = kind
        self.at = at
        self.decision = decision
        self.sources = sources
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case body
        case question
        case reason
        case kind
        case at
        case decision
        case sources
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        question = try c.decodeIfPresent(String.self, forKey: .question)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        at = try c.decodeIfPresent(Date.self, forKey: .at)
        decision = try c.decodeIfPresent(String.self, forKey: .decision)
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? []
    }
}

public struct MobileDreamDigest: Codable, Equatable, Sendable {
    public var summary: String
    public var at: Date?
    public var nextRun: Date?
    public var status: String
    public var proposals: [MobileDreamProposal]
    public var questions: [MobileDreamProposal]
    public var attention: [JSONValue]
    public var created: [String]
    public var due: [String]
    public var notes: [String]

    public init(
        summary: String = "", at: Date? = nil, nextRun: Date? = nil, status: String = "",
        proposals: [MobileDreamProposal] = [], questions: [MobileDreamProposal] = [], attention: [JSONValue] = [],
        created: [String] = [], due: [String] = [], notes: [String] = []
    ) {
        self.summary = summary
        self.at = at
        self.nextRun = nextRun
        self.status = status
        self.proposals = proposals
        self.questions = questions
        self.attention = attention
        self.created = created
        self.due = due
        self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case summary
        case at
        case nextRun = "next_run"
        case status
        case proposals
        case questions
        case attention
        case created
        case due
        case notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        at = try c.decodeIfPresent(Date.self, forKey: .at)
        nextRun = try c.decodeIfPresent(Date.self, forKey: .nextRun)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        proposals = try c.decodeIfPresent([MobileDreamProposal].self, forKey: .proposals) ?? []
        questions = try c.decodeIfPresent([MobileDreamProposal].self, forKey: .questions) ?? []
        attention = try c.decodeIfPresent([JSONValue].self, forKey: .attention) ?? []
        created = try c.decodeIfPresent([String].self, forKey: .created) ?? []
        due = try c.decodeIfPresent([String].self, forKey: .due) ?? []
        notes = try c.decodeIfPresent([String].self, forKey: .notes) ?? []
    }
}

public struct MobileDailyReview: Codable, Equatable, Sendable {
    public var dateISO: String
    public var hourlyActivity: [JSONValue]
    public var completedTodos: [MobileTodo]
    public var dailySummary: String
    public var weeklySummary: String

    public init(
        dateISO: String = "", hourlyActivity: [JSONValue] = [], completedTodos: [MobileTodo] = [],
        dailySummary: String = "", weeklySummary: String = ""
    ) {
        self.dateISO = dateISO
        self.hourlyActivity = hourlyActivity
        self.completedTodos = completedTodos
        self.dailySummary = dailySummary
        self.weeklySummary = weeklySummary
    }

    enum CodingKeys: String, CodingKey {
        case dateISO = "date_iso"
        case hourlyActivity = "hourly_activity"
        case completedTodos = "completed_todos"
        case dailySummary = "daily_summary"
        case weeklySummary = "weekly_summary"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dateISO = try c.decodeIfPresent(String.self, forKey: .dateISO) ?? ""
        hourlyActivity = try c.decodeIfPresent([JSONValue].self, forKey: .hourlyActivity) ?? []
        completedTodos = try c.decodeIfPresent([MobileTodo].self, forKey: .completedTodos) ?? []
        dailySummary = try c.decodeIfPresent(String.self, forKey: .dailySummary) ?? ""
        weeklySummary = try c.decodeIfPresent(String.self, forKey: .weeklySummary) ?? ""
    }
}

public struct MobilePairedDevice: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var pairedAt: Date?
    public var lastSeen: Date?
    public var revoked: Bool
    public var access: MobileAccessLevel
    public var capabilities: [String]
    public var deviceRoutingID: String?
    public var hostRoutingID: String?

    public init(
        id: String = UUID().uuidString, name: String = "", pairedAt: Date? = nil, lastSeen: Date? = nil,
        revoked: Bool = false, access: MobileAccessLevel = .readOnly, capabilities: [String] = [],
        deviceRoutingID: String? = nil, hostRoutingID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.pairedAt = pairedAt
        self.lastSeen = lastSeen
        self.revoked = revoked
        self.access = access
        self.capabilities = capabilities
        self.deviceRoutingID = deviceRoutingID
        self.hostRoutingID = hostRoutingID
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case pairedAt = "paired_at"
        case lastSeen = "last_seen"
        case revoked
        case access
        case capabilities
        case deviceRoutingID = "device_routing_id"
        case hostRoutingID = "host_routing_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        pairedAt = try c.decodeIfPresent(Date.self, forKey: .pairedAt)
        lastSeen = try c.decodeIfPresent(Date.self, forKey: .lastSeen)
        revoked = try c.decodeIfPresent(Bool.self, forKey: .revoked) ?? false
        access = try c.decodeIfPresent(MobileAccessLevel.self, forKey: .access) ?? .readOnly
        capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        deviceRoutingID = try c.decodeIfPresent(String.self, forKey: .deviceRoutingID)
        hostRoutingID = try c.decodeIfPresent(String.self, forKey: .hostRoutingID)
    }
}

public struct MobileNotificationPayload: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case workDone = "work_done"
        case workQuestion = "work_question"
        case dreamReminder = "dream_reminder"
        case chatReply = "chat_reply"
        case syncAlert = "sync_alert"
    }

    public var id: String
    public var kind: Kind
    public var title: String
    public var body: String
    public var route: String
    public var at: String
    public var badge: Int
    public var silent: Bool

    public init(
        id: String = UUID().uuidString, kind: Kind, title: String, body: String, route: String,
        at: String = Date().formatted(.iso8601), badge: Int = 1, silent: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.route = route
        self.at = at
        self.badge = badge
        self.silent = silent
    }
}

public struct MobileSyncConflict: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var opId: String
    public var entity: String
    public var entityID: String
    public var serverVersion: MobileBody
    public var clientPatch: MobileBody
    public var conflictingFields: [String]

    public init(
        id: String = UUID().uuidString, opId: String, entity: String, entityID: String, serverVersion: MobileBody,
        clientPatch: MobileBody, conflictingFields: [String]
    ) {
        self.id = id
        self.opId = opId
        self.entity = entity
        self.entityID = entityID
        self.serverVersion = serverVersion
        self.clientPatch = clientPatch
        self.conflictingFields = conflictingFields
    }

    enum CodingKeys: String, CodingKey {
        case id
        case opId = "op_id"
        case entity
        case entityID = "entity_id"
        case serverVersion = "server_version"
        case clientPatch = "client_patch"
        case conflictingFields = "conflicting_fields"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        opId = try c.decode(String.self, forKey: .opId)
        entity = try c.decode(String.self, forKey: .entity)
        entityID = try c.decode(String.self, forKey: .entityID)
        serverVersion = try c.decode(MobileBody.self, forKey: .serverVersion)
        clientPatch = try c.decode(MobileBody.self, forKey: .clientPatch)
        conflictingFields = try c.decode([String].self, forKey: .conflictingFields)
    }
}

public struct MobilePreferences: Codable, Equatable, Sendable {
    public var tone: MobileTone
    public var appearance: MobileAppearance
    public var language: String
    public var theme: String?

    public init(
        tone: MobileTone = .system, appearance: MobileAppearance = .system, language: String = "system",
        theme: String? = nil
    ) {
        self.tone = tone
        self.appearance = appearance
        self.language = language
        self.theme = theme
    }

    enum CodingKeys: String, CodingKey {
        case tone
        case appearance
        case language
        case theme
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tone = try c.decodeIfPresent(MobileTone.self, forKey: .tone) ?? .system
        appearance = try c.decodeIfPresent(MobileAppearance.self, forKey: .appearance) ?? .system
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "system"
        theme = try c.decodeIfPresent(String.self, forKey: .theme)
    }
}

public struct SyncSnapshot: Codable, Equatable, Sendable {
    public var syncCursor: Int
    public var chats: [MobileChat]
    public var todos: [MobileTodo]
    public var memories: [MobileMemory]
    public var workSessions: [MobileWorkSession]
    public var dreamDigest: MobileDreamDigest?
    public var dailyReview: MobileDailyReview?
    public var preferences: MobilePreferences
    public var capabilities: [String]
    public var maxMobileAccess: MobileAccessLevel
    public var devices: [MobilePairedDevice]

    public init(
        syncCursor: Int = 0, chats: [MobileChat] = [], todos: [MobileTodo] = [], memories: [MobileMemory] = [],
        workSessions: [MobileWorkSession] = [], dreamDigest: MobileDreamDigest? = nil,
        dailyReview: MobileDailyReview? = nil, preferences: MobilePreferences = .init(), capabilities: [String] = [],
        maxMobileAccess: MobileAccessLevel = .readOnly, devices: [MobilePairedDevice] = []
    ) {
        self.syncCursor = syncCursor
        self.chats = chats
        self.todos = todos
        self.memories = memories
        self.workSessions = workSessions
        self.dreamDigest = dreamDigest
        self.dailyReview = dailyReview
        self.preferences = preferences
        self.capabilities = capabilities
        self.maxMobileAccess = maxMobileAccess
        self.devices = devices
    }

    enum CodingKeys: String, CodingKey {
        case syncCursor = "sync_cursor"
        case chats
        case todos
        case memories
        case workSessions = "work_sessions"
        case dreamDigest = "dream_digest"
        case dailyReview = "daily_review"
        case preferences
        case capabilities
        case maxMobileAccess = "max_mobile_access"
        case devices
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        syncCursor = try c.decodeIfPresent(Int.self, forKey: .syncCursor) ?? 0
        chats = try c.decodeIfPresent([MobileChat].self, forKey: .chats) ?? []
        todos = try c.decodeIfPresent([MobileTodo].self, forKey: .todos) ?? []
        memories = try c.decodeIfPresent([MobileMemory].self, forKey: .memories) ?? []
        workSessions = try c.decodeIfPresent([MobileWorkSession].self, forKey: .workSessions) ?? []
        dreamDigest = try c.decodeIfPresent(MobileDreamDigest.self, forKey: .dreamDigest)
        dailyReview = try c.decodeIfPresent(MobileDailyReview.self, forKey: .dailyReview)
        preferences = try c.decodeIfPresent(MobilePreferences.self, forKey: .preferences) ?? .init()
        capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        maxMobileAccess = try c.decodeIfPresent(MobileAccessLevel.self, forKey: .maxMobileAccess) ?? .readOnly
        devices = try c.decodeIfPresent([MobilePairedDevice].self, forKey: .devices) ?? []
    }
}

public struct SyncDeltaEvent: Codable, Equatable, Sendable {
    public var seq: Int
    public var op: String
    public var body: MobileBody
    public var opId: String?

    public init(seq: Int, op: String, body: MobileBody = [:], opId: String? = nil) {
        self.seq = seq
        self.op = op
        self.body = body
        self.opId = opId
    }

    enum CodingKeys: String, CodingKey {
        case seq
        case op
        case body
        case opId = "op_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decode(Int.self, forKey: .seq)
        op = try c.decode(String.self, forKey: .op)
        body = try c.decodeIfPresent(MobileBody.self, forKey: .body) ?? [:]
        opId = try c.decodeIfPresent(String.self, forKey: .opId)
    }
}

public struct MobileWorkStreamPage: Codable, Equatable, Sendable {
    public var sessionID: String
    public var lines: [MobileWorkLine]
    public var oldestSeq: Int
    public var latestSeq: Int
    public var lastSeq: Int
    public var hasOlder: Bool
    public var hasMore: Bool
    public var liveText: String

    public init(
        sessionID: String, lines: [MobileWorkLine] = [], oldestSeq: Int = 0, latestSeq: Int = 0, lastSeq: Int = 0,
        hasOlder: Bool = false, hasMore: Bool = false, liveText: String = ""
    ) {
        self.sessionID = sessionID
        self.lines = lines
        self.oldestSeq = oldestSeq
        self.latestSeq = latestSeq
        self.lastSeq = lastSeq
        self.hasOlder = hasOlder
        self.hasMore = hasMore
        self.liveText = liveText
    }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case lines
        case oldestSeq = "oldest_seq"
        case latestSeq = "latest_seq"
        case lastSeq = "last_seq"
        case hasOlder = "has_older"
        case hasMore = "has_more"
        case liveText = "live_text"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        lines = try c.decodeIfPresent([MobileWorkLine].self, forKey: .lines) ?? []
        oldestSeq = try c.decodeIfPresent(Int.self, forKey: .oldestSeq) ?? 0
        latestSeq = try c.decodeIfPresent(Int.self, forKey: .latestSeq) ?? 0
        lastSeq = try c.decodeIfPresent(Int.self, forKey: .lastSeq) ?? 0
        hasOlder = try c.decodeIfPresent(Bool.self, forKey: .hasOlder) ?? false
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        liveText = try c.decodeIfPresent(String.self, forKey: .liveText) ?? ""
    }
}

extension MobileWorkSession {
    public enum StreamDirection: String, Sendable { case hydrate, older, after }

    public mutating func apply(_ page: MobileWorkStreamPage, direction: StreamDirection) throws {
        guard page.sessionID == id else { throw MobileTransportError.malformedResponse }
        var merged = [Int: MobileWorkLine]()
        if direction != .hydrate { for line in lines { merged[line.seq] = line } }
        for line in page.lines { merged[line.seq] = line }
        lines = merged.values.sorted { $0.seq < $1.seq }
        if direction != .after { hasOlder = page.hasOlder }
        if direction != .older { liveText = page.liveText }
        lastSeq = page.lastSeq
        hasMore = page.hasMore
    }
}
