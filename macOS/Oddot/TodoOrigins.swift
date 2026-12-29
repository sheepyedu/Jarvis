import SwiftUI

struct TodoOriginIcon: View {
    let id: String
    var size: CGFloat = 26
    var body: some View {
        switch id {
        case "oddot": Prism().frame(width: size, height: size)
        case "manual", "legacy", "tasks", "done":
            let symbol =
                id == "legacy"
                ? "clock" : (id == "manual" ? "pencil" : (id == "tasks" ? "square.stack.3d.up.fill" : "checkmark"))
            RoundedRectangle(cornerRadius: size * 0.27).fill(
                id == "done" ? Aizuri.azurite : id == "tasks" ? Aizuri.indigo : Aizuri.secondary
            )
            .overlay(
                Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(id == "manual" || id == "legacy" ? Aizuri.onAction : Aizuri.washi)
            )
            .frame(width: size, height: size)
        default: ConnectorLogo(id: id, size: size)
        }
    }
}

struct TodoSourceButton: View {
    let inspection: TodoInspection
    let inspect: () -> Void
    @EnvironmentObject var app: OddotStore

    var body: some View {
        let proofs = inspection.proofs
        let name = inspection.locked ? app.t("仅限本机", "Local only")
            : proofs.first.map { TrackingPolicy.name($0.appID, app.english) } ?? app.t("未记录来源", "No recorded source")
        let hint = app.t("查看待办来源 · ", "Task source · ") + name
        Button(action: inspect) {
            TodoOriginIcon(id: "oddot")
                .frame(width: 32, height: 32)
                .overlay(alignment: .bottomTrailing) {
                    if proofs.count > 1 {
                        Text("+\(proofs.count - 1)").font(.system(size: 9, weight: .bold, design: .rounded))
                            .padding(.horizontal, 3).frame(height: 14)
                            .foregroundStyle(Aizuri.ink).printSurface(Aizuri.surface, radius: 4)
                            .offset(x: 4, y: 2)
                    }
                }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(hint).accessibilityLabel(hint)
            #if ODDOT_TODO_WINDOW_TEST
            .windowTarget("source")
            #endif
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
                Text(english ? "Sources" : "来源摘要").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text(String(proofs.count)).font(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 7).padding(.vertical, 3).background(Aizuri.well, in: .rect(cornerRadius: 5))
            }
            Text(verbatim: title).font(.system(size: 14, weight: .medium)).lineLimit(3).fixedSize(
                horizontal: false, vertical: true)
            if let reason, !reason.isEmpty {
                Text(verbatim: reason).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(proofs) { proof in TodoProofRow(proof: proof, english: english) }
                }.padding(.trailing, 3).textSelection(.enabled)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        contentHeight = $0
                    }
            }.frame(height: min(322, contentHeight > 0 ? contentHeight + 2 : CGFloat(proofs.count) * 98))
        }.padding(20).frame(width: 388)
    }
}

struct TodoProofRow: View {
    let proof: TodoProof
    let english: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                TodoOriginIcon(id: proof.appID, size: 21)
                Text(TrackingPolicy.name(proof.appID, english)).font(.system(size: 13, weight: .semibold))
                if let mine = proof.mine, !["manual", "done", "github", "oddot"].contains(proof.appID) {
                    Text(mine ? (english ? "Sent" : "我发出") : (english ? "Received" : "收到")).font(.caption)
                        .foregroundStyle(Aizuri.secondary)
                }
                Spacer(minLength: 4)
                Text(
                    proof.date.formatted(
                        Date.FormatStyle().month(.abbreviated).day().hour().minute()
                            .locale(Locale(identifier: english ? "en_US" : "zh_CN")))
                ).font(.caption).foregroundStyle(Aizuri.secondary)
            }
            if let summary = TodoInspection.clean(proof.summary) {
                Text(verbatim: summary).font(.system(size: 13)).lineSpacing(3).fixedSize(
                    horizontal: false, vertical: true)
            }
            if let excerpt = TodoInspection.clean(proof.excerpt) {
                Text(verbatim: "“" + excerpt + "”").font(.system(size: 12)).lineSpacing(2)
                    .foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 11).overlay(alignment: .leading) {
                        Rectangle().fill(Aizuri.accent).frame(width: 2)
                    }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
