import SwiftUI

// The app and shared models pass semantic symbol keys, sometimes computed at
// runtime. Keep those identifiers stable and translate only at the view layer.
// The native symbol catalog inherits the surrounding font size and tint.
enum DeskSymbols {
    static let bundled = Bundle.main.url(forResource: "Assets", withExtension: "car") != nil
    static let kubai: [String: String] = [
        "accessibility": "accessibility",
        "applewatch": "watch",
        "archivebox": "archive",
        "arrow.clockwise": "rotate-cw",
        "arrow.clockwise.circle.fill": "rotate-cw",
        "arrow.counterclockwise": "rotate-ccw",
        "arrow.down": "arrow-down",
        "arrow.down.circle": "circle-arrow-down",
        "arrow.down.doc": "file-down",
        "arrow.down.to.line": "arrow-down-to-line",
        "arrow.left.arrow.right": "arrow-left-right",
        "arrow.right": "arrow-right",
        "arrow.right.circle": "circle-arrow-right",
        "arrow.triangle.2.circlepath": "sync",
        "arrow.triangle.branch": "git-fork",
        "arrow.turn.down.right": "corner-down-right",
        "arrow.turn.left.up": "corner-left-up",
        "arrow.up": "arrow-up",
        "arrow.up.arrow.down": "arrow-up-down",
        "arrow.up.forward.app": "external-link",
        "arrow.up.left.and.arrow.down.right": "move-diagonal-2",
        "arrow.up.right": "arrow-up-right",
        "arrow.up.right.square": "square-arrow-up-right",
        "arrowshape.turn.up.left": "reply",
        "at": "at-sign",
        "bell": "bell",
        "bell.badge": "bell-dot",
        "bolt": "zap",
        "book": "book-open",
        "book.badge.plus": "book-plus",
        "book.closed": "book",
        "book.pages": "book-open-text",
        "bookmark": "bookmark",
        "books.vertical": "book-ai",
        "brain": "brain",
        "briefcase": "briefcase",
        "bubble.left": "message-circle",
        "bubble.left.and.bubble.right": "messages",
        "bubble.left.and.text.bubble.right": "messages",
        "calendar": "calendar",
        "calendar.badge.clock": "calendar-clock",
        "camera": "camera",
        "character.cursor.ibeam": "text-cursor",
        "chart.bar": "chart-bar",
        "chart.bar.fill": "chart-bar",
        "chart.bar.xaxis": "chart-bar",
        "checklist": "list-checks",
        "checklist.unchecked": "list-todo",
        "checkmark": "check",
        "checkmark.circle": "circle-check",
        "checkmark.seal": "badge-verified",
        "checkmark.shield": "shield-check",
        "chevron.down": "chevron-down",
        "chevron.left": "chevron-left",
        "chevron.left.forwardslash.chevron.right": "code",
        "chevron.right": "chevron-right",
        "chevron.right.forwardslash.chevron.left": "code",
        "chevron.up": "chevron-up",
        "circle": "circle",
        "circle.dashed": "circle-dashed",
        "circle.dotted": "circle-dashed",
        "circle.hexagonpath": "graph-hub",
        "circle.lefthalf.filled": "contrast",
        "clock": "clock",
        "clock.arrow.circlepath": "history",
        "cloud": "cloud",
        "cloud.sun.fill": "cloud-sun",
        "command": "command",
        "cpu": "cpu",
        "curlybraces": "braces",
        "cursorarrow.click": "mouse-pointer-click",
        "desktopcomputer": "monitor",
        "display": "monitor",
        "doc": "file",
        "doc.on.doc": "copy",
        "doc.plaintext": "file-text",
        "doc.richtext": "file-type",
        "doc.text": "file-text",
        "doc.text.magnifyingglass": "file-search",
        "ellipsis": "more-horizontal",
        "ellipsis.circle": "circle-ellipsis",
        "equal": "equal",
        "eraser": "eraser",
        "exclamationmark.bubble": "message-square-warning",
        "exclamationmark.circle": "circle-alert",
        "exclamationmark.octagon": "octagon-alert",
        "exclamationmark.shield": "shield-alert",
        "exclamationmark.shield.fill": "shield-alert",
        "exclamationmark.triangle": "triangle-alert",
        "externaldrive": "database",
        "eye": "eye",
        "eye.slash": "eye-off",
        "film": "film",
        "flag": "flag",
        "flowchart": "workflow",
        "folder": "folder",
        "folder.badge.plus": "folder-plus",
        "gauge.with.dots.needle.50percent": "gauge",
        "gearshape": "settings",
        "gearshape.2": "settings-hexagon",
        "globe": "globe",
        "hammer": "hammer",
        "hand.draw": "hand-grab",
        "hand.raised.fill": "hand",
        "hand.tap": "hand-tap",
        "hourglass": "hourglass",
        "house": "home",
        "info.circle": "info",
        "ipad": "tablet",
        "iphone": "smartphone",
        "iphone.and.arrow.forward": "monitor-smartphone",
        "iphone.gen3": "smartphone",
        "key": "key",
        "keyboard": "keyboard",
        "leaf": "leaf",
        "lightbulb": "lightbulb",
        "line.3.horizontal": "menu",
        "line.3.horizontal.decrease": "filter",
        "line.3.horizontal.decrease.circle": "filter",
        "link": "link",
        "list.bullet": "list",
        "list.bullet.rectangle": "list-view",
        "lock": "lock",
        "lock.open": "lock-open",
        "lock.shield": "shield-lock",
        "macwindow": "app-window",
        "magnifyingglass": "search",
        "mappin.and.ellipse": "map-pin",
        "mic": "mic",
        "mic.slash.fill": "mic-off",
        "minus": "minus",
        "minus.circle": "circle-minus",
        "minus.magnifyingglass": "zoom-out",
        "moon.stars": "moon-star",
        "moon.stars.fill": "moon-star",
        "network": "network",
        "note.text": "notebook-text",
        "number": "hash",
        "paperclip": "paperclip",
        "paperplane": "send",
        "pause.circle": "circle-pause",
        "pencil": "pencil",
        "pencil.line": "pencil-line",
        "person": "user",
        "person.2": "users",
        "person.2.fill": "users",
        "person.3": "user-group",
        "person.badge.plus": "user-plus",
        "person.crop.circle": "user-round",
        "phone.down.fill": "phone-hang-up",
        "photo": "image",
        "pin": "pin-tilt",
        "pin.fill": "pin-tilt-filled",
        "pin.slash": "pin-off",
        "plus": "plus",
        "plus.bubble": "message-square-plus",
        "plus.circle": "circle-plus",
        "plus.magnifyingglass": "zoom-in",
        "point.3.connected.trianglepath.dotted": "chart-network",
        "point.topleft.down.to.point.bottomright.curvepath": "route",
        "progress.indicator": "loader",
        "puzzlepiece.extension": "puzzle",
        "qrcode.viewfinder": "scan-qr",
        "questionmark.bubble": "message-circle-question",
        "questionmark.bubble.fill": "message-circle-question",
        "questionmark.circle": "circle-help",
        "rectangle.3.group.bubble.left.fill": "layout-dashboard",
        "rectangle.on.rectangle": "app-windows",
        "rectangle.on.rectangle.angled": "app-windows",
        "rectangle.portrait.and.arrow.right": "log-out",
        "rectangle.split.1x2": "square-split-vertical",
        "rectangle.split.2x1": "square-split-horizontal",
        "rectangle.stack.person.crop": "library",
        "repeat": "repeat",
        "return": "corner-down-left",
        "server.rack": "server-rack",
        "shield": "shield",
        "sidebar.left": "sidebar",
        "slider.horizontal.3": "sliders",
        "sparkle": "sparkle",
        "sparkles": "sparkles",
        "speaker.wave.2.fill": "volume-2",
        "speedometer": "gauge",
        "square.and.arrow.down": "download",
        "square.and.arrow.up": "share",
        "square.and.pencil": "square-pen",
        "square.dashed": "square-dashed",
        "square.grid.2x2": "layout-grid",
        "square.stack.3d.up": "layers",
        "stop.circle": "circle-stop",
        "sun.horizon": "sunrise",
        "switch.2": "sliders",
        "tablecells": "table",
        "target": "target",
        "terminal": "square-terminal",
        "text.alignleft": "align-left",
        "text.append": "list-plus",
        "text.badge.checkmark": "file-check",
        "text.badge.plus": "file-plus",
        "text.badge.star": "file-text-ai",
        "text.bubble": "message-square-text",
        "text.document": "file-text",
        "timer": "stopwatch",
        "trash": "trash",
        "tray": "inbox",
        "video": "video",
        "wand.and.stars": "wand-sparkles",
        "waveform": "audio-lines",
        "waveform.badge.mic": "mic",
        "wifi.exclamationmark": "wifi-off",
        "wrench.and.screwdriver": "toolbox",
        "xmark": "x",
        "xmark.circle": "circle-x",
        "xmark.shield": "shield-x",
    ]

