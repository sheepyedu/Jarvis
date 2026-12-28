import AppKit
import SwiftUI

#if ODDOT_ASSISTANT_FIXTURE && ODDOT_MEMORY_TEST
    @main @MainActor enum MemoryChatChecks {
        static func main() async throws {
            MemoryTools.runIfRequested()
            let fm = FileManager.default
            let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
                "MemoryChatTest-" + UUID().uuidString)
            defer { try? fm.removeItem(at: root) }
            let home = root.appendingPathComponent("desktop")
            let file = home.appendingPathComponent("memory-chat-v1.json")
            let app = OddotStore(dataFolder: home)
            let store = MemoryStore(folder: root.appendingPathComponent("memory"))
            app.assistantLibrary = store
            app.english = false
            app.account = WorkAccount(signedIn: true)
            precondition(store.add(title: "HIDDEN", body: "manual", category: .life))
            precondition(store.records.first?.isPrivate == true && store.matching("HIDDEN").isEmpty)
            precondition(store.add(title: "OLD", body: "not needed"))
            app.desk.chats = [ChatLog(entries: [Entry(user: true, text: "HOME_SENTINEL")])]
            app.chatID = app.desk.chats.first!.id
            let desk = try Data(contentsOf: home.appendingPathComponent("desk-v1.json"))
            let chat = app.memoryChat
            precondition(!chat.hasDraft && !chat.busy && !fm.fileExists(atPath: file.path))
            precondition(chat.draft(.full, english: false) == "请帮我对记忆进行整理")
            let suggestions=MemoryChatSession(home:home)
            for _ in 0..<15 {
                let original=suggestions.draft(.full,english:false)
                suggestions.refreshSuggestion()
                precondition(original != suggestions.draft(.full,english:false))
                precondition(MemoryChatSession.isSuggestion(suggestions.draft(.full,english:true)) && !suggestions.hasDraft)
            }
            suggestions.edit("My own draft",access:.full)
            suggestions.refreshSuggestion()
            precondition(suggestions.hasDraft && suggestions.draft(.full,english:true)=="My own draft")
            print("PASS bilingual rotating suggestions and untouched personal draft")
            func wait() async throws {
                let until = Date().addingTimeInterval(20)
                while chat.busy && Date() < until { try await Task.sleep(for: .milliseconds(50)) }
                precondition(!chat.busy)
            }
            NSApplication.shared.setActivationPolicy(.accessory)
            let out = URL(fileURLWithPath: CommandLine.arguments[1])
            try fm.createDirectory(at: out, withIntermediateDirectories: true)
            let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            func render(_ key: String, width: CGFloat, dark: Bool = false) async throws {
                let view = MemoryChat().frame(width: width).padding(16).background(DeskBackground())
                    .environmentObject(app).environmentObject(store).environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: view)
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let size = host.fittingSize
                window.setContentSize(size)
                window.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                try await Task.sleep(for: .milliseconds(240))
                host.layoutSubtreeIfNeeded()
                precondition(size.width <= width + 33 && size.height >= 80 && size.height <= 490)
                let bitmap = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0)!
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                }
                try bitmap.representation(using: .png, properties: [:])!.write(
                    to: out.appendingPathComponent(key + ".png"))
                window.contentView = nil
            }
            try await render("start", width: 780)
            precondition(!chat.busy && chat.entries(.full).isEmpty)
            chat.send(app: app, memory: store)
            precondition(chat.busy)
            precondition((try? UpdateHandoff.capture(app, work: .shared, ticket: UUID(), build: 90)) == nil)
            app.draft = "HOME_SENTINEL"
            try await wait()
            guard chat.issue == nil else { fatalError("default turn failed \(String(describing:chat.issue))") }
            precondition(chat.entries(.full).count == 2 && app.draft == "HOME_SENTINEL")
            precondition(app.desk.todos.isEmpty && store.records.count == 2)
            try await render("reply", width: 628, dark: true)
            try app.beginDreamWrites(store)
            precondition(app.homeAccess == .full && app.effectiveHomeAccess != .full)
            chat.send(app: app, memory: store, confirmedEdit: "CHANGE")
            precondition(!chat.busy)
            app.endDreamWrites(store)
            chat.setReadOnly(true)
            chat.edit("Search", access: .memory)
            chat.send(app: app, memory: store)
            try await wait()
            precondition(chat.entries(.memory).last?.text == "READ_ONLY")
            chat.setReadOnly(false)
            chat.edit("CHANGE", access: .full)
            chat.send(app: app, memory: store, confirmedEdit: "WRONG")
            precondition(!chat.busy)
            chat.send(app: app, memory: store, confirmedEdit: "CHANGE")
            try await wait()
            guard chat.entries(.full).last?.text == "CHANGED" else {
                fatalError("edit turn failed \(String(describing:chat.issue))")
            }
            precondition(
                store.records.count == 2 && store.records.contains { $0.body == "A + B" && $0.importance == 2 })
            precondition(AssistantChannel.memoryMutations.isSubset(of: chat.entries(.full).last?.tools ?? []))
            precondition(app.desk.todos.isEmpty && app.pending == nil && app.activeChat?.title == "HOME_SENTINEL")
            precondition(app.draft == "HOME_SENTINEL")
            let saved = try Data(contentsOf: home.appendingPathComponent("desk-v1.json"))
            precondition(desk == saved)
            let attrs = try fm.attributesOfItem(atPath: file.path)
            precondition((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
            let reopened = OddotStore(dataFolder: home).memoryChat
            precondition(reopened.entries(.full).count == 4 && reopened.entries(.memory).count == 2)
            chat.edit("请帮我对记忆进行整理，尤其是项目。", access: .full)
            chat.send(app: app, memory: store)
            try await wait()
            precondition(chat.issue == nil && chat.entries(.full).count == 6)
            precondition(store.records.first(where: { $0.title == "HIDDEN" })?.body == "manual")
            chat.edit("FAIL", access: .full)
            chat.send(app: app, memory: store)
            try await wait()
            precondition(chat.issue == .failed && chat.draft(.full, english: false) == "FAIL")
            chat.edit("CANCEL", access: .full)
            chat.send(app: app, memory: store)
            try await Task.sleep(for: .milliseconds(420))
            precondition(chat.busy)
            app.homeAccess = .memory
            precondition(!chat.busy && chat.issue == .stopped && chat.entries(.full).count == 6)
            precondition(chat.draft(.full, english: false) == "CANCEL" && chat.draft(.memory, english: false).isEmpty)
            app.homeAccess = .selected
            chat.send(app: app, memory: store)
            precondition(!chat.busy)
            try await render("no-access", width: 620)
            chat.clear(.memory)
            precondition(chat.entries(.memory).isEmpty && chat.entries(.full).count == 6 && store.records.count == 2)
            app.homeAccess = .full
            app.draft = ""
            precondition(AppUpdater.hasDraft(app))
            chat.edit("", access: .full)
            precondition(!AppUpdater.hasDraft(app))
            try Data("BAD".utf8).write(to: file)
            let damaged = OddotStore(dataFolder: home).memoryChat
            precondition(damaged.issue == .invalid && damaged.blocked)
            try fm.removeItem(at: file)
            try fm.createSymbolicLink(at: file, withDestinationURL: home.appendingPathComponent("desk-v1.json"))
            precondition(OddotStore(dataFolder: home).memoryChat.issue == .invalid)
            print(
                "PASS: Memory chat, manual send, scoped read/write stdio, MCP create, update, merge, delete, guarded cleanup, forged IPC, separate drafts/history, permissions, cancellation, restart, failure and 3 native layouts."
            )
        }
    }
#endif
