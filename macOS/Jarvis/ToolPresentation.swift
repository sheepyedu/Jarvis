import SwiftUI

/// Extract displayable metadata, never serialize the RPC body, hidden model
/// reasoning, connector responses, credentials or environment dictionaries.
enum ToolPresentation {
    typealias Object=[String:Any]
    static func title(_ raw:String)->String? {
        let s=raw.split(separator:"\n").first.map(String.init) ?? ""
        guard !s.isEmpty,s.utf8.count<=80,
              s.range(of:#"^[\p{L}\p{N}][\p{L}\p{N}._:/ -]*$"#, options:.regularExpression) != nil else{return nil}
        return scrub(s)
    }
    static func scrub(_ value:String)->String {
        let bounded=String(value.prefix(6000)).trimmingCharacters(in:.whitespacesAndNewlines)
        let secret=#"(?i)(bearer\s+|authorization|api[_ -]?key|password|passphrase|private[_ -]?key|(?:^|[_ -])(?:token|secret)[\s'":=]|sk-[a-z0-9_-]{8,}|gh[pousr]_|://[^/\s]+:[^/\s]+@)"#
        return bounded.components(separatedBy:.newlines).prefix(70).map {
            $0.range(of:secret,options:.regularExpression) == nil ? String($0.prefix(1000)) : "••••"
        }.joined(separator:"\n")
    }
    static func object(_ value:Any?) -> Object? {
        if let value = value as? Object { return value }
        guard let string = value as? String, string.utf8.count <= 131072 else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(string.utf8))) as? Object
    }

    // MCP servers return either structuredContent or a text block containing JSON.
    // Extract only display metadata. Never persist excerpts, bodies, credentials or tool responses.
    static func result(_ item: Object) -> Object {
        let output = object(item["result"] ?? item["output"]) ?? item
        if let value = object(output["structuredContent"] ?? output["structured_content"]) { return value }
        if let value = object(output["content"]) { return value }
        for part in (output["content"] as? [Object] ?? []).prefix(4) {
            let block = part["content"] as? Object ?? part
            if let value = object(block["text"]) { return value }
        }
        return output
    }
    static func toolFailed(_ item: Object) -> Bool {
        let value = result(item)
        return (item["result"] as? Object)?["isError"] as? Bool == true ||
            value["error"] is String || value["error"] is Object || item["error"] is Object
    }
    static func details(_ item:Object, kind:String, tool:String? = nil)->String? {
        var rows=[String]()
        func add(_ value:Any?) {
            guard let value=value as? String else{return}
            let clean=scrub(value)
            if !clean.isEmpty && !rows.contains(clean) {rows.append(clean)}
        }
        let args=object(item["input"] ?? item["rawInput"] ?? item["arguments"]) ?? [:]
        let raw = tool ?? item["tool"] as? String ?? item["name"] as? String ?? kind
        let name = raw.components(separatedBy: "__").last ?? raw
        if let known = HomeTool(rawValue: name), ![.command,.file,.web].contains(known) {
            add(known.rawValue)
            let result = result(item)
            func field(_ key: String, _ value: Any?) {
                if let number = value as? NSNumber { add("\(key) = \(number)") }
                if let text = value as? String {
                    var text = String(text.prefix(260)).replacingOccurrences(of: "\n", with: " ")
                    if key == "directory" { text = (text as NSString).abbreviatingWithTildeInPath }
                    if key == "id" { text = String(text.prefix(8)) }
                    add("\(key) = \(text)")
                }
            }
            if known == .fileSearch, let content = args["content"] as? Bool { field("content",content) }
            for key in ["query","directory","category","kind","field","source","id","day","offset","limit","includeFrozen","action","agent","memory_scope"] {
                field(key,args[key])
            }
            for key in ["category","count","status","next_offset","truncated"] { field(key,result[key]) }
            for key in ["items","links","targets","workers","database_sources"] {
                if let list = result[key] as? [Any] { field(key, list.count) }
            }
            for row in (result["categories"] as? [Object] ?? []).prefix(8) {
                if let key = row["category"] as? String { field(key, row["count"] as? Int) }
            }
            if known == .get, let text = result["text"] as? String { field("characters",text.count) }
            let failure = result["error"] ?? item["error"]
            let error = failure as? Object
            if let code = error?["code"] as? NSNumber { field("error",code) }
            for value in [failure,error?["code"],error?["message"]] {
                if let code = value as? String,
                    code.range(of:#"^[a-z][a-z_]{1,60}$"#, options:.regularExpression) != nil { field("error",code) }
            }
            if let time = item["durationMs"] as? Int { rows.append("\(time) ms") }
            return String(rows.joined(separator:"\n").prefix(6144))
        } else {
            for key in ["command","file_path","path","pattern","query","description","action"] {
                add(item[key] as? String ?? args[key] as? String)
            }
        }
        // Keep edits paired with their tool row, as in Orca's native-chat-edit-cards.
        // A patch is never reconstructed by reading user files from the filesystem.
        func patch(_ old:String?, _ new:String?) {
            guard let old, let new, old != new else{return}
            func lines(_ s:String,_ marker:String)->String {
                if s.isEmpty {return ""}
                return s.prefix(2400).components(separatedBy:"\n").prefix(32).map {marker + $0}.joined(separator:"\n")
            }
            add(lines(old,"-"))
            add(lines(new,"+"))
        }
        if (item["name"] as? String)=="Edit" || kind=="Edit" {
            patch(args["old_string"] as? String,args["new_string"] as? String)
        }
        for key in ["locations","changes"] {
            for row in ((item[key] as? [Object]) ?? []).prefix(12) {
                add(row["path"])
                if kind=="fileChange" || kind=="file_change" {add(row["diff"])}
            }
        }
        if let number=item["exitCode"] as? Int {rows.append("exit \(number)")}
        if let time=item["durationMs"] as? Int {rows.append("\(time) ms")}
        if HomeTool(rawValue:name) == nil, let code=item["error"] as? Object {add(code["code"])}
        if kind=="commandExecution" || kind=="command_execution" {
            add(item["aggregatedOutput"] ?? item["aggregated_output"])
        } else if ["Bash","Read","Grep","Glob","Edit","Write","execute","read","search","edit"].contains(kind) {
            add(item["content"])
            for row in ((item["content"] as? [Object]) ?? []).prefix(5) {
                let part=row["content"] as? Object ?? row
                if part["type"] as? String=="text" {add(part["text"])}
                if row["type"] as? String=="diff" {
                    add(row["path"])
                    patch(row["oldText"] as? String,row["newText"] as? String)
                }
            }
        }
        return rows.isEmpty ? nil : String(rows.joined(separator:"\n").prefix(6144))
    }

    static func readable(_ text: String, en: Bool) -> String {
        let rows = text.components(separatedBy:"\n")
        guard let first = rows.first, let name = HomeTool(rawValue:first) else { return text }
        let labels = ["directory":"搜索目录","query":"关键词","source":"来源","category":"类别","items":"本页命中",
                      "id":"记录编号","count":"记录总数","links":"关联记录","characters":"返回字符数",
                      "day":"日期","limit":"上限","offset":"起始位置","field":"字段","error":"错误",
                      "kind":"类型","status":"状态","next_offset":"下一页起点","database_sources":"数据库来源",
                      "truncated":"结果截断","content":"搜索正文","memory_scope":"记忆范围","agent":"客户端"]
        var lines = rows.map { line -> String in
            guard !en, let separator = line.range(of:" = "), let label = labels[String(line[..<separator.lowerBound])] else { return line }
            return label + "  " + String(line[separator.upperBound...])
        }
        if name == .fileSearch {
            if rows.contains("error = source_unavailable") {
                lines.append(en ? "Choose a readable workspace folder outside protected data." : "请选可读取的工作目录，避开隐藏目录和受保护数据。")
            } else if rows.contains("error = not_found") {
                lines.append(en ? "Check that this folder exists." : "请检查目录是否存在。")
            } else if rows.contains("error = invalid_arguments") {
                lines.append(en ? "Use an absolute folder path and a nonempty keyword." : "请提供完整目录路径和非空关键词。")
            }
        }
        return lines.joined(separator:"\n")
    }
}

