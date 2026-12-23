import SwiftUI

/// Present the decision on Home without hiding the user's existing composer or conversation.
struct DreamHomeGate: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var library: MemoryStore
    @ObservedObject private var hub = ConnectorHub.shared

    var body: some View {
        VStack(spacing: 6) {
            if app.needsFirstDream && !app.firstRunning && app.mode == .chat {
                HStack {
                    let all = hub.items.filter(\.dreamEnabled)
                    let ready = all.filter { !$0.issue && $0.lastSync != nil }.count
                    Text(app.t("首次 Dream · 已就绪 \(ready) / \(all.count) 个来源","First Dream · \(ready) of \(all.count) sources ready"))
                         .font(.callout.weight(.medium))
                    Button(app.t("检查权限","Permissions")) { app.firstPanel = .permissions }
                    Button(app.t("核对来源","Check sources")) { app.returnToFirstDream() }
                }.buttonStyle(.borderless).padding(.horizontal,14).padding(.vertical,6)
                .background(.regularMaterial,in:Capsule())
            }
            DeskHome()
        }
    }
}

struct DreamFirstProgress: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var library: MemoryStore
    @ObservedObject private var runtime = DreamRuntime.shared
    @ObservedObject private var hub = ConnectorHub.shared
    @State private var info: DreamingEngine.FirstProgress?
    @State private var hideWaiting = false

    var body: some View {
        if let setup = app.firstDream, let days = setup.days, runtime.history.cursor == nil {
            VStack(alignment: .leading, spacing: 12) {
                if !hideWaiting && (app.account?.signedIn != true || app.homeAccess != .full) {
                    DreamWelcomeCard(
                        connected: hub.items.filter { $0.dreamEnabled }.count, waiting: true,
                        onConnect: { app.navigate(.page(.connectors)) }, onStart: { _ in },
                        onLater: {
                            hideWaiting = true
                            app.mode = .chat
                        }
                    )
                    .frame(maxWidth: .infinity)
                }
                HStack {
                    Label(info?.discovery != nil || app.firstDream?.runID != nil
                        ? app.t("首次整理 · 全部历史", "First pass · All history")
                        : app.t("首次整理 · \(days) 天", "First pass · \(days) days"), systemImage: "moon.stars.fill")
                        .font(.headline).foregroundStyle(.indigo)
                    Spacer()
                    if app.account?.signedIn != true {
                        Button(app.t("登录 Codex", "Sign in to Codex")) { app.showLogin = true }
                    } else if app.homeAccess != .full {
                        Button(app.t("返回首页设置权限", "Change access on Home")) { app.mode = .chat }
                    } else if runtime.paused {
                        Text(app.t("已暂停", "Paused"))
                    } else if runtime.running == nil {
                        Button(app.t("继续整理", "Resume")) { runtime.tick(app: app, memories: library, manual: true) }
                            .disabled(hub.refreshing || app.pending != nil)
                    }
                }
                if let progress=info?.discovery {
                    HStack {
                        if !runtime.paused {ProgressView().controlSize(.small)}
                        Text(progress.detail(app.english)).fontWeight(.medium)
                    }
                    Text(FirstDreamHelp.estimate(app.english)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if progress.indexed>0 {
                        Text(progress.counts(app.english)).monospacedDigit().foregroundStyle(.secondary)
                    }
                } else if let info, info.total > 0 {
                    if let plan=info.distribution,let phase=info.detail(app.english) {
                        HStack {
                            Text(phase).fontWeight(.medium)
                            Spacer()
                            Text(app.t("近 \(plan.days) 天 \(plan.recent) 条 · 更早 \(plan.earlier) 条",
                                       "Last \(plan.days) days \(plan.recent) · Earlier \(plan.earlier)"))
                                .foregroundStyle(.secondary)
                        }.font(.callout).monospacedDigit()
                    }
                    ProgressView(value: Double(min(info.processed, info.total)), total: Double(info.total))
                    Text(
                        app.t(
                            "已提交 \(info.processed) / \(info.total) 条资料 · \(info.pages) 批 · 涉及 \(info.created) 条记忆",
                            "\(info.processed) of \(info.total) events · \(info.pages) batches saved · \(info.created) memories affected"
                        )
                    )
                    .monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text(
                        app.t(
                            "正在检查资料。仅整理已授权且已同步到本机的记录。",
                            "Checking locally synced, authorized records.")
                    )
                    .foregroundStyle(.secondary)
                }
                if let missing = info?.missing, !missing.isEmpty {
                    Text(app.t("等待来源恢复 · ", "Waiting for sources · ") + missing.joined(separator: ", "))
                        .foregroundStyle(.orange)
                }
            }
            .padding(18).background(.primary.opacity(0.035), in: .rect(cornerRadius: 18))
            .task(id: app.home) {
                while !Task.isCancelled {
                    info = try? DreamingEngine.shared.firstProgress(app.home)
                    do { try await Task.sleep(for: .seconds(3)) } catch { break }
                }
            }
        }
    }
}
