import SwiftUI

/// Shared by the Home and Work editors. Application actions are never passed to a provider as raw slash text.
struct ChatCommand: Identifiable, Hashable {
    let id: String
    let zh: String
    let en: String
    var hint: String = ""
    var icon: String = "command"
    var skill: Bool = false
    init(
        _ id: String, _ zh: String, _ en: String, _ icon: String = "command", _ hint: String = "", skill: Bool = false
    ) {
        self.id = id
        self.zh = zh
        self.en = en
        self.icon = icon
        self.hint = hint
        self.skill = skill
    }
    func title(_ english: Bool) -> String {
        let suffix =
            english
            ? [
                "问题": "question", "任务": "task", "内容": "text", "目标": "objective", "关键词": "query", "指令": "instructions",
            ][hint] ?? hint : hint
        return "/" + id + (hint.isEmpty ? "" : "  <\(suffix)>")
    }
    // Orca distinguishes composer actions from terminal-only commands.
    // Cross-checked with the installed Codex 0.179.0 picker and Claude's catalog.
    static func terminalCommands(_ agent: WorkAgent) -> [Self] {
        guard !agent.usesACP else { return [] }
        var names = [("config", "配置客户端", "Open client settings")]
        if agent == .codex {
            names += [
                ("keymap", "设置终端快捷键", "Remap shortcuts"),
                ("vim", "切换 Vim 模式", "Toggle Vim mode"),
                ("ide", "选择编辑器上下文", "Choose IDE context"),
                ("experimental", "管理实验功能", "Manage experimental features"),
                ("hooks", "查看生命周期钩子", "View lifecycle hooks"),
                ("presets", "选择预设", "Choose a preset"),
                ("theme", "选择高亮主题", "Select a color theme"),
                ("title", "设置终端标题", "Set the terminal title"),
                ("statusline", "配置底部状态栏", "Configure the status line"),
                ("export", "导出终端会话", "Export a terminal conversation"),
                ("import", "导入客户端设置", "Import settings"),
                ("warnings", "查看警告", "Inspect warnings"),
                ("worktree", "管理工作树", "Manage worktrees"),
                ("voice", "语音选项", "Voice options"),
                ("feedback", "打开反馈表单", "Open feedback"),
                ("rename", "命名终端会话", "Name a terminal session"),
                ("approve", "查看待审批项", "Review pending approvals"),
                ("app", "查看客户端打开选项", "Review client hand-off"),
                ("daemon", "后台服务选项", "Background service options"),
                ("rc", "远程控制选项", "Remote control options"),
                ("tui", "终端界面选项", "Terminal interface settings"),
                ("cd", "切换终端目录", "Change terminal folder"),
            ]
        }
        return names.map { ChatCommand($0.0, "交互终端 · " + $0.1, "Interactive CLI · " + $0.2, "terminal.fill") }
    }

    /// AGY interprets a whitespace-delimited slash word anywhere in the input.
    /// Escape copied context and attachments using the Orca ACP dialect convention.
    static func literalACP(_ text: String) -> String {
        text.replacingOccurrences(of: #"(^|[\s\u0085])/(?=[^\s\u0085/]+(?![^\s\u0085]))"#,
                                 with: "$1/\u{200b}", options: .regularExpression)
    }

