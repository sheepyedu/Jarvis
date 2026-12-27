import Foundation
import JarvisMobileCore
@testable import DeskTwin

@MainActor func recovery(_ lab: RelayLab) async throws {
    let mac = try Host(lab), p = Phone(mac)
    defer { mac.close() }
    try await mac.open(); try await p.attach()
    let db = mac.desk
    for i in 0..<40 where i % 3 == 2 { mac.propose("queued-\(i)") }
    let initial = try await p.snapshot()
    await p.disconnect()
    var engine = try SyncOutboxEngine(fileURL:p.outbox,snapshot:initial,transport:p.client)
    var low = [String]()
    for i in 0..<40 {
        let label = "queued-\(i)"
        let op = ["todo.create","memory.create","dream.action"][i%3]
        let body: MobileBody
        switch op {
        case "todo.create": body = ["text":.string(label)]
        case "memory.create": body = ["title":.string(label),"category":"knowledge"]
        default: body = ["item_id":.string(label),"decision":"accept"]
        }
        try await ev.test("C","offline FIFO","Queue \(op) offline · \(i+1)") {
            let id = try engine.enqueue(op:op,body:body)
            low.append(id)
            try require(engine.pending.map(\.id) == low && mac.committed.isEmpty)
            try require(await p.client.sessionID == nil)
            try ev.checkDisk(p.outbox)
        }
    }
    try await ev.test("C","offline recovery","Reopen mobile outbox and drain all 40 FIFO") {
        engine = try SyncOutboxEngine(fileURL:p.outbox,snapshot:initial,transport:p.client)
        try require(engine.pending.map(\.id) == low)
        try await engine.reconnect()
        try require(mac.committed == low && engine.pending.isEmpty)
        try require(db.desk.todos.count == 14 && db.memories.count == 13)
        try require(db.dream.messages.count == 13 && db.dream.messages.allSatisfy { $0.resolved != nil })
        try await engine.synchronize()
        let expected = try await mac.nativeSnapshot(p.id)
        try require(engine.snapshot.todos == expected.todos && engine.snapshot.memories == expected.memories)
        try require(engine.snapshot.dreamDigest == expected.dreamDigest && engine.cursor == expected.syncCursor)
        try await engine.rehydrate()
        try require(engine.snapshot == expected)
        ev.add("fifo_confirmed",low.count)
    }
    await p.disconnect()
    try mac.store.policy(deviceID:p.id,maxAccess:.full,allowPrivateMemory:true)
    let old = Date().addingTimeInterval(-361)
    var high = [String]()
    for i in 0..<10 {
        let op = i.isMultiple(of:2) ? "work.launch" : "chat.send"
        let body = i.isMultiple(of:2) ? launch("offline-\(i)","fullAccess") : message("offline-\(i)",full:true)
        try await ev.test("C","offline high risk","Age \(op) beyond 300 seconds · \(i+1)") {
            let token = try engine.enqueue(op:op,body:body,now:old)
            high.append(token)
            try require(engine.pending.last?.highRisk == true && mac.committed == low)
            try ev.checkDisk(p.outbox)
        }
    }
    try await ev.test("C","hold","Reconnect without executing any of ten stale commands") {
        engine = try SyncOutboxEngine(fileURL:p.outbox,snapshot:engine.snapshot,transport:p.client)
        try await engine.reconnect()
        try require(engine.pending.map(\.id) == high && engine.pending.allSatisfy { $0.status == .needsConfirmation })
        try require(mac.committed == low && !mac.requests.contains { high.contains($0.opId ?? "") })
        try require(db.work.isEmpty && db.desk.chats.isEmpty)
        ev.add("held",high.count)
        _ = try await p.client.unlockPrivate(attestedAt:Date())
    }
    for i in high.indices {
        let confirm = i < 5
        try await ev.test("C",confirm ? "confirm" : "discard","Decide held command \(i+1)") {
            if confirm { try engine.confirm(id:high[i]) } else { try engine.discard(id:high[i]) }
            try await engine.drain()
            try require(mac.committed == low + high.prefix(min(5,i+1)))
            let seen = mac.requests.filter { $0.opId == high[i] }
            if confirm { try require(seen.count == 1 && seen[0].body["confirmed"] == true) }
            else { try require(seen.isEmpty) }
            try ev.checkDisk(p.outbox)
        }
    }
    try require(engine.pending.isEmpty && db.work.count == 3 && db.desk.chats.count == 2)
    try await ev.test("C","volatile private edit","Legacy private RPC stays in RAM through outbox rewrites") {
        await p.disconnect()
        let value = ev.tag("private")
        let secret = try engine.enqueue(op:"memory.create",body:["title":.string(value),"body":.string(value),"is_private":true])
        try ev.checkDisk(p.outbox)
        let before = try Data(contentsOf:p.outbox)
        try require(before == Data("[]".utf8))
        let publicID = try engine.enqueue(op:"todo.create",body:["text":"only public record"])
        try ev.checkDisk(p.outbox)
        let replica = try SyncOutboxEngine(fileURL:p.outbox)
        try require(replica.pending.map(\.id) == [publicID] && engine.pending.map(\.id) == [secret,publicID])
        try ev.checkDisk(p.outbox)
        try await p.connect()
        _ = try await p.client.unlockPrivate(attestedAt:Date())
        try await engine.drain()
        try ev.checkDisk(p.outbox)
        let hidden = db.memories.filter { $0.isPrivate && $0.title == value }
        try require(hidden.count == 1 && engine.pending.isEmpty)
        try require(!engine.snapshot.memories.contains { $0.isPrivate || $0.body == value })
        try await engine.rehydrate()
        try require(!engine.snapshot.memories.contains { $0.title == value })
    }
    try await ev.test("C","mid-frame cut","Socket torn halfway through encrypted todo write") {
        let id = try engine.enqueue(op:"todo.create",body:["text":"retry incomplete frame"])
        try await lab.fault(mac.rid,"half=1")
        do { try await engine.drain(); throw Fault("mid-frame cut acknowledged") }
        catch MobileTransportError.offline {}
        catch MobileTransportError.closed {}
        catch is URLError {}
        try require(engine.pending.first?.id == id && !mac.committed.contains(id))
        try await engine.reconnect()
        try require(engine.pending.isEmpty && mac.committed.filter { $0 == id }.count == 1)
    }
    try await ev.test("C","restart","Restart Node process, retain pending iOS mutation") {
        let prior = await p.client.sessionID
        let id = try engine.enqueue(op:"todo.create",body:["text":"across relay restart"])
        try await lab.stop()
        try await waitUntil("phone observes relay restart") { await p.client.state == .disconnected }
        mac.close()
        try require(engine.pending.first?.id == id && !mac.committed.contains(id))
        try await lab.start()
        try await mac.open()
        engine = try SyncOutboxEngine(fileURL:p.outbox,snapshot:engine.snapshot,transport:p.client)
        try require(engine.pending.map(\.id) == [id])
        try await engine.reconnect()
        try require(await p.client.sessionID != prior)
        try require(engine.pending.isEmpty && mac.committed.filter { $0 == id }.count == 1)
        try await engine.synchronize()
    }
    try await ev.test("C","sleep and gap","Mac sleep, compact >2,000 events, auto-rehydrate then drain") {
        mac.close()
        try await waitUntil("host offline signal") { await p.client.state == .disconnected }
        let queued = try engine.enqueue(op:"todo.create",body:["text":"sleep intent"])
        do { try await engine.reconnect(); throw Fault("connected to sleeping Mac") }
        catch MobileTransportError.hostOffline {}
        try require(engine.pending.first?.id == queued && !mac.committed.contains(queued))
        let then = mac.sync.syncCursor, oldChats = db.desk.chats
        db.desk.chats += (0..<2001).map { _ in ChatLog() }
        try mac.sync.refresh()
        db.desk.chats = oldChats
        db.desk.todos.append(JournalTodo(text:"woke up"))
        try mac.sync.refresh()
        try require(mac.sync.syncCursor-then > 2000)
        let snapshots = mac.snapshots, gaps = mac.gaps
        try await mac.open()
        try await engine.reconnect()
        try require(mac.gaps == gaps+1 && mac.snapshots == snapshots+1 && !engine.needsSnapshot)
        try require(engine.pending.isEmpty && mac.committed.filter { $0 == queued }.count == 1)
        try require(engine.snapshot.todos.contains { $0.text == "woke up" })
        try await engine.synchronize()
        let native = try await mac.nativeSnapshot(p.id)
        try require(native == engine.snapshot,"post-gap convergence")
        ev.add("compacted_events",Int(mac.sync.syncCursor-then-1))
    }
    try await ev.test("C","event reorder","Process encrypted delta #2 before #1 and discard stale replay") {
        mac.streamEvents = true
        defer { mac.streamEvents = false }
        p.events.removeAll()
        for n in 0..<2 {
            db.desk.todos.insert(JournalTodo(text:"out of order \(n)"),at:0)
            try mac.sync.refresh()
        }
        try await mac.flush()
        let one = try await p.nextEvent("todo.create"), two = try await p.nextEvent("todo.create")
        let count = mac.snapshots
        try require((one.cursor ?? 0)+1 == two.cursor)
        try await engine.receive(two)
        try await engine.receive(one)
        try await engine.receive(two)
        try require(mac.snapshots == count+1 && engine.cursor == two.cursor)
        try require(try await mac.nativeSnapshot(p.id) == engine.snapshot)
    }
    try await ev.test("C","auto reconnect","Brief path loss, signed automatic recovery and calm banner") {
        try await p.signed(auto:true)
        let old = await p.client.sessionID
        var reveal = CalmStatusReveal()
        let t = uptime()
        try await lab.fault(mac.rid,"cut=250")
        try await waitUntil("NW reconnecting") { await p.client.state == .reconnecting }
        try await waitUntil("automatic reauthentication",ms:9000) {
            let healthy = await p.client.sessionID != nil
            let dt = (uptime()-t)/1000
            let shown = reveal.update(healthy:healthy,now:dt)
            if dt < 1.5 { try require(!shown,"brief loss flashed a banner") }
            return healthy
        }
        ev.measure("automatic_reconnect_ms",uptime()-t)
        try require(await p.client.sessionID != old)
        try require(try await p.snapshot().syncCursor == engine.cursor)
    }
    try await ev.test("C","calm banner","Recover at 50, 750 and 1499 ms, sustained outage and hysteresis") {
        var banner = CalmStatusReveal()
        for i in [0.05,0.75,1.499] {
            let start = i*100
            try require(!banner.update(healthy:false,now:start))
            try require(!banner.update(healthy:false,now:start+i))
            try require(!banner.update(healthy:true,now:start+i+0.0001))
        }
        try require(!banner.update(healthy:false,now:200))
        try require(banner.update(healthy:false,now:202))
        try require(banner.update(healthy:true,now:203))
        try require(!banner.update(healthy:true,now:204.1))
    }
    try mac.check(); await p.disconnect()
}
