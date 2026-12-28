#if canImport(SwiftUI)
    import SwiftUI
#endif

// Keep the semantic system colors dynamic across light, dark and high-contrast appearances.
public enum MobileTone: String, CaseIterable, Codable, Sendable {
    case system, blue, violet, jade, coral, graphite
    #if canImport(SwiftUI)
        public var color: Color {
            switch self {
            case .system: .accentColor
            case .blue: Color(red: 0.15, green: 0.43, blue: 0.99)
            case .violet: Color(red: 0.49, green: 0.31, blue: 0.96)
            case .jade: Color(red: 0.02, green: 0.62, blue: 0.52)
            case .coral: Color(red: 0.95, green: 0.36, blue: 0.28)
            case .graphite: Color.gray
            }
        }
    #endif
    public func label(_ en: Bool) -> String {
        if en { return rawValue.capitalized }
        switch self {
        case .system: return "跟随系统"
        case .blue: return "海蓝"
        case .violet: return "紫罗兰"
        case .jade: return "翡翠"
        case .coral: return "珊瑚"
        case .graphite: return "石墨"
        }
    }
}
public enum MobileAppearance: String, CaseIterable, Codable, Sendable {
    case system, light, dark
    #if canImport(SwiftUI)
        public var scheme: ColorScheme? { self == .system ? nil : (self == .light ? .light : .dark) }
    #endif
    public func label(_ en: Bool) -> String {
        switch self {
        case .system: en ? "System" : "跟随系统"
        case .light: en ? "Light" : "浅色"
        case .dark: en ? "Dark" : "深色"
        }
    }
}

public enum MobileMemoryCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case people, projects, tasks, knowledge, life
    public var id: String { rawValue }
    public func name(_ english: Bool) -> String {
        switch self {
        case .people: return english ? "People" : "人物"
        case .projects: return english ? "Projects" : "项目"
        case .tasks: return english ? "Tasks" : "任务"
        case .knowledge: return english ? "Knowledge" : "知识"
        case .life: return english ? "Life" : "生活"
        }
    }
    public var icon: String {
        switch self {
        case .people: return "person.2.fill"
        case .projects: return "folder.fill"
        case .tasks: return "checkmark.circle.fill"
        case .knowledge: return "book.closed.fill"
        case .life: return "leaf.fill"
        }
    }
    #if canImport(SwiftUI)
        public var color: Color {
            switch self {
            case .people: return Color(red: 0.56, green: 0.48, blue: 0.74)
            case .projects: return Color(red: 0.34, green: 0.58, blue: 0.71)
            case .tasks: return .orange
            case .knowledge: return .purple
            case .life: return .teal
            }
        }

    #endif

    // UI strings are bilingual; only user-entered values are persisted.
    public var prompts: [(String, String)] {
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

    public var states: [(String, String)] {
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

public enum MobilePeopleGroup: String, Codable, CaseIterable, Identifiable, Sendable {
    case friends, family
    public var id: Self { self }
    public func name(_ en: Bool) -> String {
        switch self {
        case .friends: return en ? "Friends" : "朋友"
        case .family: return en ? "Family" : "亲人"
        }
    }
}
