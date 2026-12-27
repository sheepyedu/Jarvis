import JarvisMobileCore
import SwiftUI

struct WorkLaunchSheet: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var agent: MobileWorkAgent = .codex
    @State private var access: MobileAccessLevel = .readOnly
    @State private var confirmingFullAccess = false
    @State private var expanded = false
    private var valid: Bool {
        !app.workDraft.clean.isEmpty && allowed(access) && MobileAppStore.validWorkFolder(folder)
    }
    @State private var folder = ""
    @State private var scope = "off"
    private var cap: MobileAccessLevel { app.data.maxMobileAccess }
    private var history: String { "work.last." + (app.mac?.id ?? "demo") }
    private func allowed(_ level: MobileAccessLevel) -> Bool {
        level.rank <= cap.rank && (level != .workspaceWrite || [.codex, .dsh].contains(agent))
    }
    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            SheetHeader(app.t("发起 Work", "New Work"))
            ScrollPage {
                VStack(alignment: .leading, spacing: 11) {
                    Text(app.t("任务", "Task")).font(.headline)
                    TextField(app.t("希望智能体完成什么？", "What should the agent do?"), text: $app.workDraft, axis: .vertical)
                        .accessibilityIdentifier("work.prompt").lineLimit(3...9).padding(13).background(.secondary.opacity(0.075), in: .rect(cornerRadius: 14))
                    HStack {
                        Label(app.t("智能体", "Agent"), systemImage: "terminal")
                        Spacer()
                        Picker(app.t("智能体", "Agent"), selection: $agent) {
                            ForEach(MobileWorkAgent.allCases, id: \.self) { a in Text(a.title).tag(a) }
                        }.labelsHidden()
                    }.frame(minHeight: 44)
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        TextField(app.t("Mac 的项目目录（可选）", "Mac project folder (optional)"), text: $folder)
                            .accessibilityIdentifier("work.folder").textInputAutocapitalization(.never).autocorrectionDisabled()
                    }.field()
                    if !MobileAppStore.validWorkFolder(folder) {
                        Text(app.t("请填写绝对路径或以 ~/ 开头的路径。", "Enter an absolute path or start with ~/."))
                            .font(.footnote).foregroundStyle(.red)
                    }
                }.tile()
                DisclosureGroup(isExpanded: $expanded) {
                    HStack {
                        Text(app.t("访问权限", "Access"))
                        Spacer()
                        Picker(app.t("访问权限", "Access"), selection: $access) {
                            ForEach(MobileAccessLevel.allCases.filter(allowed), id: \.self) { level in
                                Text(level.name(app.english, agent: agent)).tag(level)
                            }
                        }.labelsHidden()
                    }.frame(minHeight: 44)
                    Label(app.t("Mac 授权上限", "Mac limit") + " · " + cap.name(app.english), systemImage: "lock.shield")
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                    HStack {
                        Text(app.t("记忆范围", "Memory"))
                        Spacer()
                        Picker(app.t("记忆范围", "Memory"), selection: $scope) {
                            Text(app.t("不使用", "Off")).tag("off")
                            Text(app.t("工作", "Work")).tag("work")
                            Text(app.t("工作与生活", "Work & life")).tag("combined")
                        }.labelsHidden()
                    }.frame(minHeight: 44)
                } label: {
                    HStack(spacing: 12) {
                        BriefingGlyph(symbol: "lock.shield", color: access == .fullAccess ? .orange : .indigo)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(app.t("权限与记忆", "Access & memory")).font(.headline).foregroundStyle(Color.primary)
                            Text(access.name(app.english, agent: agent) + " · " +
                                 (scope == "off" ? app.t("不使用记忆", "Memory off")
                                  : scope == "work" ? app.t("工作记忆", "Work memory") : app.t("工作与生活", "Work & life")))
                                .font(.subheadline).foregroundStyle(Color.secondary)
                        }
                    }.frame(minHeight: 44)
                }.tile()
                if !app.online {
                    Label(app.t("Mac 离线，恢复连接后发送。超过 5 分钟需再次确认。",
                                "Offline. Sends on reconnect, with confirmation after 5 minutes."), systemImage: "clock")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button {
                if access == .fullAccess { confirmingFullAccess = true } else { launch() }
            } label: {
                Label(app.demo ? app.t("启动演示任务", "Start demo task")
                      : app.online ? app.t("交给 Mac 执行", "Run on Mac") : app.t("加入发件箱", "Add to outbox"),
                      systemImage: "arrow.up.right")
            }.actionStyle()
            .accessibilityIdentifier("work.launch").disabled(!valid)
            .padding(.horizontal, 20).padding(.vertical, 10)
        }
        .onAppear {
            let saved = app.demo ? [] : UserDefaults.standard.stringArray(forKey: history) ?? []
            if saved.count == 3 {
                agent = MobileWorkAgent(rawValue: saved[0]) ?? .codex
                folder = saved[1]
                if let level = MobileAccessLevel(rawValue: saved[2]), level != .fullAccess, allowed(level) { access = level }
            } else if app.demo {
                folder = "~/Projects/Jarvis"
                access = .workspaceWrite
            }
        }
        .confirmationDialog(app.t("允许完全访问 Mac？", "Allow full access on Mac?"),
                            isPresented: $confirmingFullAccess, titleVisibility: .visible) {
            Button(app.t("允许并执行", "Allow and run"), role: .destructive) { launch() }
        } message: {
            Text(app.t("智能体可在项目目录之外读写文件。", "The agent can read and write files outside the project folder."))
        }
        .onChange(of: agent) { _, _ in if !allowed(access) { access = .readOnly } }
        .onChange(of: cap) { _, _ in if !allowed(access) { access = .readOnly } }
    }
    private func launch() {
        guard valid else { return }
        var body: MobileBody = [
            "agent": .string(agent.rawValue), "access": .string(access.rawValue),
            "memory_scope": .string(scope), "prompt": .string(app.workDraft.clean),
        ]
        if !folder.clean.isEmpty { body["cwd"] = .string(folder.clean) }
        guard app.submit("work.launch", body, risk: true) != nil else { return }
        app.workDraft = ""
        if !app.demo { UserDefaults.standard.set([agent.rawValue, folder.clean, access.rawValue], forKey: history) }
        dismiss()
        app.notify(app.t("已加入 Work 队列", "Work request queued"))
    }
}
