import AppKit
import SwiftUI

/// Small local lexer for display. Does not evaluate code or fetch grammars.
/// Keep the original source for copying, even when rendering is folded.
enum WorkCodeColors {
    private static let words: Set<String> = Set(
        """
        actor as async await break case catch class const continue def default defer delete do else enum export extension
        false final finally for from func function guard if implements import in init interface is lambda let new nil
        nonisolated null of private protocol public return self static struct switch this throw throws true try type
        typealias undefined var void when where while with yield and or not pass none end then fi done echo select
        insert update into values join limit order by table create distinct inner outer left right group having
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let ordinary = try? NSRegularExpression(
        pattern:
            #"(?m)//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\\n])*`|#?[a-zA-Z_]\w*|\b(?:0x[0-9a-fA-F]+|\d+\.?\d*)\b"#
    )
    private static let shell = try? NSRegularExpression(
        pattern: #"(?m)#[^\n]*|"(?:\\.|[^"\\\n])*"|'[^'\n]*'|\$\w+|[a-zA-Z_]\w*|\b\d+\b"#)
    private static let markup = try? NSRegularExpression(
        pattern: #"<!--[\s\S]*?-->|</?[a-zA-Z][\w:-]*|[a-zA-Z-]+(?=\s*=)|"[^"]*"|'[^']*'|/?>"#)
    private static let sql = try? NSRegularExpression(
        pattern: #"--[^\n]*|/\*[\s\S]*?\*/|"[^"]*"|'[^']*'|[a-zA-Z_]\w*|\b\d+\b"#)

    static func colorize(_ code: String, language: String, dark: Bool = false) -> AttributedString {
        let scanner: NSRegularExpression?
        switch language {
        case "yaml", "yml", "toml", "sh", "bash", "zsh", "shell", "python", "py", "ruby", "rb":
            scanner = shell
        case "html", "htm", "xml", "svg", "text/html": scanner = markup
        case "sql", "sqlite", "postgresql": scanner = sql
        case "js", "javascript", "jsx", "ts", "tsx", "typescript", "swift", "java", "c", "cpp", "c++",
            "cs", "rust", "rs", "go",
            "css", "json", "jsonc", "kotlin", "dart", "php":
            scanner = ordinary
        default: scanner = nil
        }
        guard let scanner, code.utf8.count < 64 * 1024 else { return AttributedString(code) }
        func color(_ light: Int, _ night: Int) -> NSColor {
            let rgb = dark ? night : light
            return NSColor(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        let keyword = color(0x7935B9, 0xDE9DFE)
        let string = color(0x006C58, 0x75D6BE)
        let number = color(0x9F4812, 0xFDB781)
        let name = color(0x165DAB, 0x8AB8FF)
        let comment = color(0x616C7E, 0xABB6C6)
        let source = code as NSString
        let rich = NSMutableAttributedString(string: code)
        var count = 0
        scanner.enumerateMatches(in: code, range: NSRange(location: 0, length: source.length)) {
            match, _, stop in
            guard let range = match?.range else { return }
            count += 1
            if count > 3000 {
                stop.pointee = true
                return
            }
            let token = source.substring(with: range)
            guard let char = token.first else { return }
            let ink: NSColor
            if ["//", "/*", "<!--", "--"].contains(where: token.hasPrefix)
                || (char == "#" && scanner === shell)
            {
                ink = comment
            } else if "\"'`".contains(char) {
                ink = string
            } else if char.isNumber {
                ink = number
            } else if scanner === markup {
                ink = (char == "<" || token.hasSuffix(">")) ? keyword : name
            } else if words.contains(token.lowercased()) {
                ink = keyword
            } else if char.isUppercase || char == "$" {
                ink = name
            } else {
                return
            }
            rich.addAttribute(.foregroundColor, value: ink, range: range)
        }
        return (try? AttributedString(rich, including: \.appKit)) ?? AttributedString(code)
    }
}

struct WorkCopy: View {
    let text: String
    let title: String
    @State private var copied = false

    var body: some View {
        Button {
            let board = NSPasteboard.general
            board.clearContents()
            copied = board.setString(text, forType: .string)
        } label: {
            Image(deskIcon: copied ? "checkmark" : "doc.on.doc")
                .frame(width: 22, height: 21)
        }
        .buttonStyle(DeskActionStyle())
        .foregroundStyle(copied ? Color.green : Color.secondary)
        .help(title)
        .accessibilityLabel(title)
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
            copied = false
        }
    }
}

/// A byte cursor keeps forward paging independent of the total number of lines.
/// Advance by whole Characters so CRLF, emoji and combining marks survive page boundaries.
struct CodeSlice {
    let text:String
    let next:Int?

    init(_ source:String, start:Int) {
        let bytes=source.utf8
        let cursor=bytes.index(bytes.startIndex,offsetBy:max(0,start),limitedBy:bytes.endIndex)
        let first=cursor.flatMap { String.Index($0,within:source) } ?? source.startIndex
        var end=first, lastBreak=first, lines=0
        while end != source.endIndex && lines < 96 {
            let after=source.index(after:end)
            if bytes.distance(from:first,to:after) > 8192 && end != first {
                if lastBreak != first { end=lastBreak }
                break
            }
            if source[end].isNewline { lastBreak=after; lines += 1 }
            end=after
        }
        text=String(source[first..<end])
        next=end == source.endIndex ? nil : bytes.distance(from:bytes.startIndex,to:end)
    }
}

struct PagedCode:View {
    let source:String
    let language:String
    let english:Bool
    let textSize:CGFloat
    let wrapped:Bool
    @Environment(\.chatFontSize) private var chatSize
    @Environment(\.colorScheme) private var scheme
    @State private var starts=[0]

    var body:some View {
        let slice=CodeSlice(source,start:starts.last ?? 0)
        VStack(alignment:.leading,spacing:0) {
            if starts.count > 1 || slice.next != nil {
                HStack(spacing:10) {
                    Text(english ? "Page \(starts.count)" : "第 \(starts.count) 页").monospacedDigit()
                    Spacer()
                    Button(english ? "Previous" : "上一页") { if starts.count > 1 { starts.removeLast() } }
                        .disabled(starts.count == 1)
                    Button(english ? "Next" : "下一页") { if let next=slice.next { starts.append(next) } }
                        .disabled(slice.next == nil)
                }.deskFont(.caption).padding(.horizontal,12).padding(.top,8)
            }
            let sourceText = TranscriptProse(value: WorkCodeColors.colorize(slice.text, language: language, dark: scheme == .dark),
                                             size: chatSize == nil ? nil : textSize)
                .font(.system(size:textSize,design:.monospaced))
                .fixedSize(horizontal:!wrapped,vertical:true)
                .padding(14)
            if wrapped { sourceText.frame(maxWidth:.infinity,alignment:.leading) }
            else { DeskScrollView(.horizontal) { sourceText } }
        }.onChange(of:source) { _,_ in if starts.count > 1 { starts=[0] } }
    }
}

struct WorkCodePanel: View {
    let snippet: WorkMarkdown.Snippet
    let english: Bool
    @State private var preview = false
    @State private var enlarged = false
    @State private var expanded = false
    @State private var wrapped = false
    @Environment(\.chatFontSize) private var chatSize
    @State private var customSize: CGFloat?
    private var textSize: CGFloat { customSize ?? chatSize ?? 13 }
    @Environment(\.transcriptQuote) private var quote
    @State private var visible = false
    @Environment(\.colorScheme) private var scheme

    private var sourceControls: some View {
        HStack(spacing:8) {
            let label = wrapped ? (english ? "Disable line wrap" : "取消自动换行") : (english ? "Wrap lines" : "自动换行")
            Button { wrapped.toggle() } label: {
                Image(deskIcon:"return").frame(width:20,height:20)
                    .foregroundStyle(wrapped ? Color.accentColor : Color.secondary)
            }.buttonStyle(DeskActionStyle()).help(label).accessibilityLabel(label)
            DeskMenu {
                if let quote {
                    DeskMenuAction(english ? "Quote code in draft" : "引用代码到草稿") { quote(snippet) }
                    DeskMenuSeparator()
                }
                DeskMenuAction(english ? "Larger text" : "增大字号") { customSize = min(23, textSize + 2) }.disabled(textSize >= 23)
                DeskMenuAction(english ? "Smaller text" : "减小字号") { customSize = max(11, textSize - 2) }.disabled(textSize <= 11)
                DeskMenuAction(english ? "Reset text size" : "恢复默认字号") { customSize = nil }.disabled(customSize == nil)
            } label: {
                Image(deskIcon:"ellipsis.circle").frame(width:20,height:20)
            }.fixedSize()
                .accessibilityLabel(english ? "Code actions" : "代码操作")
                .accessibilityIdentifier("chat.code.actions")
                .deskTooltip(english ? "Code actions" : "代码操作")
        }
    }

    let streaming: Bool
    init(snippet: WorkMarkdown.Snippet, english: Bool, showPreview: Bool, streaming: Bool = false) {
        self.streaming = streaming
        self.snippet = snippet
        self.english = english
        _preview = State(initialValue: showPreview || snippet.diagram)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let raw = snippet.code
        let supportsPreview = snippet.supportsPreview && !streaming
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(deskIcon: snippet.html ? "globe" : "chevron.left.forwardslash.chevron.right")
                    .foregroundStyle(.secondary)
                Text(snippet.language.isEmpty ? (english ? "Code" : "代码") : snippet.language.uppercased())
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if (snippet.html || snippet.diagram) && !snippet.closed {
                    Text(english ? "Missing closing fence" : "代码围栏未闭合").deskFont(.caption).foregroundStyle(.secondary)
                } else if supportsPreview {
                    Button {
                        preview.toggle()
                    } label: {
                        Label(
                            preview ? (english ? "Source" : "源码") : (english ? "Preview" : "预览"),
                            deskIcon: preview ? "chevron.left.forwardslash.chevron.right" : "eye"
                        )
                        .deskFont(.callout.weight(.medium)).fixedSize()
                    }.buttonStyle(.borderless)
                    Button {
                        enlarged = true
                    } label: {
                        Image(deskIcon: "arrow.up.left.and.arrow.down.right")
                            .frame(width: 20, height: 20)
                    }.buttonStyle(DeskActionStyle(subdued: true)).help(english ? "Large preview" : "放大预览")
                }
                if !streaming && !(preview && supportsPreview) { sourceControls }
                WorkCopy(text: raw, title: english ? "Copy code" : "复制代码")
            }.padding(.horizontal, 12).frame(height: 36)
                .background(.primary.opacity(0.035))
            Divider()
            if preview && supportsPreview {
                Group {
                    if visible {
                        if snippet.diagram { ChatDiagram(source:raw,en:english) }
                        else {WorkPreview(html:raw)}
                    } else { Color.clear }
                }.frame(height: 332)
                Divider()
                Text(WorkPreview.note(english))
                    .deskFont(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 9)
            } else {
                let lines = raw.split(maxSplits: 24, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                let fold =
                    (!streaming || raw.utf8.count > 32768) && lines.count > 24 && !(lines.last?.isEmpty ?? true)
                let display =
                    fold && !expanded
                    ? lines.prefix(24).joined(separator: "\n")
                    : (raw.last == "\n" ? String(raw.dropLast()) : raw)
                PagedCode(source:display,language:snippet.language,english:english,textSize:textSize,wrapped:wrapped)
                if fold {
                    Divider()
                    Button {
                        expanded.toggle()
                    } label: {
                        Label(
                            expanded ? (english ? "Collapse" : "收起代码") : (english ? "Show all code" : "展开全部代码"),
                            deskIcon: expanded ? "chevron.up" : "chevron.down"
                        )
                        .deskFont(.callout).padding(.horizontal, 14).padding(.vertical, 9)
                    }.buttonStyle(.borderless)
                }
            }
        }
        .background(scheme == .dark ? Color.white.opacity(0.047) : Color.primary.opacity(0.03))
        .clipShape(shape).overlay(shape.strokeBorder(.primary.opacity(0.09)).allowsHitTesting(false))
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .deskSheet(isPresented: $enlarged) { WorkPreviewSheet(html: raw, english: english,diagram:snippet.diagram) }
    }
}
