import Foundation
import JarvisMobileCore
@testable import DeskTwin

@MainActor func journeys(_ lab: RelayLab) async throws {
    let topics = [
        "Prepare the weekly project review", "Check release test results", "Summarize an interview",
        "Reconcile the travel budget", "Organize a paper reading list", "Draft tomorrow’s agenda",
        "Review a partner proposal", "Check experiment results", "Plan a campus visit",
        "Prepare a design walkthrough", "Summarize field notes", "Review an incident timeline",
        "Clean up meeting follow-ups", "Inspect a delivery checklist", "Prepare a research handoff"
    ]
    // Five independent desks per wave. Every journey has its own keypairs,
    // connections, measured outage and result. Sharing a sleep would hide races.
    for offset in stride(from:0,to:topics.count,by:5) {
        let jobs = (offset..<(offset+5)).map { i in
            Task { @MainActor in
                try await ev.test("E","two phones + Mac",topics[i]) {
                    try await journey(lab,topics[i],i)
                }
            }
        }
        for job in jobs {
            do { try await job.value } catch { ev.problem(error) }
        }
    }
}

@MainActor private func journey(_ lab: RelayLab,_ topic: String,_ i: Int) async throws {
    let mac = try Host(lab), owner = Phone(mac), companion = Phone(mac)
    defer { mac.close() }
    try await mac.open()
    try await owner.attach()
    // Leave the second authenticated device on its own active QR room so the
    // mobile-path outage can target just the owner while the desk stays live.
    try await companion.pair()
    let desk = mac.desk, key = uid(), item = JournalTodo(text:topic)
    desk.desk.todos.append(item)
    desk.dream.messages.append(.init(id:key,at:Date(),kind:"proposal",title:topic,
            text:"Prioritize this task today?",todo:item.id,refs:[],replay:false))
    let engine = SyncOutboxEngine(transport:owner.client)
    try await engine.synchronize()
    let status = try await owner.rpc("dream.status")
    let proposal = try need(status["proposals"]?.array?.first)
    try require(proposal["title"]?.string == topic && proposal["id"]?.string == key)
    let decision = try await owner.mutate("dream.action",["item_id":.string(key),"decision":"accept"])
    try require(decision["decision"] == "accept" && desk.dream.messages.first?.resolved != nil)
    // Model the desktop reaction to acceptance. Work execution is synthetic,
    // while RPC authorization, revisions, decisions and pagination are native.
    desk.desk.todos[0].priority = true
    try mac.sync.refresh()
    try await engine.synchronize()
    try require(engine.snapshot.todos.first?.priority == true && engine.snapshot.dreamDigest?.proposals.isEmpty == true)
    let launchID = uid()
    let work = try await owner.mutate("work.launch",launch(topic,i.isMultiple(of:2) ? "workspaceWrite" : "readOnly"),id:launchID)
    let job = try need(work["session_id"]?.string), gate = uid()
    try require(desk.work.count == 1 && desk.lines[job]?.first?.mobileString("text") == topic)
    let old = await owner.client.sessionID
    try await lab.fault(mac.rid,"cut=4000")
    let began = uptime()
    try await waitUntil("owner disconnected") { await owner.client.state == .disconnected }
    let saved = try engine.enqueue(op:"memory.create",body:["title":.string(topic),"body":"Follow up after approval"])
    try mac.gate(job,gate)
    let other = try await companion.snapshot()
    try require(other.workSessions.first?.gates.first?.id == gate && other.todos.first?.priority == true)
    let note = "Second device: \(topic)"
    _ = try await companion.mutate("todo.create",["text":.string(note)])
    try require(!mac.committed.contains(saved))
    let delay = 4020 - Int(uptime()-began)
    if delay > 0 { try await sleepMS(delay) }
    try await engine.reconnect()
    let outage = uptime()-began
    try require(outage >= 4000 && engine.pending.isEmpty && mac.committed.filter { $0 == saved }.count == 1)
    ev.measure("journey_reconnect_ms",outage)
    try require(await owner.client.sessionID != old)
    try require(engine.snapshot.todos.contains { $0.text == note })
    let waiting = try need(engine.snapshot.workSessions.first(where: { $0.id == job }))
    try require(waiting.status == "waiting" && waiting.gates.first?.id == gate)
    let approved = try await owner.mutate("work.answer_gate",["session_id":.string(job),
                                         "gate_id":.string(gate),"choice":"approved"])
    try require(approved["accepted"] == true && (desk.work[job]?["gates"] as? [Wire])?.isEmpty == true)
    let result = "Review ready · " + topic
    desk.work[job]?["live"] = false
    desk.work[job]?["status"] = "idle"
    desk.work[job]?["last_seq"] = 2
    desk.lines[job]?.append(["id":uid(),"seq":2,"mine":false,"text":result])
    let taskIndex = try need(desk.desk.todos.firstIndex { $0.id == item.id })
    desk.desk.todos[taskIndex].finished = Date()
    try mac.sync.refresh()
    let pushText = ev.tag("push") + " " + result
    try await owner.notify(pushText,route:"work/"+job)
    try require(try await companion.pending().isEmpty)
    let n = try await owner.drainOne(pushText)
    try require(n.kind == .workDone && n.route == "work/"+job)
    let route = String(n.route.dropFirst(5))
    let page = try await owner.rpc("work.stream",["session_id":.string(route),"direction":"hydrate","limit":1])
    let hydrated = try JSONValue.object(page).decode(MobileWorkStreamPage.self)
    var view = waiting
    try view.apply(hydrated,direction:.hydrate)
    try require(view.lines.last?.text == result && view.hasOlder)
    let older = try await owner.rpc("work.stream",["session_id":.string(route),"direction":"older","seq":2,"limit":1])
    try view.apply(JSONValue.object(older).decode(MobileWorkStreamPage.self),direction:.older)
    try require(view.lines.map(\.text) == [topic,result] && !view.hasOlder)
    let after = try await companion.rpc("work.stream",["session_id":.string(job),"direction":"after","seq":1])
    try require(after["lines"]?.array?.first?["text"]?.string == result)
    try await engine.synchronize()
    try await engine.rehydrate()
    try require(try await mac.nativeSnapshot(owner.id) == engine.snapshot)
    let second = try await companion.snapshot()
    try require(second.workSessions == engine.snapshot.workSessions && second.memories == engine.snapshot.memories)
    try require(second.todos == engine.snapshot.todos && second.todos.filter(\.isFinished).count == 1)
    try require(second.syncCursor == engine.cursor && mac.committed.filter { $0 == launchID }.count == 1)
    try mac.check()
    ev.add("chained_journeys")
    await companion.disconnect(); await owner.disconnect()
}
