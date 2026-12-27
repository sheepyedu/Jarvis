import JarvisMobileCore
import SwiftUI

struct MobileDreamView: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.colorScheme) private var scheme
    private var digest: MobileDreamDigest { app.data.dreamDigest ?? .init() }
    var body: some View {
        ScrollPage {
            HStack(spacing: 10) {
                MobileAuroraView(dreaming: true).frame(width: 117, height: 132)
                    .insetAurora()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Dreaming").font(.system(.title, design: .rounded, weight: .bold))
                    if let date = digest.nextRun, date > Date() {
                        HStack(spacing: 5) {
                            Text(app.t("下次整理", "Next run"))
                            Text(date, style: .timer).monospacedDigit()
                        }.font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text(app.t("等待电脑安排", "Waiting for Mac")).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(app.t("最近一次整理", "Latest digest"), systemImage: "moon.stars").font(.headline)
                    Spacer()
                    if let date = digest.at { Text(date, style: .time).font(.caption).foregroundStyle(.secondary) }
                }
                Text(digest.summary.isEmpty ? app.t("还没有整理摘要。", "No digest yet.") : digest.summary).lineSpacing(5)
                Button {
                    if app.submit("dream.trigger", ["kind": "incremental"], risk: true) != nil, !app.demo {
                        app.notify(app.t("整理请求已加入队列", "Dreaming request queued"))
                    }
                } label: {
                    Label(app.t("立即触发整理", "Start Dreaming"), systemImage: "sparkles")
                }.actionStyle(.creative).tourTarget(4)
            }.tile()
            if !(digest.proposals + digest.questions).isEmpty {
                Text(app.t("请你确认", "For your review")).font(.headline).padding(.leading, 5)
            }
            ForEach(digest.proposals + digest.questions) { item in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        BriefingGlyph(
                            symbol: item.kind == "question" ? "questionmark.bubble" : "wand.and.stars", color: .indigo)
                        Text(item.question ?? item.title).font(.headline)
                    }
                    Text(item.body).font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 24) {
                        action(item, "accept", app.t("采纳", "Accept"))
                        action(item, "snooze", app.t("稍后", "Later"))
                        action(item, "dismiss", app.t("忽略", "Dismiss"))
                    }
                }.tile()
            }
        }
    }
    private func action(_ item: MobileDreamProposal, _ key: String, _ title: String) -> some View {
        Button(title) { app.submit("dream.action", ["item_id": .string(item.id), "decision": .string(key)]) }
            .font(.subheadline.weight(.semibold)).foregroundStyle(key == "accept" ? app.accent : Color.secondary)
            .hitArea().accessibilityHint(item.question ?? item.title)
            .accessibilityIdentifier("dream." + item.id + "." + key)
    }
}
