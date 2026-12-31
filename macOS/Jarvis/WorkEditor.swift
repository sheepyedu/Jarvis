import AppKit
import SwiftUI

/// Plain text stays editable. Local URLs and bitmap clipboard payloads become removable chips.
@MainActor final class WorkTextView: NSTextView {
    static let minimumDraftHeight: CGFloat = 36
    private static let maximumDraftHeight: CGFloat = 142
    static let draftGutter: CGFloat = 14
    // A click can move the insertion point without starting a text edit.
    // Read the final responder after AppKit finishes handing focus over.
    var focusChanged: ((Bool) -> Void)?
    private func reportFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window else { return }
            focusChanged?(window.firstResponder === self)
        }
    }
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        reportFocus()
        return true
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        reportFocus()
        return true
    }

    // The SwiftUI binding intentionally lags the IME. Draw against the same
    // text storage as the marked string, including cancellation and replacement.
    var hint = "" { didSet { if hint != oldValue { needsDisplay = true } } }
    var showsHint: Bool { !hint.isEmpty && textStorage?.length == 0 && !hasMarkedText() }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsHint else { return }
        let origin = textContainerOrigin
        (hint as NSString).draw(in: NSRect(origin: origin, size: NSSize(
            width: max(0, bounds.width - 2 * origin.x), height: bounds.height - origin.y)),
            withAttributes: [.font: font ?? NSFont.systemFont(ofSize: CGFloat(ChatTypography.defaultSize)),
                             .foregroundColor: NSColor.placeholderTextColor])
    }
    // A long streaming reply can invalidate the SwiftUI host many times
    // without changing the draft. Never retain draft text in this cache.
    private var measured = [CGFloat: CGFloat]()
    private var measuredFont: NSFont?
    #if JARVIS_MEMORY_TEST
    private(set) var layoutPasses = 0
    #endif
    func resetHeight() { measured.removeAll(keepingCapacity: true) }
    func fittingDraftHeight(forWidth width: CGFloat? = nil) -> CGFloat? {
        guard !hasMarkedText(), let layout = layoutManager, let area = textContainer else { return nil }
        let width = width ?? area.containerSize.width
        guard width.isFinite && width > 0 else { return nil }
        if measuredFont != font {
            resetHeight()
            measuredFont = font
        }
        if let cached = measured[width] { return cached }
        #if JARVIS_MEMORY_TEST
        layoutPasses += 1
        #endif
        let used: CGFloat
        if textStorage?.length == 0 {
            used = 0
        } else if width == area.containerSize.width {
            layout.ensureLayout(for: area)
            used = layout.usedRect(for: area).height
        } else {
            // On the first layout the editor may still have zero width. Measure
            // the proposed width against the same storage without resizing the
            // live text container or moving the insertion point.
            let probe = NSTextContainer(containerSize: NSSize(width: width, height: .greatestFiniteMagnitude))
            probe.lineFragmentPadding = area.lineFragmentPadding
            let layout = NSLayoutManager()
            layout.addTextContainer(probe)
            guard let textStorage else { return nil }
            textStorage.addLayoutManager(layout)
            defer { textStorage.removeLayoutManager(layout) }
            let visible = CGRect(x: 0, y: 0, width: width, height: Self.maximumDraftHeight)
            layout.ensureLayout(forBoundingRect: visible, in: probe)
            used = layout.usedRect(for: probe).height
        }
        let height = min(Self.maximumDraftHeight, max(Self.minimumDraftHeight, ceil(used) + 12))
        if measured.count >= 4 { resetHeight() }
        measured[width] = height
        return height
    }
    override func setMarkedText(_ text: Any, selectedRange: NSRange, replacementRange: NSRange) {
        resetHeight()
        super.setMarkedText(text, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }
    override func unmarkText() {
        resetHeight()
        super.unmarkText()
        needsDisplay = true
    }
    override func didChangeText() {
        resetHeight()
        super.didChangeText()
        needsDisplay = true
    }
    var send: () -> Void = {}
    var alternate: () -> Void = {}
    var picker: (UInt16) -> Bool = { _ in false }
    var accept: ([URL]) -> Void = { _ in }
    var bitmap: (Data) -> Void = { _ in }
    override func keyDown(with event: NSEvent) {
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        if editShortcut(event) { return }
        let flags = event.modifierFlags
        if [36, 76].contains(event.keyCode) {
            if event.isARepeat {return}
            let modifiers=flags.intersection([.shift,.option,.command,.control])
            if modifiers == .shift {
                insertText("\n", replacementRange: selectedRange())
            } else if modifiers == .command {
                alternate()
            } else if !modifiers.isEmpty {
                super.keyDown(with:event)
            } else if !picker(event.keyCode) {
                send()
            }
        } else if !flags.contains(.command) && !flags.contains(.shift) && picker(event.keyCode) {
            return
        } else {
            super.keyDown(with: event)
        }
    }
    // An NSHostingView can run without a standard Edit menu. Limit this
    // fallback to Command-V on the editable first responder, never controls
    // in another window or an active IME composition.
    #if JARVIS_MEMORY_TEST
    var fixturePasteboard: NSPasteboard?
    #endif
    private func editShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command,.shift,.control,.option]) == [.command],
              isEditable, !hasMarkedText(), !isHiddenOrHasHiddenAncestor, let window, window.firstResponder === self,
              event.window == nil || event.window === window else { return false }
        // A SwiftUI sheet or a small test host need not own a standard Edit menu.
        // Keep standard text actions with the actual focused editor.
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch key {
        case "a": selectAll(nil)
        case "c" where selectedRange().length > 0: copy(nil)
        case "x" where selectedRange().length > 0: cut(nil)
        case "v": paste(nil)
        case "" where event.keyCode == 9: paste(nil)
        default: return false
        }
        return true
    }
    private var canAttach: Bool { NSPasteboard.general.availableType(from: ChatTransfer.pasteTypes) != nil }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) && canAttach { return true }
        return super.validateUserInterfaceItem(item)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, !hasMarkedText(), event.modifierFlags.contains(.command) {
            if [36, 76].contains(event.keyCode),event.modifierFlags.intersection([.shift,.option,.control]).isEmpty {
                if !event.isARepeat {alternate()}
                return true
            }
            if editShortcut(event) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        #if JARVIS_MEMORY_TEST
        let board = fixturePasteboard ?? NSPasteboard.general
        #else
        let board = NSPasteboard.general
        #endif
        if attach(from: board) { return }
        if board.availableType(from: [.string]) != nil, readSelection(from: board, type: .string) { return }
        super.paste(sender)
    }
    func attach(from board: NSPasteboard) -> Bool {
        ChatTransfer.paste(board, files: accept, image: bitmap)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.availableType(from: ChatTransfer.pasteTypes) != nil
            || super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        attach(from: sender.draggingPasteboard) || super.performDragOperation(sender)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: ChatTransfer.pasteTypes) != nil { return .copy }
        return super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: ChatTransfer.pasteTypes) != nil { return .copy }
        return super.draggingUpdated(sender)
    }
}
extension WorkSession {
    func pasteImage(_ data: Data) {
        guard files.count < 32, data.count < 24 * 1024 * 1024, !data.isEmpty else {
            error = JarvisLanguage.text("图片或附件数量超限", "Attachment limit")
            return
        }
        #if JARVIS_SANDBOX
        let url = SandboxRuntime.scratchDirectory.appendingPathComponent(
            "Jarvis-Paste-" + UUID().uuidString + ".png")
        #else
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Jarvis-Paste-" + UUID().uuidString + ".png")
        #endif
        do {
            try data.write(to: url, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            temporaryFiles.insert(url)
            attach([url])
        } catch { self.error = JarvisLanguage.text("无法读取剪贴板图片", "Clipboard image unavailable") }
    }
    func chooseFiles(_ folder: Bool) {
        let panel = NSOpenPanel()
        panel.directoryURL = self.folder
        panel.canChooseFiles = !folder
        panel.canChooseDirectories = folder
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { intake(panel.urls) }
    }
}

private enum ParkedEditorKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var homeEditorParked: Bool {
        get { self[ParkedEditorKey.self] }
        set { self[ParkedEditorKey.self] = newValue }
    }
}