    // Keep the original badge or brand when an unbadged line would lose meaning.
    static let retained: [String: (asset: String, zh: String, en: String)] = [
        "applewatch.radiowaves.left.and.right": ("device-watch-stats", "Apple Watch 同步", "Watch sync"),
        "doc.badge.ellipsis": ("file-dots", "周报暂不可读", "Report unavailable"),
        "doc.questionmark": ("file-unknown", "预览不可用", "Unknown file"),
        "externaldrive.badge.exclamationmark": ("database-exclamation", "本地资料异常", "Local data warning"),
        "folder.badge.gearshape": ("folder-cog", "录音文件夹设置", "Recording folder settings"),
        "folder.badge.questionmark": ("folder-question", "远端目录说明", "Remote folder help"),
        "link.badge.plus": ("link-plus", "新建关联", "Create link"),
        "person.crop.circle.badge.exclamationmark": ("user-exclamation", "联系人读取失败", "Contacts unavailable"),
        "photo.badge.exclamationmark": ("photo-exclamation", "图片生成失败", "Image generation failed"),
        "safari": ("brand-safari", "Safari 浏览器标识", "Safari logo"),
    ]

    // Remaining filled state indicators from Tabler.
    static let filled: [String: String] = [
        "archivebox.fill": "archive-filled",
        "arrow.down.circle.fill": "circle-arrow-down-filled",
        "arrow.right.circle.fill": "circle-arrow-right-filled",
        "bell.fill": "bell-filled",
        "bolt.fill": "bolt-filled",
        "book.closed.fill": "book-filled",
        "book.pages.fill": "book-filled",
        "briefcase.fill": "briefcase-filled",
        "bubble.left.and.bubble.right.fill": "messages-filled",
        "bubble.left.fill": "message-circle-filled",
        "checkmark.circle.fill": "circle-check-filled",
        "checkmark.seal.fill": "rosette-discount-check-filled",
        "checkmark.shield.fill": "shield-check-filled",
        "envelope.open.fill": "mail-opened-filled",
        "exclamationmark.circle.fill": "alert-circle-filled",
        "exclamationmark.triangle.fill": "alert-triangle-filled",
        "flag.fill": "flag-filled",
        "folder.fill": "folder-filled",
        "gearshape.fill": "settings-filled",
        "house.fill": "home-filled",
        "info.circle.fill": "info-circle-filled",
        "leaf.fill": "leaf-filled",
        "line.3.horizontal.decrease.circle.fill": "filter-filled",
        "lock.fill": "lock-filled",
        "message.fill": "message-circle-filled",
        "mic.fill": "microphone-filled",
        "paperplane.fill": "send-filled",
        "pause.circle.fill": "circle-pause-filled",
        "pause.fill": "player-pause-filled",
        "play.circle.fill": "circle-play-filled",
        "play.fill": "player-play-filled",
        "plus.circle.fill": "circle-plus-filled",
        "seal.fill": "rosette-filled",
        "shield.lefthalf.filled": "shield-half-filled",
        "square.grid.2x2.fill": "layout-grid-filled",
        "square.stack.3d.up.fill": "stack-2-filled",
        "stop.fill": "player-stop-filled",
        "terminal.fill": "terminal-2-filled",
        "video.fill": "video-filled",
        "xmark.circle.fill": "circle-x-filled",
    ]
}

