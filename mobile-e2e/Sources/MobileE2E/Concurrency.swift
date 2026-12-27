import Foundation
import JarvisMobileCore
@testable import DeskTwin

@MainActor func concurrency(_ lab: RelayLab) async throws {
    try await edits(lab)
    try await retryStorm(lab)
    try await interleavings(lab)
}

@MainActor private func edits(_ lab: RelayLab) async throws {
    let mac = try Host(lab), p = Phone(mac)
    defer { mac.close() }
    try await mac.open()
    try await p.attach()
    let db = mac.desk
    db.desk.todos = [JournalTodo(text:"Initial task")]
    db.memories = [MemoryRecord(title:"Initial note",body:"Original",category:.knowledge)]
    let engine = SyncOutboxEngine(transport:p.client)
    try await engine.synchronize()
    for i in 0..<55 {
        let same = i >= 30, todo = i.isMultiple(of:2), keep = (i / 2).isMultiple(of:2)
        let type = todo ? "todo" : "memory"
        let title = todo ? "text" : "title"
        let base = todo ? engine.snapshot.todos[0].rev : engine.snapshot.memories[0].rev
        let entity = todo ? db.desk.todos[0].id : db.memories[0].id
        let local = "phone-\(i)", desktop = "mac-\(i)"
        let mode = same ? (keep ? "keepMobile" : "useMac") : "merge"
        try await ev.test("B",same ? "same field" : "disjoint fields","\(type) · \(mode) · rev \(base)") {
            let patch: MobileBody = [title:.string(local)]
            let key = try engine.enqueue(op:type+".update",body:[type+"_id":.string(entity.uuidString),"patch":.object(patch)],baseRev:base)
            var atBarrier = false, resume = false
            // Suspend only after the iOS request traverses the real relay.
            // The Mac UI writes while that request is still outstanding.
            mac.beforeCommit = { request in
                guard request.opId == key else { return }
                atBarrier = true
                try await waitUntil("Mac edit barrier") { resume }
            }
            let transfer = Task { try await engine.drain() }
            defer { resume = true; mac.beforeCommit = nil; transfer.cancel() }
            try await waitUntil("in-flight mobile edit") { atBarrier }
            let priority = !db.desk.todos[0].priority
            if todo {
                if same { db.desk.todos[0].text = desktop }
                else { db.desk.todos[0].priority = priority }
            } else {
                if same { db.memories[0].title = desktop }
                else { db.memories[0].body = desktop }
            }
            try mac.sync.refresh()
            resume = true
            try await transfer.value
            let receipt = try need(mac.receipts[key]?.first)
            if same {
                let clash = try need(engine.conflicts.first,"expected native conflict")
                try require(receipt["conflict"] == true && clash.conflictingFields == [title])
                try require(clash.serverVersion[title]?.string == desktop && clash.clientPatch == patch)
                try require((todo ? db.desk.todos[0].text : db.memories[0].title) == desktop)
                try require(!mac.committed.contains(key))
                try engine.resolveConflict(id:clash.id,choice:keep ? .keepMobile : .useMac)
                if keep { try require(engine.pending.first?.opId != key && engine.pending.first?.baseRev == base+1) }
                else { try require(engine.pending.isEmpty) }
                try await engine.drain()
                ev.add(keep ? "keepMobile" : "useMac")
            } else {
                try require(receipt["conflict"] == nil && mac.committed.filter { $0 == key }.count == 1)
                try require(todo ? db.desk.todos[0].priority == priority : db.memories[0].body == desktop)
            }
            try await engine.synchronize()
            try require(engine.pending.isEmpty && engine.conflicts.isEmpty)
            try require((todo ? engine.snapshot.todos[0].text : engine.snapshot.memories[0].title) == (same && !keep ? desktop : local))
            try require((todo ? engine.snapshot.todos[0].rev : engine.snapshot.memories[0].rev) == base + ((same && !keep) ? 1 : 2))
            // This comparison is against native Mac state after *delta* sync.
            try require(try await mac.nativeSnapshot(p.id) == engine.snapshot,"delta convergence \(i)")
            ev.add(same ? "conflicts" : "merged")
        }
    }
    try mac.check(); await p.disconnect()
}

