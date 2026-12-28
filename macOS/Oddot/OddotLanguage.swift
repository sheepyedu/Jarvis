import Foundation

/// The explicit in-app preference wins over the Mac's language list.
/// Use English for unsupported system languages on first launch.
enum OddotLanguage {
    static func usesEnglish(_ stored: String?, preferred: [String]) -> Bool {
        let first = stored ?? preferred.first ?? "en"
        return first.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first != "zh"
    }
    static var english: Bool {
        usesEnglish(UserDefaults.standard.string(forKey: "language"), preferred: Locale.preferredLanguages)
    }
    static func text(_ zh: String, _ en: String) -> String { english ? en : zh }

    // Only for bundled guides and verified packages. Keep executable paths,
    // package filenames, helper names and the exact Shortcuts name intact.
    static func guide(_ text: String, english: Bool) -> String {
        let copy = text.replacingOccurrences(
            of: #"(?<![/\w-])Oddot(?![\w-]|\.app\b| Weather\b| WeChat\b| Pulse → Recordings\b)"#,
            with: SectionID.oddot.title(english), options: .regularExpression)
        guard !english else { return copy }
        return copy.replacingOccurrences(of: #"(?<=\p{Han}) (?=奇异点)|(?<=奇异点) (?=\p{Han})"#,
                                         with: "", options: .regularExpression)
    }

    static func memorySource(_ source: String, english: Bool) -> String {
        switch ProfileMigration.sourceLabel(source) {
        case "Oddot": return SectionID.oddot.title(english)
        case "Oddot · To-do": return english ? "Oddot · To-do" : "奇异点 · 待办"
        default: return source
        }
    }

    // Only app-owned labels. Never translate or discard user notes and names.
    static func event(_ key: String) -> String {
        let values = [
            "标题":"Title", "内容":"Content", "状态":"Status", "截止时间":"Due date",
            "重要程度":"Priority", "关联":"Links", "固定":"Pinned", "取消固定":"Unpinned",
            "分类":"Category", "可见范围":"Visibility", "头像":"Photo", "来源或时间":"Source or date",
            "重新打开":"Reopened", "归档对话":"Archived chat", "恢复对话":"Restored chat",
            "固定对话":"Pinned chat", "取消固定对话":"Unpinned chat", "重命名对话":"Renamed chat",
            "创建待办":"Created to-do", "完成待办":"Completed to-do", "日记 · 按所属日期":"Journal entry",
            "记忆对话":"Memory chat", "首页":"Home", "内容已移除或受保护":"Removed or protected content",
            "未记录项目":"No project", "我":"You", "微信联系人":"WeChat contact", "文件传输助手":"File Transfer",
        ]
        if let value = values[key] { return value }
        for (action, verb) in [("新增","Added"), ("修改","Updated"), ("移除","Removed")] where key.hasPrefix(action) {
            let noun = String(key.dropFirst(action.count))
            let types = ["人物":"person", "项目":"project", "任务":"task", "知识":"knowledge entry",
                         "生活":"life entry", "待办":"to-do"]
            if let type = types[noun] { return verb + " " + type }
        }
        return key
    }
}

extension DreamEvidence {
    func displayTitle(_ english: Bool) -> String {
        if source == "oddot" {
            for (prefix, label) in [("用户操作 · ", "You · "), ("Oddot 已执行 · ", "Oddot · ")] where title.hasPrefix(prefix) {
                let action = String(title.dropFirst(prefix.count))
                if !english { return prefix == "用户操作 · " ? title : "奇异点已执行 · " + action }
                return label + OddotLanguage.event(action)
            }
            switch title {
            case "首页提问": return english ? "Home · Your question" : title
            case "记忆对话提问": return english ? "Memory · Your question" : title
            case "首页 · Oddot 回复（仅作背景）": return english ? "Home · Oddot reply (context only)" : "首页 · 奇异点回复（仅作背景）"
            case "记忆对话 · Oddot 回复（仅作背景）": return english ? "Memory · Oddot reply (context only)" : "记忆对话 · 奇异点回复（仅作背景）"
            default: break
            }
        }
        guard english else { return title }
        if ["notes","todos"].contains(source) { return OddotLanguage.event(title) }
        if ["codex","orca","antigravity","claude"].contains(source) {
            for (suffix, translation) in [(" · 本人输入（观察时间）"," · Your message (observed time)"),(" · 本人输入"," · Your message")] where title.hasSuffix(suffix) {
                let project = String(title.dropLast(suffix.count))
                return (project == "未记录项目" ? "No project" : project) + translation
            }
        }
        if source == "audio" {
            return title.replacingOccurrences(of: "录音旧稿 · 约 +", with: "Earlier transcript · Approx. +")
                .replacingOccurrences(of: " · 暂标 ", with: " · Tentative speaker ")
                .replacingOccurrences(of: "区间听辨笔记 · 约 +", with: "Listening notes · Approx. +")
                .replacingOccurrences(of: " · 非逐字稿，人物未核验", with: " · Summary, speakers unverified")
        }
        return title
    }

    func displayDetail(_ english: Bool) -> String {
        guard english, source == "oddot",
            title.hasPrefix("用户操作 · ") || title.hasPrefix("Oddot 已执行 · ") else { return text }
        var parts = text.components(separatedBy: " · ")
        if parts.first == "内容已移除或受保护" { parts[0] = "Removed or protected content" }
        for i in parts.indices.dropFirst().reversed() {
            let rendered = OddotLanguage.event(parts[i])
            if rendered == parts[i] { break }
            parts[i] = rendered
        }
        return parts.joined(separator: " · ")
    }
}