/// Navigation and global search share a fixed glyph size, independent of the label font.
struct RailGlyph: View {
    static let standardSize: CGFloat = 16
    let symbol: String
    var size: CGFloat = Self.standardSize

    private var image: Image {
        if let key = DeskSymbols.kubai[symbol], let image = NSImage(named: "kubai-" + key) {
            return Image(nsImage: image)
        }
        return Image(deskIcon: symbol)
    }

    var body: some View {
        image.renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// Kubai's line loader has eight stationary strokes. The catalog symbol is a
/// single path, so give each stroke its own constant-opacity sector.
struct DeskLoader: View {
    var size: CGFloat = RailGlyph.standardSize
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        RailGlyph(symbol: "progress.indicator", size: size)
            .opacity(0.8)
            .mask {
                if reduced {
                    Color.white
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { tick in
                        AngularGradient(stops: stops(at: tick.date),
                                        center: .center, angle: .degrees(-112.5))
                    }
                }
            }
    }

    private func stops(at date: Date) -> [Gradient.Stop] {
        let count = 8
        // A shared clock keeps the 90 ms step in phase even after hovering the row.
        let phase = (date.timeIntervalSinceReferenceDate / 0.09).truncatingRemainder(dividingBy: Double(count))
        return (0..<count).flatMap { index -> [Gradient.Stop] in
            let delta = abs(Double(index) - phase)
            let distance = min(delta, Double(count) - delta)
            // Three overlapping strokes keep the total brightness steady across the seam.
            let pulse = (1 + cos(.pi * min(distance / 1.5, 1))) / 2
            let ink = Color.white.opacity(0.25 + 0.75 * pulse)
            return [.init(color: ink, location: CGFloat(index) / CGFloat(count)),
                    .init(color: ink, location: CGFloat(index + 1) / CGFloat(count))]
        }
    }
}

/// Apply to each SwiftUI host so only indeterminate progress uses the Kubai loader.
struct DeskProgressStyle: ProgressViewStyle {
    @Environment(\.controlSize) private var controlSize

