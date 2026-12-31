import Foundation
import UserNotifications

/// Uses injected callbacks and a disposable preferences suite. No call to
/// UNUserNotificationCenter.current(), real authorization, or window activation.
@MainActor
enum NotificationChecks {
    static func run(root: URL) async throws {
        let suite = "local.jarvis.notifications.fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        func day(_ hour: Int, _ minute: Int = 0, offset: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 8 + offset, hour: hour, minute: minute))!
        }
        var status = DreamNotifications.Access.ask
        var prompts = 0
        var installations = 0
        var activations = 0
        var sent: [UNNotificationRequest] = []
        var fail = false
        let client = DreamNotifications.Client(
            install: { _ in installations += 1 },
            access: { status },
            request: {
                prompts += 1
                status = .allowed
                return true
            },
            send: { request in
                if fail { throw CocoaError(.fileWriteUnknown) }
                sent.append(request)
            },
            activate: { activations += 1 })
        func make() -> DreamNotifications {
            DreamNotifications(client: client, defaults: defaults, calendar: calendar)
        }
        let app = JarvisStore(dataFolder: root.appendingPathComponent(suite))
        let initial = make()
        initial.install()
        initial.attach(app: app)
        await initial.notify(id: "first", now: day(10), replay: false)
        await initial.notify(id: "night", now: day(23), replay: false)
        precondition(installations == 1 && prompts == 0 && sent.isEmpty && initial.access == .ask)
        status = .denied
        await initial.requestFromSettings()
        precondition(prompts == 0 && initial.access == .denied)
        status = .ask
        await initial.requestFromSettings()
        precondition(prompts == 1 && initial.access == .allowed)
        // Simulate an existing OS grant before Jarvis has an app preference.
        defaults.removePersistentDomain(forName: suite)
        let service = make()
        service.attach(app: app)
        var lateClient = client
        lateClient.wallClock = { day(23) }
        let delayed = DreamNotifications(client: lateClient, defaults: defaults, calendar: calendar)
        await delayed.notify(id: "delayed", now: day(11), replay: false)
        await service.notify(id: "too-early", now: day(7, 59), replay: false)
        await service.notify(id: "too-late", now: day(22), replay: false)
        await service.notify(id: "backfill", now: day(10), replay: true)
        precondition(sent.isEmpty)
        let secret = "opaque-example-message-key"
        await service.notify(id: secret, now: day(8), replay: false)
        precondition(sent.count == 1 && prompts == 1)
        let notice = sent[0]
        let content = notice.content
        precondition(!notice.identifier.contains(secret) && content.userInfo.isEmpty && content.sound == nil)
        precondition(content.title == "MemoraX Work" && !content.body.contains(secret) && notice.trigger == nil)
        precondition(service.presentation(token: notice.identifier, now: day(23)).isEmpty)
        precondition(service.presentation(token: notice.identifier, now: day(9)).contains(.banner))
        precondition(service.presentation(token: "not-issued", now: day(9)).isEmpty)
        await service.notify(id: "nearby", now: day(8, 29), replay: false)
        await service.notify(id: secret, now: day(10), replay: false)
        precondition(sent.count == 1)
        fail = true
        await service.notify(id: "second", now: day(10), replay: false)
        precondition(service.failed && sent.count == 1)
        fail = false
        await service.notify(id: "second", now: day(10), replay: false)
        await service.notify(id: "third", now: day(12), replay: false)
        await service.notify(id: "fourth", now: day(14), replay: false)
        precondition(!service.failed && sent.count == 4)
        let restarted = make()
        app.mode = .chat
        restarted.open(token: "unrelated")
        restarted.open(token: notice.identifier)
        precondition(activations == 0)
        restarted.attach(app: app)
        precondition(activations == 1 && app.section == .jarvis && app.mode == .dream && app.dreamMessageID == secret)
        restarted.open(token: "unknown")
        precondition(activations == 1)
        // Fill remaining daily quota (12/day) at 30-min spacing, then verify 13th is limited.
        for slot in 0..<8 {
            await restarted.notify(id: "slot-\(slot)", now: day(14 + (slot + 1) / 2, ((slot + 1) % 2) * 30), replay: false)
        }
        precondition(sent.count == 12)
        await restarted.notify(id: "more", now: day(19), replay: false)
        await restarted.notify(id: secret, now: day(10, offset: 1), replay: false)
        precondition(sent.count == 12)
        restarted.setEnabled(false)
        let muted = make()
        await muted.notify(id: "new-day", now: day(10, offset: 1), replay: false)
        precondition(muted.optedOut && sent.count == 12)
        muted.setEnabled(true)
        await muted.notify(id: "new-day", now: day(10, offset: 1), replay: false)
        status = .denied
        await muted.notify(id: "revoked", now: day(12, offset: 1), replay: false)
        precondition(sent.count == 13 && muted.access == .denied && prompts == 1)
        defaults.removePersistentDomain(forName: suite)
        status = .allowed
        sent.removeAll()
        let detail = make()
        detail.attach(app: app)
        app.homeAccess = .full
        let language = app.english
        defer { app.english = language }
        app.english = false
        let now = day(10)
        let main = JournalTodo(text:"提交   设计方案",due:day(10,45),priority:true)
        let also = JournalTodo(text:"确认下午安排",priority:true)
        let hidden = JournalTodo(text:"HIDDEN_ITEM",due:day(10,2),priority:true,privateTaskID:UUID())
        let later = JournalTodo(text:"ordinary")
        let closed = JournalTodo(text:"finished",due:day(10,1),priority:true,finished:now)
        let tasks = [also,hidden,main,later,closed]
        app.desk.todos = tasks
        let note = DreamMessage(at:now,kind:"suggestion",title:"建议",text:"记得附上最终报价。",todo:main.id,refs:["sensitive-ref"],replay:false)
        let other = DreamMessage(at:now,kind:"question",title:"别的消息",text:"OTHER_TASK",todo:also.id,refs:[],replay:false)
        let digest = DreamAttention.collect(at:now,created:Set(tasks.map(\.id)),notes:[note.id,other.id],todos:tasks)!
        let visible = digest.reminders(tasks,at:now,excluding:[])
        precondition(visible.map(\.task.id) == [main.id,also.id] && visible[0].keys.count == 2)
        precondition(digest.reminders(tasks,at:now,excluding:visible[0].keys).map(\.task.id) == [also.id])
        await detail.notifyAttention(digest,app:app,now:now,lastInteraction:nil,messages:[note,other],activity:{ _ in true })
        precondition(sent.count == 1)
        let first = sent[0]
        precondition(first.content.title == "提交 设计方案" && first.content.subtitle == "今天 10:45 截止 · 另有 1 项需关注")
        precondition(first.content.body == note.text && first.content.userInfo.isEmpty && first.content.sound == nil)
        precondition(!first.identifier.contains(main.id.uuidString) && !first.identifier.contains(digest.id))
        let raw = defaults.data(forKey:"jarvis.dream.notifications.history.v1")!
        for text in ["设计方案",note.text,"sensitive-ref","HIDDEN_ITEM"] {
            precondition(!String(decoding:raw,as:UTF8.self).contains(text))
        }
        let restored = make()
        precondition(restored.showsDetails)
        app.section = .memory
        app.offerDream = true
        var revealed = false
        restored.open(token:first.identifier)
        restored.attach(app:app) { revealed = true }
        precondition(revealed && app.section == .jarvis && app.mode == .dream && !app.offerDream)
        precondition(app.dreamMessageID == digest.id && app.dreamFeaturedTodo == main.id)
        await restored.notifyAttention(digest,app:app,now:day(11),lastInteraction:nil,activity:{_ in true})
        precondition(sent.count == 1)
        app.english = true
        let laterDate = day(11,0,offset:1)
        let tomorrow = JournalTodo(text:"Prepare slides",due:day(8,0,offset:2),priority:true)
        app.desk.todos = [tomorrow]
        let nextDay = DreamAttention.collect(at:laterDate,created:[],notes:[],todos:[tomorrow])!
        await restored.notifyAttention(nextDay,app:app,now:laterDate,lastInteraction:nil,activity:{_ in true})
        precondition(sent.count == 2 && sent[1].content.title == tomorrow.text && sent[1].content.body == "Due Dec 10, 8:00 AM")
        restored.setDetails(false)
        let privateMode = make()
        privateMode.attach(app:app)
        precondition(!privateMode.showsDetails)
        let secretItem = JournalTodo(text:"Confidential personal matter",priority:true)
        app.desk.todos = [secretItem]
        let secretDigest = DreamAttention.collect(at:day(14),created:[secretItem.id],notes:[],todos:[secretItem])!
        await privateMode.notifyAttention(secretDigest,app:app,now:day(14,0,offset:1),lastInteraction:nil,activity:{ _ in true })
        precondition(sent.count == 3 && sent.last?.content.title == "MemoraX Work" && sent.last?.content.subtitle == "")
        privateMode.setDetails(true)
        let sensitive = JournalTodo(text:"验证码 123456",priority:true)
        app.desk.todos = [sensitive]
        let unsafe = DreamAttention.collect(at:day(14),created:[sensitive.id],notes:[],todos:[sensitive])!
        await privateMode.notifyAttention(unsafe,app:app,now:day(16,0,offset:1),lastInteraction:nil,activity:{ _ in true })
        precondition(sent.count == 4 && sent[3].content.title == "MemoraX Work" && !sent[3].content.body.contains("123456"))
        var raced = client
        raced.access = { app.desk.todos[0].finished = day(10); return .allowed }
        let concurrent = DreamNotifications(client:raced,defaults:defaults,calendar:calendar)
        concurrent.attach(app:app)
        let unfinished = JournalTodo(text:"No stale reminder", priority:true)
        app.desk.todos = [unfinished]
        let changing = DreamAttention.collect(at:now,created:[unfinished.id],notes:[],todos:[unfinished])!
        await concurrent.notifyAttention(changing,app:app,now:day(10,0,offset:2),lastInteraction:nil,activity:{ _ in true })
        precondition(sent.count == 4)
        let isolated = day(23, offset:3)
        let tip = DreamMessage(at:isolated,kind:"suggestion",title:"Private title",text:"PRIVATE_NOTE",refs:[],replay:false)
        let single = DreamAttention.collect(at:isolated,created:[],notes:[tip.id],todos:[])!
        for active in [false,true] {
            await detail.notifyAttention(single,app:app,now:isolated,lastInteraction:nil,messages:[tip],
                                         activity:{_ in active},stillUnread:{_ in false})
        }
        await detail.notifyAttention(single,app:app,now:isolated,lastInteraction:nil,messages:[tip],activity:{_ in false})
        precondition(sent.count == 4 && detail.lastCheck?.reason == .quietHours)
        await detail.notifyAttention(single,app:app,now:isolated,lastInteraction:nil,messages:[tip],activity:{_ in true})
        precondition(sent.count == 5 && sent.last?.content.title == "MemoraX Work" && sent.last?.content.body.contains("PRIVATE_NOTE") == false)
        precondition(detail.presentation(token: sent.last!.identifier, now: isolated).contains(.banner))
        let activeClient = make()
        precondition(activeClient.lastCheck?.reason == .sent)
        activeClient.attach(app:app)
        activeClient.open(token:sent.last!.identifier)
        precondition(app.dreamMessageID == tip.id && app.mode == .dream)
        let repeatTip = DreamAttention.collect(at:isolated,created:[],notes:[tip.id],todos:[])!
        await activeClient.notifyAttention(repeatTip,app:app,now:day(16,offset:3),lastInteraction:nil,messages:[tip],activity:{_ in true})
        precondition(sent.count == 5)
        print("PASS independent suggestion, active only, unread check, opaque preview, restart, dedup and direct routing")
        print("PASS: detailed bilingual notifications, deadlines, task binding, private and sensitive suppression, redelivery, launch and concurrent completion")
        print(
            "Notification fixtures passed: opt-in, system denial, replay, quiet hours, limits, privacy and cold-start routing."
        )
    }
}