private struct WorkEditorField: NSViewRepresentable {
    @Binding var text: String
    @Binding var focus: Bool
    @Binding var selection: NSRange
    let work: WorkSession
    let submit: () -> Void
    let cli: Bool
    let alternate: () -> Void
    let picker: (UInt16) -> Bool
    let focusRequest: Int
    let hint: String
    class Coordinator: NSObject, NSTextViewDelegate {
        var editor: WorkEditorField
        var typeface: DeskTypeface?
        var updating = false
        var wantedFocus = false
        var previousRequest = -1
        init(_ editor: WorkEditorField) { self.editor = editor }
        func textDidChange(_ notification: Notification) {
            guard !updating, let v = notification.object as? WorkTextView, !v.hasMarkedText() else { return }
            editor.text = v.string
            editor.selection = v.selectedRange()
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let v = notification.object as? WorkTextView, !v.hasMarkedText() else { return }
            editor.selection = v.selectedRange()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> DeskEditorScrollView {
        let scroll = DeskEditorScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: WorkTextView.minimumDraftHeight))
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        let v = WorkTextView(frame: scroll.contentView.bounds)
        v.minSize = NSSize(width: 0, height: WorkTextView.minimumDraftHeight)
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        v.textContainer?.containerSize = NSSize(
            width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        v.setAccessibilityIdentifier("chat.editor")
        v.importsGraphics = false
        v.isRichText = false
        v.allowsUndo = true
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false
        v.drawsBackground = false
        v.textColor = .labelColor
        v.insertionPointColor = .labelColor
        v.isVerticallyResizable = true
        v.isHorizontallyResizable = false
        v.autoresizingMask = [.width]
        v.textContainerInset = NSSize(width: WorkTextView.draftGutter, height: 5)
        v.textContainer?.widthTracksTextView = true
        v.textContainer?.lineFragmentPadding = 0
        v.delegate = context.coordinator
        // Install actions once per text view. Each action resolves the
        // current binding and session, even when SwiftUI reuses this editor.
        let coordinator = context.coordinator
        v.focusChanged = { [weak coordinator] focused in
            guard let coordinator, coordinator.editor.focus != focused else { return }
            coordinator.editor.focus = focused
        }
        v.send = { [weak v, weak coordinator] in
            guard let editor = coordinator?.editor, let v, !v.hasMarkedText() else { return }
            if editor.text != v.string { editor.text = v.string }
            editor.submit()
        }
        v.alternate = { [weak coordinator] in coordinator?.editor.alternate() }
        v.picker = { [weak coordinator] key in coordinator?.editor.picker(key) ?? false }
        v.accept = { [weak coordinator] in coordinator?.editor.work.intake($0) }
        v.bitmap = { [weak coordinator] in coordinator?.editor.work.loadImage($0) }
        v.registerForDraggedTypes(ChatTransfer.pasteTypes + [.string])
        v.setAccessibilityLabel(work.homeEditor ? "Jarvis" : "Work")
        scroll.documentView = v
        return scroll
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: DeskEditorScrollView, context: Context) -> CGSize? {
        // SwiftUI recreates the field on chat changes. Return its final height
        // in this layout pass, before displaying the restored draft.
        guard let view = scroll.documentView as? WorkTextView,
              let width = proposal.width, width.isFinite else { return nil }
        let height = view.fittingDraftHeight(forWidth: width - 2 * view.textContainerInset.width)
        return CGSize(width: width, height: height ?? max(scroll.frame.height, WorkTextView.minimumDraftHeight))
    }
    func updateNSView(_ scroll: DeskEditorScrollView, context: Context) {
        guard let v = scroll.documentView as? WorkTextView else { return }
        scroll.useSystemBar(context.environment.accessibilityVoiceOverEnabled)
        let coordinator = context.coordinator
        coordinator.editor = self
        let returningToChat = scroll.isHidden && !context.environment.homeEditorParked
        if scroll.isHidden != context.environment.homeEditorParked {
            scroll.isHidden = context.environment.homeEditorParked
            if scroll.isHidden && v.window?.firstResponder === v { v.window?.makeFirstResponder(nil) }
        }
        v.hint = hint
        coordinator.updating = true
        defer { coordinator.updating = false }
        let typeface = context.environment.deskTypeface
        let size = context.environment.chatFontSize ?? CGFloat(ChatTypography.defaultSize)
        if (coordinator.typeface != typeface || v.font?.pointSize != size), !v.hasMarkedText() {
            coordinator.typeface = typeface
            v.font = cli ? .monospacedSystemFont(ofSize: size, weight: .regular)
                         : typeface.font(for: .systemFont(ofSize: size))
            v.resetHeight()
            scroll.invalidateIntrinsicContentSize()
        }
        if v.string != text && !v.hasMarkedText() {
            let old = v.string
            let insertion = old.isEmpty || text.hasPrefix(old)
            v.string = text
            v.resetHeight()
            scroll.invalidateIntrinsicContentSize()
            v.setSelectedRange(
                NSRange(location: insertion ? text.utf16.count : min(selection.location, text.utf16.count), length: 0)
            )
            if v.selectedRange() != selection {
                let range = v.selectedRange()
                DispatchQueue.main.async { [weak v, weak coordinator] in
                    if v?.string == text && v?.selectedRange() == range { coordinator?.editor.selection = range }
                }
            }
            v.scrollRangeToVisible(v.selectedRange())
        }
        let requested = coordinator.previousRequest != focusRequest
        defer {
            coordinator.wantedFocus = focus
            coordinator.previousRequest = focusRequest
        }
        if ((focus && !coordinator.wantedFocus) || requested || returningToChat) && v.window?.firstResponder !== v {
            DispatchQueue.main.async { [weak v] in
                guard let v, !v.isHiddenOrHasHiddenAncestor, let window=v.window, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                if returningToChat, window.firstResponder is NSTextView {return}
                window.makeFirstResponder(v)
            }
        }
    }
}

struct WorkEditor: View {
    @ObservedObject var work: WorkSession
    @Binding var text: String
    @Binding var focused: Bool
    let en: Bool
    let submit: () -> Void
    let alternate: () -> Void
    @State private var choice = 0
    @State private var dismissed = false
    @State private var caret = NSRange(location: 0, length: 0)
    @State private var matches: [URL] = []
    @State private var category = 0
    @State private var hover: Int?
    @State private var recalled = -1
    @State private var heldDraft = ""
    let prompt: String?
    init(
        work: WorkSession, text: Binding<String>, focused: Binding<Bool>, en: Bool, submit: @escaping () -> Void,
        alternate: @escaping () -> Void, prompt: String? = nil
    ) {
        self.work = work
        _text = text
        _focused = focused
        self.en = en
        self.submit = submit
        self.alternate = alternate
        self.prompt = prompt
    }
    var word: String {
        let part = (text as NSString).substring(to: min(caret.location, text.utf16.count))
        guard caret.length == 0, part.last?.isWhitespace == false else { return "" }
        let item = String(part.split(whereSeparator: \.isWhitespace).last ?? "")
        return item.hasPrefix("@")
            || ((item.hasPrefix("/") || (work.agent == .codex && item.hasPrefix("$"))) && item == part
                && !item.dropFirst().contains("/"))
            ? item : ""
    }
    var commands: [ChatCommand] {
        guard word.hasPrefix("/") || word.hasPrefix("$") else { return [] }
        let q = String(word.dropFirst())
        let local = [
            "memory", "search", "todo", "todos", "recap", "dream", "work", "connectors", "settings", "agents", "board", "orca",
        ]
        let all: [ChatCommand]
        if word.hasPrefix("$") || category == 2 {
            all = work.skillCatalog
        } else if category == 1 {
            let catalog = work.catalog
            all = local.compactMap { name in catalog.first { $0.id == name && !$0.skill } }
        } else {
            all = work.catalog
        }
        if q.isEmpty { return all }
        let matches = all.filter {
            $0.id.localizedCaseInsensitiveContains(q) || $0.zh.contains(q)
                || $0.en.localizedCaseInsensitiveContains(q) || ChatCommand.aliases[q] == $0.id
        }
        return matches.sorted { lhs, rhs in
            func rank(_ item: ChatCommand) -> Int { item.id == q ? 0 : item.id.hasPrefix(q) ? 1 : 2 }
            return rank(lhs) < rank(rhs)
        }
    }
    private func pick(_ file: URL) {
        let ns = text as NSString
        let pos = min(caret.location, ns.length)
        guard word.hasPrefix("@"), pos >= word.utf16.count else { return }
        let range = NSRange(location: pos - word.utf16.count, length: word.utf16.count)
        text = ns.replacingCharacters(in: range, with: "")
        caret = NSRange(location: range.location, length: 0)
        work.intake([file])
        focused = true
    }
    private func pickCommand(_ command: ChatCommand, complete: Bool = false) {
        let leading = (command.skill && work.agent == .codex ? "$" : "/") + command.id
        let fill = complete || !command.hint.isEmpty || command.skill
        let result = leading + (fill ? " " : "")
        text = result
        caret = NSRange(location: result.utf16.count, length: 0)
        focused = true
        work.requestFocus()
        if !fill { submit() }
    }
    private var visibleRows: Int {
        let height = NSApp.keyWindow?.contentView?.bounds.height ?? 680
        let budget = work.homeEditor ? height * 0.63 - 153 : height - 315
        let rows = Int((budget - (work.files.isEmpty ? 0 : 61)) / 48)
        return min(max(commands.count, 1), max(2, min(5, rows)))
    }
    private var menu: some View {
        let rows = commands
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { tab in
                    let name = [en ? "Commands" : "命令", "Jarvis", en ? "Skills" : "技能"][tab]
                    Button {
                        category = tab
                        choice = 0
                        work.requestFocus()
                    } label: {
                        Text(name).deskFont(.callout.weight(.medium)).padding(.horizontal, 7).frame(height: 22)
                            .background(.primary.opacity(category == tab ? 0.08 : 0), in: .rect(cornerRadius: 7))
                    }.buttonStyle(.plain).deskHandCursor().foregroundStyle(category == tab ? Color.primary : .secondary)
                        .accessibilityIdentifier("chat.group." + String(tab))
                }
                Spacer()
                Text(en ? "↑↓  Select   ⇥  Complete" : "↑↓  选择    ⇥  补全").deskFont(.caption).foregroundStyle(.secondary)
            }
            ScrollViewReader { proxy in
                DeskScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                            Button {
                                pickCommand(item)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(deskIcon: item.icon).frame(width: 19).foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: item.title(en)).deskFont(
                                            .system(size: 13, weight: .medium, design: .monospaced))
                                        Text(en ? item.en : item.zh).deskFont(.system(size: 12)).foregroundStyle(
                                            .secondary
                                        ).lineLimit(1)
                                    }
                                    Spacer()
                                    if item.skill { Text(en ? "Skill" : "技能").deskFont(.caption).foregroundStyle(.secondary) }
                                    if item.icon == "terminal.fill" { Text(en ? "Terminal" : "终端").deskFont(.caption).foregroundStyle(.secondary) }
                                    if index == choice {
                                        Image(deskIcon: "return").foregroundStyle(.secondary).font(.caption)
                                    }
                                }.padding(.horizontal, 10).frame(height: 46).background(
                                    .primary.opacity(index == choice ? 0.105 : index == hover ? 0.05 : 0),
                                    in: .rect(cornerRadius: 9)
                                ).contentShape(Rectangle())
                            }.buttonStyle(.plain).deskHandCursor().onHover { over in
                                if over { hover = index } else if hover == index { hover = nil }
                            }
                            .accessibilityIdentifier("chat.command." + item.id).id(item.id)
                        }
                    }
                }.onChange(of: choice) { _, index in
                    if rows.indices.contains(index) { proxy.scrollTo(rows[index].id) }
                }
            }
            // The same row position can point to a different command after filtering.
            .id(work.agent.rawValue + "|" + String(category) + "|" + word)
            .frame(height: CGFloat(visibleRows) * 48)
            if rows.isEmpty {
                Text(en ? "No matching skills" : "当前客户端暂无匹配的技能").deskFont(.caption).foregroundStyle(.secondary)
            }
        }.padding(9).background(.regularMaterial, in: .rect(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(.primary.opacity(0.11))).shadow(
                color: .black.opacity(0.10), radius: 12, y: 5)
    }

    private func keyboard(_ key: UInt16) -> Bool {
        if word.isEmpty || dismissed, work.files.isEmpty, [125, 126].contains(key), text.isEmpty || recalled >= 0 {
            let history = work.lines.reversed().filter { $0.mine && $0.peer == nil }.map(\.text)
            guard !history.isEmpty else { return false }
            if recalled < 0 { heldDraft = text }
            recalled = max(-1, min(history.count - 1, recalled + (key == 126 ? 1 : -1)))
            text = recalled < 0 ? heldDraft : history[recalled]
            caret = NSRange(location: text.utf16.count, length: 0)
            return true
        }
        guard !dismissed, !word.isEmpty else { return false }
        if key == 53 {
            dismissed = true
            return true
        }
        let count = word.hasPrefix("@") ? matches.count : commands.count
        guard count > 0 else { return (key == 36 || key == 76) && word == "@" }
        if key == 125 || key == 126 {
            choice = (choice + (key == 125 ? 1 : count - 1)) % count
            return true
        }
        guard [36, 76, 48].contains(key) else { return false }
        let index = min(choice, count - 1)
        if word.hasPrefix("@") {
            pick(matches[index])
        } else {
            pickCommand(commands[index], complete: key == 48)
        }
        return true
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if work.pendingTransfers > 0 {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(en ? "Reading attachments…" : "正在载入附件…").deskFont(.caption).foregroundStyle(.secondary)
                }
            }
            if !work.files.isEmpty {
                DeskScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) { ForEach(work.files, id: \.self) { file in chip(file) } }
                }
            }
            if !dismissed && word.hasPrefix("@") && !matches.isEmpty {
                ScrollViewReader { proxy in
                    DeskScrollView {
                        VStack(spacing: 3) {
                            ForEach(Array(matches.enumerated()), id: \.element) { index, file in
                                Button {
                                    pick(file)
                                } label: {
                                    Label(
                                        String(file.path.dropFirst((work.folder?.path.count ?? 0) + 1)),
                                        deskIcon: "doc"
                                    )
                                    .lineLimit(1).truncationMode(.middle).frame(
                                        maxWidth: .infinity, alignment: .leading
                                    )
                                    .padding(5).background(
                                        index == choice ? Color.indigo.opacity(0.11) : .clear,
                                        in: .rect(cornerRadius: 7))
                                }.buttonStyle(.plain).deskHandCursor().id(index)
                            }
                        }
                    }.onChange(of: choice) { _, i in proxy.scrollTo(i) }
                }.frame(height: CGFloat(min(4, matches.count)) * 29)
            }
            ZStack(alignment: .topLeading) {
                WorkEditorField(
                    text: $text, focus: $focused, selection: $caret, work: work, submit: submit,
                    cli: work.cli, alternate: alternate, picker: keyboard, focusRequest: work.focusRequest,
                    hint: prompt ?? (en ? "Message, @ files, / commands" : "随心输入，@ 引用文件，/ 使用命令")
                )
                // Extend the viewport into both existing margins. The matching
                // text inset keeps wrapping and the placeholder in place.
                .padding(.horizontal, -WorkTextView.draftGutter)
            }
        }
        .overlay(alignment: .topLeading) {
            if !dismissed && (!commands.isEmpty || word == "/") {
                menu.fixedSize(horizontal: false, vertical: true).offset(y: -CGFloat(visibleRows) * 48 - 71)
            }
        }.zIndex(2)
        .onChange(of: text) { _, value in if value.isEmpty { recalled = -1 } }
        .task(id: (work.folder?.path ?? "") + "|" + word) {
            matches = []
            category = 0
            choice = 0
            dismissed = false
            guard word.hasPrefix("@"), let root = work.folder else { return }
            let filter = String(word.dropFirst())
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let files = await WorkWorkspace.files(root, filter: filter)
            if !Task.isCancelled { matches = files }
        }
    }
    private func chip(_ file: URL) -> some View {
        let image =
            ["jpg", "jpeg", "png", "webp", "gif"].contains(file.pathExtension.lowercased()) && !file.hasDirectoryPath
        let pasted = work.temporaryFiles.contains(file)
        return HStack(spacing: 6) {
            if image {
                WorkThumbnail(file: file).id(file)
            } else {
                Image(deskIcon: file.hasDirectoryPath ? "folder" : "doc").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(pasted ? (en ? "Screenshot" : "粘贴的图片") : file.lastPathComponent)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 135, alignment: .leading)
                Text(
                    image
                        ? (en ? "Image input" : "图片输入")
                        : WorkFiles.canInline(file) ? (en ? "Text input" : "文本输入") : (en ? "Path reference" : "路径引用")
                ).deskFont(.caption2)
                    .foregroundStyle(.secondary)
            }
            Button {
                work.removeFiles([file])
            } label: {
                Image(deskIcon: "xmark.circle.fill")
            }
            .buttonStyle(DeskActionStyle(subdued: true)).accessibilityLabel(en ? "Remove" : "移除")
        }.deskFont(.callout).padding(7).background(.primary.opacity(0.055), in: .rect(cornerRadius: 10)).help(file.path)
    }
}

private struct WorkThumbnail: View {
    let file: URL
    @State private var thumb: NSImage?
    var body: some View {
        Group {
            if let thumb { Image(nsImage: thumb).resizable().scaledToFill() } else { Image(deskIcon: "photo") }
        }.frame(width: 36, height: 34).clipShape(.rect(cornerRadius: 5))
            .task(id: file) {
                let url = file
                let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                    return CGImageSourceCreateThumbnailAtIndex(
                        source, 0,
                        [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: 100,
                        ] as CFDictionary)
                }.value
                if let cg { thumb = NSImage(cgImage: cg, size: .zero) }
            }
    }
}