    private var side: CGFloat {
        switch controlSize {
        case .mini: 12
        case .small: RailGlyph.standardSize
        case .regular: 24
        default: 32
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        if configuration.fractionCompleted != nil {
            ProgressView(configuration).progressViewStyle(.automatic)
        } else {
            VStack(spacing: 6) {
                DeskLoader(size: side)
                configuration.label
                configuration.currentValueLabel
            }
        }
    }
}

extension Image {
    init(deskIcon name: String) {
        if DeskSymbols.bundled, let icon = DeskSymbols.kubai[name] {
            self.init("kubai-symbol-" + icon)
        } else if DeskSymbols.bundled, let icon = DeskSymbols.filled[name] ?? DeskSymbols.retained[name]?.asset {
            self.init("tabler-" + icon)
        } else {
            // System-only marks and standalone source-only previews.
            self.init(systemName: name)
        }
    }
}

extension Label where Title == Text, Icon == Image {
    init(_ title: String, deskIcon name: String) {
        self.init { Text(title) } icon: { Image(deskIcon: name) }
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    init(_ title: String, deskIcon name: String, role: ButtonRole? = nil,
         action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { Label(title, deskIcon: name) }
    }
}

extension Menu where Label == SwiftUI.Label<Text, Image> {
    init(_ title: String, deskIcon name: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Label(title, deskIcon: name) }
    }
}

extension ContentUnavailableView where Label == SwiftUI.Label<Text, Image>, Description == Text?, Actions == EmptyView {
    init(_ title: String, deskIcon name: String, description: Text? = nil) {
        self.init { Label(title, deskIcon: name) } description: { description }
    }
}