struct ToolActivityDetail:View {
    let text:String
    let en:Bool
    @State private var open=false
    private var bodyText: AttributedString {
        var value=AttributedString()
        let lines=ToolPresentation.readable(text, en: en).components(separatedBy:"\n")
        let patch = lines.contains{$0.hasPrefix("@@ ")} ||
            (lines.contains{$0.hasPrefix("+")} && lines.contains{$0.hasPrefix("-")})
        for (index,line) in lines.enumerated() {
            var piece=AttributedString((index > 0 ? "\n":"")+line)
            if patch {
                if line.hasPrefix("+"){piece.foregroundColor = .green}
                if line.hasPrefix("-"){piece.foregroundColor = .red}
                if line.hasPrefix("@@"){piece.foregroundColor = .secondary}
            }
            value.append(piece)
        }
        return value
    }
    var body:some View {
        DisclosureGroup(isExpanded:$open) {
            if open {
                HStack {
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text,forType:.string)
                    } label:{Label(en ? "Copy details":"复制详情",deskIcon:"doc.on.doc")}
                        .buttonStyle(.borderless).deskFont(.caption)
                }
                Text(bodyText).font(.system(.caption,design:.monospaced))
                .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                .padding(9).background(.quaternary.opacity(0.55),in:.rect(cornerRadius:8))
            }
        } label: {
            Text(verbatim:open ? (en ? "Execution details":"执行详情") : String(text.prefix(140)).components(separatedBy:"\n").first ?? "")
                .font(.system(.caption,design:.monospaced)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary)
        }.padding(.leading,21)
    }
}
