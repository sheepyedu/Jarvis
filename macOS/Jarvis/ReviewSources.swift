import SwiftUI

/// Both entry points edit the same preference, independently of synchronization and
/// the scopes granted to the Home agent or to automatic Dreaming.
struct ReviewSourcesButton: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var hub = ConnectorHub.shared
    @AppStorage(ReviewActivitySelection.key) private var stored = ReviewActivitySelection.standard
    @State private var editing = false
    var inReview = false

    var body: some View {
        let title = inReview ? app.t("选择来源", "Sources") : app.t("复盘来源", "Review sources")
        Button {
            editing = true
        } label: {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: inReview ? "slider.horizontal.3" : "chart.bar.xaxis")
                    .fixedSize()
                Image(systemName: inReview ? "slider.horizontal.3" : "chart.bar.xaxis")
                    .frame(width: 16).accessibilityLabel(title)
            }
        }
        .buttonStyle(QuietPill(compact: true))
        .accessibilityIdentifier("review.sources")
        .help(app.t("选择复盘活动分布中的来源", "Choose which sources appear in Activity by hour"))
        .sheet(isPresented: $editing) {
            ReviewSourcesSheet(items: hub.items, initial: ReviewActivitySelection(stored)) { choice in
                stored = choice.stored
            }
        }
    }
}

struct ReviewSourcesSheet: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.dismiss) private var dismiss
    let items: [ConnectorInfo]
    let save: (ReviewActivitySelection) -> Void
    @State private var selection: ReviewActivitySelection

    init(items: [ConnectorInfo], initial: ReviewActivitySelection, save: @escaping (ReviewActivitySelection) -> Void)
    {
        self.items = items
        self.save = save
        _selection = State(initialValue: initial)
    }

    private var ordered: [ConnectorInfo] {
        ReviewActivitySelection.ordered(Set(items.filter { ConnectorAccount($0.id) == nil || $0.connected }.map(\.id))).compactMap { id in items.first { $0.id == id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                BriefingGlyph(symbol: "chart.bar.xaxis", color: Aizuri.accent)
                Text(app.t("复盘来源", "Review sources")).font(.title2.weight(.semibold))
                Spacer()
                let count = ordered.filter { selection.sources.contains($0.id) }.count
                let active = selection.readable(in: items).count
                Text(app.t("已选 \(count) 项 · 已启用 \(active) 项", "\(count) selected · \(active) active"))
                    .monospacedDigit().font(.callout).foregroundStyle(Aizuri.secondary)
            }
            Text(
                app.t(
                    "选择「活动分布」和手动简报里要按小时统计的来源。你可以先勾选，连接器启用并完成授权后，图表会显示对应数据。",
                    "Choose which sources to count by hour in the chart and manual review. You can select a source now and see its totals once it is enabled and authorized."
                )
            )
            .font(.callout).foregroundStyle(Aizuri.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                Toggle(app.t("全选","Select all"),isOn:Binding(
                    get:{selection.allSelected(in:ordered)},set:{selection.selectAll($0,in:ordered)}
                )).toggleStyle(.checkbox).fontWeight(.semibold).disabled(ordered.isEmpty)
                    .accessibilityIdentifier("review.all")
                    .help(app.t("选择全部已列出的来源，包括尚未启用的来源。不会更改授权。","Select all listed sources, including inactive ones. Does not grant access."))
                Button(app.t("清空", "Clear")) { selection.sources = [] }
                Spacer()
                Button(app.t("恢复默认", "Restore defaults")) {
                    selection = ReviewActivitySelection(ReviewActivitySelection.standard)
                }
            }
            .buttonStyle(.borderless).font(.callout)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    group(ordered.filter { $0.dreamEnabled && !$0.issue }, title: app.t("已启用", "Active"))
                    group(
                        ordered.filter { !$0.dreamEnabled || $0.issue },
                        title: app.t("可预选 · 启用后自动显示", "Available to preselect · Shown when active"))
                }.padding(.horizontal, 2).padding(.bottom, 4)
            }
            HStack {
                Text(app.t("仅统计本机已同步的记录。", "Only records synced to this Mac are counted."))
                    .font(.caption).foregroundStyle(Aizuri.secondary)
                Spacer()
                Button(app.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(app.t("完成", "Done")) {
                    save(selection)
                    dismiss()
                }.buttonStyle(SheetPrimary()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).sheetBounds(width: 676, height: 524).sheetTint(Aizuri.accent)
    }

    @ViewBuilder
    private func group(_ rows: [ConnectorInfo], title: String) -> some View {
        if !rows.isEmpty {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(Aizuri.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(rows) { item in row(item) }
            }
        }
    }

    private func row(_ item: ConnectorInfo) -> some View {
        let title = DaySignal.title(item.id, english: app.english)
        let needsScope = item.id == "wechat" && !item.wechatDreaming
        let basis = needsScope ? app.t("请在微信连接器开启「加入整理与首页检索」",
            "Enable Dreaming and Home search in WeChat settings.") : DaySignal.basis(item.id, english: app.english)
        let selected = selection.sources.contains(item.id)
        let status: String? =
            if !item.connected { app.t("未连接", "Not linked") } else if item.paused {
                app.t("已暂停", "Paused")
            } else if !item.selected { app.t("未启用", "Off") } else if item.issue { app.t("需检查", "Check access") }
            else if needsScope { app.t("待授权", "Needs access") } else
            { nil }
        return Toggle(
            isOn: Binding(
                get: { selection.sources.contains(item.id) },
                set: { enabled in
                    if enabled { selection.sources.insert(item.id) } else { selection.sources.remove(item.id) }
                }
            )
        ) {
            HStack(spacing: 9) {
                ConnectorLogo(id: item.id, size: 25)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(title).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                        if item.thirdParty {ThirdPartyMark()}
                        if let status { Text(status).font(.caption2).foregroundStyle(Aizuri.secondary).fixedSize() }
                    }
                    Text(basis).font(.caption).lineLimit(1).minimumScaleFactor(0.82).foregroundStyle(Aizuri.secondary)
                }
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.switch).controlSize(.small)
        .padding(.horizontal, 11).frame(height: 56)
        .background(selected ? app.accent.opacity(0.08) : Color.primary.opacity(0.038), in: .rect(cornerRadius: 13))
        .accessibilityIdentifier("review.source." + item.id).help(basis)
    }
}
