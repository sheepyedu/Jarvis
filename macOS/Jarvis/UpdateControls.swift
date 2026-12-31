import SwiftUI

extension AppUpdater.State {
    fileprivate func title(_ english: Bool) -> String {
        switch self {
        case .idle: return english ? "Software Update" : "软件更新"
        case .checking: return english ? "Checking for updates…" : "正在检查更新…"
        case .current: return english ? "MemoraX Work is up to date" : "已是最新版本"
        case .available: return english ? "Update available" : "有新版本可用"
        case .downloading: return english ? "Downloading update…" : "正在下载更新…"
        case .waiting: return english ? "Ready to restart" : "已下载，等待重启"
        case .installing: return english ? "Installing update…" : "正在安装更新…"
        case .failed: return english ? "Update unsuccessful" : "更新未完成"
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .idle, .current: "arrow.down.circle"
        case .available: "arrow.down.circle.fill"
        case .checking: "arrow.triangle.2.circlepath"
        case .downloading: "arrow.down"
        case .waiting: "arrow.clockwise.circle.fill"
        case .installing: "gearshape.2"
        case .failed: "arrow.down.circle"
        }
    }

    fileprivate var busy: Bool { self == .checking || self == .downloading || self == .installing }
}

/// The title-bar control only opens the update panel. Opening it never initiates a download.
struct UpdateButton: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var updater = AppUpdater.shared
    @State private var presented = false
    @State private var over = false

    var body: some View {
        let state = updater.state
        let label = state == .failed ? app.t("软件更新","Software Update") : state.title(app.english)
        let highlight = state == .available || state == .waiting
        Button {
            presented.toggle()
        } label: {
            Group {
                if state.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(deskIcon: state.symbol)
                        .font(.system(size: highlight ? 18 : 16, weight: .medium))
                        .foregroundStyle(highlight ? app.accent : Color.secondary)
                }
            }
            .frame(width: 30, height: 29)
            .background(.primary.opacity(over || presented ? 0.08 : 0), in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .deskButtonCursors(.plain).onHover { over = $0 }
        .help(label).accessibilityLabel(app.t("软件更新", "Software Update")).accessibilityValue(label)
        .deskPopover(isPresented: $presented, arrowEdge: .trailing) {
            UpdateControls(inSettings: false).padding(19).frame(width: 364)
        }
    }
}

/// Shared by Settings and the sidebar. All operations are delegated to the updater.
struct UpdateControls: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @ObservedObject private var updater = AppUpdater.shared
    let inSettings: Bool
    @AppStorage(ReleaseFeed.directRetryPreference) private var directRetry = true

    private static let localSignature = (try? ReleaseFeed.designated(Bundle.main.bundleURL).1.hasPrefix("cdhash ")) == true
    static var version: String {
        let info = Bundle.main.infoDictionary
        let name = info?["CFBundleShortVersionString"] as? String ?? "Dev"
        return name
    }
    private func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    private var state: AppUpdater.State { updater.state }
    private var checked: String {
        guard let date = updater.lastChecked else { return t("尚未检查更新", "Not yet checked") }
        let format = Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale)
        return t("上次检查  ", "Last checked  ") + date.formatted(format)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                WorkAppIcon().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.title(app.english)).deskFont(.system(size: 16, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("MemoraX Work  ·  " + Self.version).foregroundStyle(.secondary).deskFont(.callout)
                }
                Spacer(minLength: 0)
                if state.busy {
                    ProgressView().controlSize(.small)
                } else if state == .current {
                    Image(deskIcon: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
                } else if state == .failed {
                    Image(deskIcon: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title2)
                }
            }
            if let offer = updater.offer, [.available, .downloading, .waiting, .installing].contains(state) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(verbatim: "MemoraX Work " + offer.version)
                            .deskFont(.headline).lineLimit(2)
                        Spacer(minLength: 4)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(offer.bytes), countStyle: .file))
                            .foregroundStyle(.secondary).deskFont(.callout).fixedSize()
                    }
                    let notes = offer.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !notes.isEmpty {
                        Text(t("更新内容", "Release notes")).deskFont(.caption).foregroundStyle(.secondary)
                        DeskScrollView {
                            Text(verbatim: notes).deskSelectableText().lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.deskScrollGutters(13).scrollBounceBehavior(.basedOnSize)
                            .frame(height: inSettings ? 120 : 86)
                    }
                }
                .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                .background(app.accent.opacity(0.065), in: RoundedRectangle(cornerRadius: 13))
            }
            if state == .downloading {
                HStack {
                    ProgressView(value: updater.fraction, total: 1).progressViewStyle(.linear)
                    Text(updater.fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit().deskFont(
                        .caption)
                }
            }
            if state == .waiting || state == .failed || (state == .available && updater.detail != nil) {
                let explanation =
                    updater.detail
                    ?? (state == .failed
                        ? t("请稍后重试。", "Please try again later.")
                        : t("待当前工作结束后安装。", "Installation will resume when MemoraX Work is idle."))
                Text(verbatim: explanation).deskFont(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).deskSelectableText()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(checked).deskFont(.caption).foregroundStyle(.secondary)
                buttons
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                if inSettings {
                    if Self.localSignature {
                        Label(t("本机构建更新后，系统可能再次要求授予磁盘访问或辅助功能权限。","This local build may need disk access or Accessibility approval again after updating."),deskIcon:"info.circle")
                            .deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    Toggle(
                        t("官方更新站超时时允许直连重试一次", "Allow one direct retry if the official site times out"),
                        isOn: $directRetry
                    )
                    .toggleStyle(.switch).controlSize(.small).deskFont(.callout)
                }
                Toggle(t("自动下载并安装", "Automatically download and install"), isOn: $updater.automatic)
                    .toggleStyle(.switch).controlSize(.small).deskFont(.headline)
                    .disabled(state == .installing)
                Text(
                    t(
                        "启动时及每 4 小时检查更新。关闭后仍会检查，需手动下载。验证通过后，将在空闲时安装并重启。",
                        "Checks on launch and every four hours. When off, download manually. Verified updates install and restart when idle."
                    )
                ).deskFont(.callout).lineSpacing(2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 9) {
            switch state {
            case .waiting:
                Button(inSettings ? t("关闭设置并重试安装", "Close Settings and retry") : t("重试安装", "Retry installation")) {
                    dismiss()
                    updater.closeForUpdate()
                }.buttonStyle(.deskPrimary)
            case .available:
                Button(t("下载并更新", "Download update")) { updater.download() }
                    .buttonStyle(.deskPrimary)
                Button(t("重新检查", "Check again")) { updater.check() }
            case .checking, .downloading, .installing:
                EmptyView()
            case .idle, .current, .failed:
                Button(state == .failed ? t("重新检查", "Check again") : t("检查更新", "Check for updates")) {
                    updater.check()
                }.buttonStyle(.deskPrimary)
            }
        }.deskActionGroup()
    }
}
