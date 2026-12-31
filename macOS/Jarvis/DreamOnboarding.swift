import SwiftUI

/// This view only reports an explicit choice. The host owns all scheduling,
/// authorization, persistence and navigation, including the waiting state.
struct DreamWelcomeCard: View {
    let connected: Int
    let waiting: Bool
    let onConnect: () -> Void
    let onStart: (Int) -> Void
    let onLater: () -> Void

    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let days = DreamSetup.defaultDays

    private var sources: String {
        guard connected > 0 else { return app.t("尚未连接来源", "No sources connected") }
        return app.t("已连接 \(connected) 个来源", connected == 1 ? "1 source connected" : "\(connected) sources connected")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                DreamWelcomeMark(waiting: waiting)
                VStack(alignment: .leading, spacing: 3) {
                    Text(
                        waiting
                            ? app.t("等待首次追溯", "Waiting to get started")
                            : app.t("首次追溯 · 全部历史", "First pass · All history")
                    )
                    .deskFont(.system(size: 21, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                    Text(sources).deskFont(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            if waiting {
                Text(
                    app.t(
                        "已启用首次自动追溯。请登录 Codex，将首页权限设为「完全访问」。资料就绪后，MemoraX Work 会自动开始整理。",
                        "Your first pass is enabled. Sign in to Codex and set Home to Full access. MemoraX Work will start when your records are ready."
                    )
                )
                .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(
                        app.t(
                            "先确认资料范围，再确认开始。全部历史按时间排列，近 30 天单独标出。初稿经核对和补正后保存。",
                            "Review your sources and confirm the start. MemoraX Work highlights the last 30 days on a complete timeline and verifies a first draft before saving."
                        )
                    ).fixedSize(horizontal: false, vertical: true)
                }
            }
            Label {
                Text(
                    app.t(
                        "近 30 天和更早的已授权资料片段会提交给当前登录的 Codex，可能消耗账户用量。",
                        "Excerpts from the last 30 days and earlier authorized records go to your signed-in Codex account and may count toward your usage."
                    )
                )
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(deskIcon: "info.circle")
            }
            .deskFont(.callout).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    later
                    Spacer(minLength: 0)
                    connect
                    if !waiting && (connected > 0 || app.firstDream?.stage == .deferred) { start }
                }
                VStack(alignment: .leading, spacing: 10) {
                    if !waiting && (connected > 0 || app.firstDream?.stage == .deferred) { start }
                    HStack(spacing: 10) {
                        connect
                        later
                    }
                }
            }.deskActionGroup()
            .padding([.horizontal, .bottom], -DeskActionStyle.iconRadius)
        }
        .multilineTextAlignment(.leading)
        .padding(23)
        .frame(maxWidth: 560, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: shape)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.92), in: shape)
        .background {
            shape.fill(.black.opacity(scheme == .dark ? 0.20 : 0.07)).blur(radius: 18).offset(y: 7)
        }
        .overlay(shape.strokeBorder(.primary.opacity(0.09)))
        .tint(app.accent)
    }

    private var later: some View {
        Button(app.t("稍后", "Later"), action: onLater)
            .fixedSize()
            .accessibilityIdentifier("dream.later")
    }
    private var connect: some View {
        Button(action: onConnect) {
            Label(app.t("连接器", "Connectors"), deskIcon: "square.grid.2x2")
        }
        .buttonStyle(QuietPill()).fixedSize()
        .accessibilityIdentifier("dream.connect")
    }
    private var start: some View {
        Button(app.t("开始首次追溯", "Start review")) { onStart(days) }
            .buttonStyle(.deskPrimary).fixedSize()
            .accessibilityIdentifier("dream.start")
    }
}

private struct DreamWelcomeMark: View {
    @EnvironmentObject private var app: JarvisStore
    let waiting: Bool
    var body: some View {
        Image(deskIcon: waiting ? "clock" : "moon.stars.fill")
            .font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .background(
                LinearGradient(colors: [app.accent, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

struct DreamPickHeader: View {
    let onHome: () -> Void
    @EnvironmentObject private var app: JarvisStore
    var body: some View {
        HStack(spacing: 12) {
            Image(deskIcon: "moon.stars.fill").font(.title2).foregroundStyle(app.accent)
                .accessibilityHidden(true)
            Text(
                app.t(
                    "打开「用于 MemoraX Work」并完成同步。准备好后，点「首次 Dream」核对范围并确认开始。",
                    "Enable and sync your sources. Choose First Dream when ready, then review and confirm."
                )
            )
            .fixedSize(horizontal: false, vertical: true).lineSpacing(2)
            Spacer(minLength: 0)
            Button(action: onHome) {
                Label(app.t("首次 Dream", "First Dream"), deskIcon: "arrow.right")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(QuietPill(compact: true)).fixedSize()
            .accessibilityIdentifier("dream.home")
        }
        .padding(.vertical, 12).padding(.horizontal, 16)
        .background(app.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
}