@MainActor private func retryStorm(_ lab: RelayLab) async throws {
    let mac = try Host(lab), p = Phone(mac)
    defer { mac.close() }
    try await mac.open()
    try await p.attach()
    let db = mac.desk
    for i in 0..<35 {
        let op = ["chat.send","todo.create","work.launch","dream.action","memory.create"][i%5]
        let marker = "storm-\(i)-" + uid(), key = uid(), drops = 3 + i%3
        let body: MobileBody
        switch op {
        case "chat.send": body = message(marker)
        case "todo.create": body = ["text":.string(marker)]
        case "work.launch": body = launch(marker)
        case "dream.action":
            mac.propose(marker)
            body = ["item_id":.string(marker),"decision":"accept"]
        default: body = ["title":.string(marker),"body":"offline note","category":"knowledge"]
        }
        try await ev.test("B","lost receipts","\(op) · \(drops) dropped replies · \(i+1)") {
            let start = try await lab.fault(mac.rid,"drop=\(drops)")
            let previous = start.mobileInt("drops") ?? 0
            let engine = try SyncOutboxEngine(fileURL:p.outbox,transport:p.client)
            try engine.enqueue(op:op,body:body,opId:key)
            for n in 1...drops {
                // Cancel only after proof from the TCP proxy that a real reply
                // was discarded. The pending mutation must retain its UUID.
                let transfer = Task { try await engine.drain() }
                do {
                    try await waitUntil("actual receipt drop") {
                        let status = try await lab.fault(mac.rid,"stats=1")
                        return status.mobileInt("drops") == previous + Int64(n)
                    }
                } catch { transfer.cancel(); throw error }
                transfer.cancel()
                do { try await transfer.value; throw Fault("lost receipt acknowledged") }
                catch is CancellationError {}
                try require(engine.pending.count == 1 && engine.pending.first?.id == key)
            }
            // Reopen persisted outbox for every intent. Restart the native
            // coordinator in one complete cycle of all five mutation kinds.
            if i < 5 { mac.restartSync(); ev.add("ledger_reopens") }
            let restored = try SyncOutboxEngine(fileURL:p.outbox,transport:p.client)
            try await restored.drain()
            let receipts = try need(mac.receipts[key])
            let requests = mac.requests.filter { $0.opId == key }
            try require(receipts.count == drops+1 && requests.count == drops+1)
            try require(Set(requests.map(\.id)).count == requests.count && requests.allSatisfy { $0.body == body })
            try require(receipts[0]["deduped"] == nil && receipts[0]["error"] == nil && restored.pending.isEmpty)
            var expected = receipts[0]
            expected["deduped"] = true
            try require(receipts.dropFirst().allSatisfy { $0 == expected }, "receipt changed on retry")
            try require(mac.committed.filter { $0 == key }.count == 1)
            let matches: Int
            switch op {
            case "chat.send": matches = db.desk.chats.flatMap(\.entries).filter { $0.text == marker }.count
            case "todo.create": matches = db.desk.todos.filter { $0.text == marker }.count
            case "work.launch": matches = db.lines.values.filter { $0.first?.mobileString("text") == marker }.count
            case "dream.action": matches = db.dream.messages.filter { $0.id == marker && $0.resolved != nil }.count
            default: matches = db.memories.filter { $0.title == marker }.count
            }
            try require(matches == 1,"business effect count \(matches)")
            ev.add("exactly_once")
            ev.add("dropped_receipts",drops)
        }
    }
    try mac.check(); await p.disconnect()
}

@MainActor private func interleavings(_ lab: RelayLab) async throws {
    let mac = try Host(lab), p = Phone(mac)
    defer { mac.close() }
    try await mac.open(); try await p.attach()
    let db = mac.desk, engine = SyncOutboxEngine(transport:p.client)
    try await engine.synchronize()
    for i in 0..<20 {
        try await ev.test("B","interleaved","Create, complete, delete, pin, steer and answer gate · \(i+1)") {
            let task = JournalTodo(text:"Plan \(i)"), obsolete = JournalTodo(text:"Obsolete \(i)")
            let memo = MemoryRecord(title:"Draft \(i)",body:"Draft",category:.knowledge)
            db.desk.todos += [task,obsolete]; db.memories.append(memo)
            try mac.sync.refresh()
            try await engine.synchronize()
            let row = try need(engine.snapshot.todos.first { $0.id == task.id.uuidString })
            let id = try engine.enqueue(op:"todo.update",body:["todo_id":.string(row.id),"patch":["finished":true]],baseRev:row.rev)
            mac.beforeCommit = { request in
                if request.opId == id {
                    db.desk.todos.removeAll { $0.id == obsolete.id }
                    try mac.sync.refresh()
                }
            }
            let work = Task { try await p.mutate("work.launch",launch("Review plan \(i)")) }
            defer { mac.beforeCommit = nil; work.cancel() }
            try await engine.drain()
            let job = try await need(work.value["session_id"]?.string)
            let gate = uid()
            try mac.gate(job,gate)
            let pin = Task { try await p.mutate("memory.organize",["action":"pin","ids":[.string(memo.id.uuidString)]]) }
            let steer = try await p.mutate("work.steer",["session_id":.string(job),"text":"Check assumptions"])
            let result = try await pin.value
            try require(result["count"] == 1 && steer["accepted"] == true)
            let approval = try await p.mutate("work.answer_gate",["session_id":.string(job),"gate_id":.string(gate),"choice":"approved"])
            try require(approval["accepted"] == true && db.lines[job]?.count == 2)
            try await engine.synchronize()
            try require(engine.snapshot.workSessions.first(where: { $0.id == job })?.gates.isEmpty == true)
            try require(engine.snapshot.todos.first(where: { $0.id == row.id })?.isFinished == true)
            try require(!engine.snapshot.todos.contains { $0.id == obsolete.id.uuidString })
            try require(engine.snapshot.memories.first(where: { $0.id == memo.id.uuidString })?.pinned == true)
            let native = try await mac.nativeSnapshot(p.id)
            try require(engine.cursor == native.syncCursor && engine.pending.isEmpty)
            // Daily review and server-owned list order are materialized by snapshot.
            try await engine.rehydrate()
            try require(engine.snapshot == native,"full snapshot mismatch")
            ev.add("identical_snapshots")
        }
    }
    try mac.check(); await p.disconnect()
}
