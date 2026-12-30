import SwiftUI

struct MaterialApprovalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: JarvisStore
    let request: MaterialApproval
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(app.t("确认发送并整理", "Confirm analysis")).font(.title2.bold())
            Text(app.t("本次会把下列版本的正文、标题及相关记忆发送给当前模型。读过的版本也可在首页完整访问模式中按需回查。取消后不会自动发送。",
                       "Send these versions, titles and related memories to the current model for this pass. Home with Full Access may look up versions read in this pass. Cancel to keep them local."))
            Label("Codex · " + request.provider, systemImage: "person.crop.circle")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(request.files) { file in
                        HStack {
                            Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if request.repairs.contains(MaterialDream.reference(file)) {
                                Text(app.t("撤权后重整", "Recheck")).foregroundStyle(.orange)
                            }
                        }
                        Text(file.updatedAt, format: .dateTime.year().month().day().hour().minute().second())
                            .font(.caption).foregroundStyle(.secondary)
                        Divider()
                    }
                }
            }
            HStack {
                Spacer()
                Button(app.t("暂不发送", "Not now")) { dismiss() }.keyboardShortcut(.cancelAction)
                    #if JARVIS_TODO_WINDOW_TEST
                    .windowTarget("material-defer")
                    #endif
                Button(app.t("确认发送", "Send once")) {
                    dismiss()
                    confirm()
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("materials.confirm")
                #if JARVIS_TODO_WINDOW_TEST
                .windowTarget("material-once")
                #endif
            }
        }.padding(24).sheetBounds(width: 510, height: 410)
    }
}

struct MaterialPages: View {
    @EnvironmentObject private var app: JarvisStore
    let row: DreamEvidence
    @State private var offsets = [0]
    @State private var window: DreamV4Index.WindowSlice?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let window {
                HStack {
                    Text("L\(window.startLine)–L\(window.endLine) · \(window.endOffset)/\(window.totalChars)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button(app.t("上一页", "Previous")) { offsets.removeLast() }.disabled(offsets.count < 2)
                    Button(app.t("下一页", "Next")) {
                        if let next = window.nextOffset { offsets.append(next) }
                    }.disabled(window.nextOffset == nil)
                }
                Text(verbatim: window.text).lineSpacing(4)
            } else { ProgressView().controlSize(.small) }
        }.task(id: offsets.last) {
            let offset = offsets.last ?? 0
            window = nil
            let next = await Task.detached {
                DreamV4Index.readWindow(text: row.text, offset: offset, maxChars: 3000, includeTableHints: false)
            }.value
            if !Task.isCancelled { window = next }
        }
    }
}
