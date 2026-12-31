import SwiftUI

struct TodoOriginIcon: View {
    let id: String
    var size: CGFloat = 26
    var body: some View {
        switch id {
        case "jarvis": WorkAppIcon().frame(width: size, height: size)
        case "manual", "legacy", "tasks", "done":
            let symbol =
                id == "legacy"
                ? "clock" : (id == "manual" ? "pencil" : (id == "tasks" ? "square.stack.3d.up.fill" : "checkmark"))
            RoundedRectangle(cornerRadius: size * 0.27).fill(
                (id == "done" ? Color.teal : id == "tasks" ? Color.indigo : Color.gray).gradient
            )
            .overlay(
                Image(deskIcon: symbol).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white)
            )
            .frame(width: size, height: size)
        default: ConnectorLogo(id: id, size: size)
        }
    }
}

struct TodoSourceButton: View {
    let item: JournalTodo
    @State private var showing = false
    @EnvironmentObject var app: JarvisStore
    private var sources: [TodoProof] {
        if let proofs = item.proofs, !proofs.isEmpty { return proofs }
        return [
            TodoProof(
                id: item.id.uuidString, appID: "legacy", date: item.created,
                summary: app.t("这条待办创建时未记录来源。", "The source was not recorded when this task was created."),
                excerpt: "", mine: nil)
        ]
    }
    var body: some View {
        let name = item.privateTaskID == nil ? TrackingPolicy.name(sources[0].appID, app.english) : app.t("私密任务","Private task")
        Button {
            showing = true
        } label: {
            TodoOriginIcon(id: "jarvis")
                .frame(width: 32, height: 32)
                .overlay(alignment: .bottomTrailing) {
                    if sources.count > 1 {
                        Text("+\(sources.count-1)").deskFont(.system(size: 9, weight: .bold, design: .rounded))
                            .padding(.horizontal, 3).frame(height: 14)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(.primary.opacity(0.15)))
                            .offset(x: 4, y: 2)
                    }
                }.contentShape(Rectangle())
        }.deskButtonCursors(.plain)
            .help(app.t("查看来源摘要 · ", "View evidence · ") + name)
            .accessibilityLabel(app.t("查看待办来源 · ", "Task source · ") + name)
            .deskPopover(isPresented: $showing, arrowEdge: .trailing) {
                if item.privateTaskID != nil {
                    Label(app.t("私密任务，仅在本机显示。","Private task, shown only on this Mac."),deskIcon:"lock")
                        .padding(18)
                } else {
                    TodoOrigins(title:item.text,reason:item.insight?.reason,proofs:sources,english:app.english)
                }
            }
    }
}

struct TodoOrigins: View {
    let title: String
    let reason: String?
    let proofs: [TodoProof]
    let english: Bool
    @State private var contentHeight: CGFloat = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(english ? "Sources" : "来源摘要").deskFont(.system(size: 16, weight: .semibold))
                Spacer()
                Text(String(proofs.count)).deskFont(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 7).padding(.vertical, 3).background(.primary.opacity(0.065), in: Capsule())
            }
            Text(verbatim: title).deskFont(.system(size: 14, weight: .medium)).lineLimit(3).fixedSize(
                horizontal: false, vertical: true)
            if let reason, !reason.isEmpty {
                Text(verbatim: reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            DeskScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(proofs) { proof in TodoProofRow(proof: proof, english: english) }
                }.padding(.trailing, 3).deskSelectableText()
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        contentHeight = $0
                    }
            }.frame(height: min(322, contentHeight > 0 ? contentHeight + 2 : CGFloat(proofs.count) * 98))
        }.padding(20).frame(width: 388)
    }
}

private struct TodoProofRow: View {
    let proof: TodoProof
    let english: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                TodoOriginIcon(id: proof.appID, size: 21)
                Text(TrackingPolicy.name(proof.appID, english)).deskFont(.system(size: 13, weight: .semibold))
                if let mine = proof.mine, !["manual", "done", "github", "jarvis"].contains(proof.appID) {
                    Text(mine ? (english ? "Sent" : "我发出") : (english ? "Received" : "收到")).deskFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(
                    proof.date.formatted(
                        Date.FormatStyle().month(.abbreviated).day().hour().minute()
                            .locale(Locale(identifier: english ? "en_US" : "zh_CN")))
                ).deskFont(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: proof.summary).deskFont(.system(size: 13)).lineSpacing(3).fixedSize(
                horizontal: false, vertical: true)
            if !proof.excerpt.isEmpty {
                Text(verbatim: "“" + proof.excerpt + "”").deskFont(.system(size: 12)).lineSpacing(2)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 11).overlay(alignment: .leading) {
                        Capsule().fill(.indigo.opacity(0.55)).frame(width: 2)
                    }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
