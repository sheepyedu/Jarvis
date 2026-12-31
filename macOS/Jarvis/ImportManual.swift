import SwiftUI

struct ImportManual: View {
    @EnvironmentObject private var app: JarvisStore
    @State var page = 0
    @State private var copied = false
    private func t(_ cn: String, _ en: String) -> String { app.t(cn, en) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(deskIcon: "book.pages").foregroundStyle(app.accent)
                Text(t("连接器指南", "Connector guide")).deskFont(.headline)
                Spacer()
                DeskPageTabs(t("连接器指南", "Connector guide"), selection: $page, [
                    .init(0, t("如何导入", "Import")),
                    .init(1, t("编写规范", "Specification")),
                    .init(2, t("示例", "Example"))
                ])
            }
            Divider()
            Group {
                if page == 0 {
                    step(
                        "01", t("选择连接器文件", "Choose a connector file"),
                        t(
                            "把提供方的原始连接器包、Markdown 指南或 JSON 文件拖到上方，也可以点「选择文件」。请先确认文件来自可信来源。",
                            "Drop an original connector package, a Markdown guide or a JSON file above, or click Choose File. Check that you trust the source."
                        ))
                    step(
                        "02", t("核对后导入", "Review and import"),
                        t(
                            "核对名称、读取范围和指南后再确认。导入后可在「已导入」中打开连接器，按指南选择数据或更新设置。",
                            "Check the name, read access and guide before confirming. Open the connector under Imported to select data or adjust settings."
                        ))
                    step(
                        "03", t("编写自己的连接器", "Create your own connector"),
                        t(
                            "用 Markdown 添加一份指南，或用 JSON 同时提供指南和本地只读快照。先保存模板，替换示例内容后再导入。预览不执行脚本，也不会连接网络。普通 ZIP 不受支持。",
                            "Use Markdown for a guide, or JSON for guides and an optional read-only snapshot. Save the template and replace its example contents. Preview runs no scripts or network calls. Arbitrary ZIPs are unsupported."
                        ))
                    step(
                        "04", t("更新和移除", "Refresh or remove"),
                        t(
                            "更新原文件后，打开已导入的来源，点「立即同步」。文件移动后请重新选择。移除只清除 MemoraX Work 保存的指南和绑定，保留原文件。",
                            "After editing the file, open the imported source and click Sync now. Select the file again if moved. Removing it clears MemoraX Work guides and the binding, keeping the original file."
                        ))
                } else if page == 1 {
                    step(
                        "01", "Markdown · UTF-8",
                        t(
                            "使用 .md 或 .markdown，最多 128 KiB。第一行用 # 空格加名称，正文写清数据来源、读取范围、授权、更新和撤销方式。没有一级标题时使用文件名。",
                            "Use .md or .markdown up to 128 KiB. Start with # and a space followed by the name. Explain source, scope, access, refresh and revocation. The filename is used if no level-one heading is found."
                        ))
                    step(
                        "02", "JSON · jarvis.connector.v1",
                        t(
                            "文件最多 2 MiB。format 固定为 jarvis.connector.v1。id 为 2–40 位小写英文字母、数字或连字符，首位为字母。name 最多 60 字符，scope 最多 90 字符。名称和标识不能与已有来源重复。",
                            "Maximum 2 MiB. Use jarvis.connector.v1 as format. id uses 2–40 lowercase letters, digits or hyphens, starting with a letter. Limit name to 60 and scope to 90 characters. Use a unique name and ID."
                        ))
                    step(
                        "03", "guide · agent",
                        t(
                            "这两个字段都必填，各不超过 128 KiB。guide 写用户操作与权限，agent 写数据格式、限制和核验方法。禁止放入密钥、密码或可执行逻辑。顶层仅接受示例中的字段。",
                            "Both are required, up to 128 KiB each. Put setup and permissions in guide, and format, limitations and verification in agent. Never include secrets or executable logic. Only the shown top-level keys are supported."
                        ))
                    step(
                        "04", "records",
                        t(
                            "可选，最多 500 条。每条需有非空 title（最多 200 字符）和 summary 字符串（最多 4,000 字符）。不填时只添加指南。绑定后可另选仅含 records 的 JSON，或沿用同名同 id 的完整文件。",
                            "Optional, up to 500 entries. Each needs a nonempty title (up to 200 characters) and a summary string (up to 4,000). Omit for a guide only. Refresh with a records-only JSON or the full document with matching name and id."
                        ))
                } else {
                    HStack {
                        Text(t("完整的只读连接器", "Read-only connector")).deskFont(.headline)
                        Spacer()
                        Button(copied ? t("已复制", "Copied") : t("复制 JSON", "Copy JSON")) {
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(
                                ConnectorImport.sample(english: app.english), forType: .string)
                        }
                    }
                    Text(verbatim: ConnectorImport.sample(english: app.english)).deskFont(
                        .system(.callout, design: .monospaced)
                    ).padding(13).frame(maxWidth: .infinity, alignment: .leading).background(
                        .black.opacity(0.06), in: .rect(cornerRadius: 10))
                    Text(
                        t(
                            "保存为 reading-log.json。导入后应看到 1 条示例。修改 summary 后同步并核对内容。若失败，请检查必填字段、大小和路径。",
                            "Save as reading-log.json. Expect one record. Edit summary, sync and verify the change. Check required fields, size and path if it fails."
                        )
                    ).foregroundStyle(.secondary)
                }
            }.textSelection(.enabled)
        }.padding(19)
        .deskCard(18, lightFill: Color.primary.opacity(0.035), lightBorder: Color.clear)
    }
    private func step(_ number: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number).deskFont(.caption.monospacedDigit().bold()).foregroundStyle(app.accent).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).deskFont(.body.weight(.semibold))
                Text(text).deskFont(.callout).foregroundStyle(.secondary).lineSpacing(3).fixedSize(
                    horizontal: false, vertical: true)
            }
        }
    }
}