    static func palette(home: Bool, agent: WorkAgent) -> [Self] {
        var rows: [Self] = [
            .init("side", "在独立分支中提问，保留当前对话", "Ask a question in a separate branch", "arrow.triangle.branch", "问题"),
            .init(
                "btw", "旁支提问，沿用当前上下文", "Ask a side question with this context", "bubble.left.and.bubble.right", "问题"),
            .init("fork", "从当前对话创建分支", "Branch from the current conversation", "arrow.triangle.branch"),
            .init("usage", "查看当前客户端的账号和用量", "Check sign-in and usage", "gauge.with.dots.needle.50percent"),
            .init(
                "mcp", "查看工具与 MCP 连接", "Inspect tools and MCP connections", "point.3.connected.trianglepath.dotted"),
            .init("new", "开始新对话", "Start a new chat", "square.and.pencil"),
            .init("resume", "切换到已有会话", "Switch to another conversation", "clock"),
            .init("model", "切换 AI、模型和思考强度", "Choose provider, model and reasoning", "cpu"),
            .init("effort", "调整思考强度", "Choose reasoning effort", "brain"),
            .init("speed", "查看模型可用的速度档位", "Choose a supported speed tier", "bolt"),
            .init("permissions", "检查并调整当前权限", "Review and change access", "lock.shield"),
            .init("attach", "选择文件或图片", "Attach files or images", "paperclip"),
            .init("mention", "用 @ 引用工作目录中的文件", "Mention a workspace file", "at"),
            .init("folder", "选择工作文件夹", "Choose the working directory", "folder"),
            .init("copy", "复制最近一次回答的 Markdown", "Copy the last reply as Markdown", "doc.on.doc"),
            .init(
                "context", "查看当前模型、上下文和附件", "Inspect context, attachments and settings", "doc.text.magnifyingglass"),
            .init("skills", "选择当前客户端可用的技能", "Browse installed provider skills", "wand.and.stars"),
            .init("plan", "先制定执行计划，等待确认", "Draft a plan before making changes", "list.bullet", "任务"),
            .init("compact", "请求总结当前上下文", "Summarize this conversation", "text.alignleft"),
            .init("stop", "停止当前任务", "Stop the running task", "stop.circle"),
            .init("tools", "查看可用工具和快捷操作", "View tools and shortcuts", "hammer"),
            .init("login", "登录或检查账号", "Open the account panel", "person.crop.circle"),
            .init("help", "查看快捷键和命令说明", "Keyboard shortcuts and commands", "questionmark.circle"),
            .init("clear", "切换到空白会话，保留原记录", "Open an empty chat and keep the original", "eraser"),
        ]
        if !home {
            rows += [
                .init("agents", "多智能体分组与协作", "Multi-agent groups", "person.2"),
                .init("board","查看组内公告与协作进度","Open your group bulletin board","rectangle.and.paperclip"),
                .init("orca", "连接本机或已配对机器的 Orca 会话", "Open local or paired Orca sessions", "server.rack"),
                .init("terminal", "打开 Jarvis 交互终端", "Open the interactive CLI", "terminal"),
                .init("raw", "切换对话和 CLI 记录", "Toggle the CLI log", "text.justify"),
                .init("diff", "查看工作区中已跟踪文件的差异", "View tracked workspace changes", "plus.forwardslash.minus"),
                .init("review", "审查当前工作区的修改", "Review changes in the workspace", "checkmark.seal"),
                .init("init", "准备项目说明草稿", "Draft project instructions", "doc.badge.plus"),
            ]
            rows.append(.init("goal", "设置目标，支持暂停、继续和清除", "Set a goal, pause, resume or clear it", "target", "目标"))
            if agent != .antigravity {
                rows.append(.init("schedule","在此会话定时运行任务","Schedule a task in this session","calendar","任务"))
            }
            rows.append(.init("timer","设置 Work 定时任务","Schedule a Work task","clock"))
            rows += terminalCommands(agent)
        } else {
            rows += [
                .init("work", "带着草稿和附件进入 Work", "Move this draft to Work", "terminal"),
                .init("review", "打开每日复盘", "Open the daily review", "sun.horizon"),
                .init("agents", "多智能体分组与协作", "Multi-agent groups", "person.2"),
                .init("board","查看组内公告与协作进度","Open your group bulletin board","rectangle.and.paperclip"),
            ]
        }
        if home {
            if agent == .codex {rows.append(.init("goal","启动 Codex 持久目标","Start a persistent Codex goal","target","目标"))}
            rows.append(.init("timer","在 Jarvis 设置定时任务","Schedule a Jarvis task","clock"))
            if agent != .antigravity {rows.append(.init("schedule","在 Jarvis 设置定时任务","Schedule a Jarvis task","calendar"))}
        }
        if agent == .antigravity {
            rows += [
                .init("schedule","交给反重力的定时任务命令","Use Antigravity’s native scheduler","calendar","任务"),
                .init("swarm","并行会话，可能消耗较多额度","Parallel agent sessions · high usage","person.3","任务"),
                .init("run-workflow","运行指定工作流","Run an Antigravity workflow","flowchart","任务"),
                .init("agy-customizations","查看反重力的自定义选项","Explore Antigravity customizations","gearshape"),
                .init("antigravity-guide","查阅反重力使用指南","Read the Antigravity guide","book"),
                .init("browser", "请求浏览器智能体完成网页任务", "Ask the browser agent to work on the web", "globe", "任务"),
                .init("grill-me", "让智能体通过提问澄清计划", "Ask questions to clarify the plan", "questionmark.bubble", "任务"),
                .init("teamwork", "通过 Antigravity 安排并行协作", "Coordinate a team in Antigravity", "person.2", "任务"),
                .init("boost", "让 Antigravity 协调复杂任务", "Use the Antigravity orchestrator", "bolt", "任务"),
                .init("learn", "提取本轮可复用的经验", "Capture reusable lessons", "book", "内容"),
            ]
        }
        rows += [
            .init("memory", "选择或搜索 Jarvis 记忆", "Select or search Jarvis memories", "book.closed"),
            .init("search", "打开 Jarvis 全局搜索", "Search Jarvis", "magnifyingglass"),
            .init("todo", "创建待办，保存前可以编辑", "Prepare a new to-do", "checkmark.circle"),
            .init("todos", "打开待办列表", "Show to-dos", "checklist"),
            .init("recap", "打开每日复盘与生成入口", "Open reviews and generation", "sun.horizon"),
            .init("dream", "打开整理进度与记录", "View Dreaming activity", "moon.stars"),
            .init("connectors", "管理数据来源与授权", "Manage sources and permissions", "cable.connector"),
            .init("settings", "打开 Jarvis 设置", "Open settings", "gearshape"),
        ]
        return rows
    }
    static let aliases = [
        "bulletin":"board", "team":"agents", "sessions": "resume", "status": "context", "agent": "agents", "subagents": "agents", "memories": "memory",
        "files": "attach", "provider": "model", "reasoning": "effort", "access": "permissions", "fast": "speed",
        "models": "model", "mcps": "mcp", "branch": "fork",
    ]
    static func skills(_ agent: WorkAgent, folder: URL?) async -> [Self] {
        await Task.detached(priority: .utility) {
            let paths: [String]
            switch agent {
            case .codex: paths = [".agents/skills", ".codex/skills"]
            case .claude: paths = [".claude/skills"]
            case .dsh: paths = [".dsh/skills"]
            case .antigravity: paths = [".agents/skills", ".gemini/skills", ".gemini/antigravity/skills"]
            }
            var rows = [Self]()
            var used = Set(palette(home: false, agent: agent).map(\.id) + palette(home: true, agent: agent).map(\.id))
            for root in [folder, WorkBridge.home].compactMap({ $0 }) {
                for path in paths {
                    let url = agent == .dsh && root == WorkBridge.home
                        ? DSHRuntime.home.appendingPathComponent("skills")
                        : root.appendingPathComponent(path)
                    let dirs =
                        (try? FileManager.default.contentsOfDirectory(
                            at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
                    for dir in dirs {
                        let name = dir.lastPathComponent
                        guard
                            name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,90}$"#, options: .regularExpression) != nil,
                            FileManager.default.isReadableFile(atPath: dir.appendingPathComponent("SKILL.md").path),
                            used.insert(name).inserted
                        else { continue }
                        rows.append(
                            .init(
                                name, agent.title + " 技能，补充要求后发送", agent.title + " skill · add instructions",
                                "wand.and.stars", "指令", skill: true))
                    }
                }
            }
            if agent == .claude {
                for root in [folder, WorkBridge.home].compactMap({ $0 }) {
                    let directory = root.appendingPathComponent(".claude/commands", isDirectory:true)
                    guard let entries = FileManager.default.enumerator(at: directory,
                        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                    for case let file as URL in entries.prefix(1024) where file.pathExtension.lowercased() == "md" {
                        guard let props = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                              props.isRegularFile == true, props.isSymbolicLink != true else { continue }
                        let parts = file.deletingPathExtension().pathComponents.dropFirst(directory.pathComponents.count)
                        let name = parts.joined(separator: ":")
                        guard name.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9:_.-]{0,119}$"#, options:.regularExpression) != nil,
                              used.insert(name).inserted else { continue }
                        rows.append(.init(name, "Claude Code 自定义命令", "Claude Code custom command",
                                          "wand.and.stars","指令",skill:true))
                    }
                }
            }
            return rows.sorted { $0.id < $1.id }
        }.value
    }
    static func parts(_ text: String) -> (String, String)? {
        guard text.first == "/" else { return nil }
        let token = text.dropFirst().prefix(while: { !$0.isWhitespace })
        guard !token.isEmpty, !token.contains("/") else { return nil }
        let name = String(token).lowercased()
        return (
            aliases[name] ?? name,
            String(text.dropFirst(token.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
    static func task(_ command: String, argument: String, english: Bool) -> String? {
        switch command {
        case "compact":
            return english
                ? "Summarize the conversation into decisions, constraints, work completed and next steps. Do not modify files."
                : "请把本轮上下文精简为决定、约束、已完成工作和下一步，不修改文件。"
        case "plan":
            return (english ? "Plan first. Wait for my confirmation before making changes.\n" : "请先拟定计划，等我确认再执行。\n")
                + argument
        case "goal":
            return (english ? "Work toward the following goal and verify the result.\n" : "请围绕以下目标执行，并核对验收结果。\n")
                + argument
        case "init":
            return english
                ? "Read this workspace and draft project instructions for review, without overwriting files."
                : "阅读当前工作区并起草项目说明供我审核，不覆盖任何文件。"
        case "review":
            return
                (english
                ? "Review the changes here. List issues and tests in priority order. Do not edit files.\n"
                : "请审查工作区改动，按优先级说明问题与测试，不修改文件。\n") + argument
        default: return nil
        }
    }
}

enum ChatPanel: String, Identifiable {
    case models, usage, mcp, skills, context, resume, permissions, help, diff
    var id: String { rawValue }
}

extension WorkSession {
    var catalog: [ChatCommand] {
        var used=Set<String>()
        let current=providerFolder==folder && providerCatalogAgent==agent ? providerCatalog : []
        let localSkills = remoteServerID == nil ? installedSkills : []
        return (ChatCommand.palette(home:homeEditor,agent:agent)+current+localSkills)
            .filter{used.insert($0.id.lowercased()).inserted}
    }
    var skillCatalog: [ChatCommand] { catalog.filter(\.skill) }
    func branch(into destination: WorkSession) {
        destination.changeMemory(memoryScope)
        destination.toolsEnabled = toolsEnabled
        destination.lines = lines
        destination.output = output
        destination.journals = journals
        if !lines.isEmpty {
            destination.bindConfiguration(configuration ?? ConversationConfiguration(agent, options))
        } else {
            destination.options = options
        }
        destination.copyContext(from: self)
    }
}

extension JarvisStore {
    func commandNavigation(_ name: String, _ rest: String) -> Bool {
        switch name {
        case "todo": tasks(rest)
        case "todos":
            section = .jarvis
            mode = .tasks
        case "recap":
            section = .jarvis
            mode = .review
        case "dream":
            section = .jarvis
            mode = .dream
        case "connectors": navigate(.page(.connectors))
        case "search": showSearch = true
        case "settings": showSettings = true
        default: return false
        }
        return true
    }
}
