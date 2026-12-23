import AppKit
import Foundation
import SQLite3

@MainActor func checkSignalInputs(at home: URL) throws {
    checkOrbitSurface()
    let fm = FileManager.default
    let root = home.appendingPathComponent("connector-fixtures")
    let syncDate = Date(timeIntervalSince1970: 1_768_118_400)
    for folder in ["messages", "connectors", "browser"] {
        try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
    }
    let timestamp = Int(syncDate.timeIntervalSince1970)
    let status = try JSONSerialization.data(withJSONObject: ["last_ok": timestamp, "changed_or_new": 3])
    try status.write(to: root.appendingPathComponent("messages/status.json"))
    func database(_ file: String, _ sql: String) {
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        precondition(sqlite3_open(root.appendingPathComponent(file).path, &db) == SQLITE_OK)
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
    let date = ISO8601DateFormatter().string(from: syncDate)
    database(
        "connectors/records.sqlite3",
        """
        CREATE TABLE state (source TEXT, last_ok TEXT,last_error TEXT);
        INSERT INTO state VALUES ('gmail:default','\(date)',NULL);
        CREATE TABLE records (source TEXT, payload TEXT);
        INSERT INTO records VALUES ('gmail:default','{"title":"SECRET","meta":{"attachments":[1]}}'),
                                   ('gmail:other','{"title":"SECRET"}');
        """)
    database(
        "browser/visits.sqlite3",
        """
        CREATE TABLE visits(ts INTEGER, host TEXT, kind TEXT);
        INSERT INTO visits VALUES (\(timestamp*1000),'SECRET','code'),
                                  (\((timestamp-86460)*1000),'SECRET','paper');
        """)
    var items = ConnectorInfo.catalog.filter { ["messages", "gmail", "browser"].contains($0.id) }
    for i in items.indices {
        items[i].lastSync = syncDate
        items[i].connected = true
    }
    let pulses = ConnectorBridge.updates(items, now: syncDate.addingTimeInterval(12), root: root)
    precondition(pulses.count == 3)
    precondition(pulses.first { $0.id == "messages" }!.zh.contains("3"))
    precondition(pulses.first { $0.id == "gmail" }!.zh.contains("1 封带有附件"))
    precondition(pulses.first { $0.id == "browser" }!.zh.contains("代码与文档 1"))
    precondition(!pulses.contains { ($0.zh + $0.en).contains("SECRET") })
    for delta in [-2.0, 86_401.0] {
        precondition(ConnectorBridge.updates(items, now: syncDate.addingTimeInterval(delta), root: root).isEmpty)
    }
    items[0].selected = false
    items[1].paused = true
    items[2].issue = true
    precondition(ConnectorBridge.updates(items, now: syncDate, root: root).isEmpty)
    for size in [CGSize(width: 790, height: 670), CGSize(width: 930, height: 748), CGSize(width: 1400, height: 810)] {
        let seat = CGPoint(x: size.width / 2 - 280, y: size.height / 2 + 118)
        for count in 1...20 {
            for t in stride(from: 0.0, to: 62.0, by: 0.5) {
                let open = UpdateFlight(size: size, seat: seat, time: t, progress: 0, count: count)
                let folded = UpdateFlight(size: size, seat: seat, time: t, progress: 1, count: count)
                var previous = [CGPoint]()
                for i in 0..<count {
                    let marker = open.point(i)
                    let point = marker.center
                    let orbit = open.orbit(i)
                    precondition(abs(open.distanceToStrand(angle: orbit.angle, radius: orbit.radius)) < 0.001)
                    precondition((0.62...1.0).contains(marker.scale))
                    precondition(
                        point.x > 20 && point.x < size.width - 20 && point.y >= 90 && point.y < size.height - 20)
                    precondition(!previous.contains { hypot($0.x - point.x, $0.y - point.y) < 35 })
                    previous.append(point)
                    let end = folded.point(i)
                    precondition(end.alpha == 0 && hypot(end.center.x - seat.x, end.center.y - seat.y) < 0.01)
                }
            }
        }
    }
    print("Signal checks passed for enabled sources, freshness, privacy, positions and book target")
}

@MainActor func checkOrbitSurface() {
    let size = CGSize(width: 930, height: 748)
    let host = NSView(frame: CGRect(origin: .zero, size: size))
    let board = OrbitSurface(frame: host.bounds)
    host.addSubview(board)
    let stream = AuroraStream()
    let seat = CGPoint(x: 180, y: 483)
    let items = ConnectorInfo.catalog.prefix(18).map { ConnectorUpdate($0, at: Date(), "示例", "Demo") }
    var opened = ""
    func apply(_ rows: [ConnectorUpdate], editing: Bool = false, reduced: Bool = false) {
        board.configure(
            OrbitCanvas(
                stream: stream, items: rows, seat: seat, editing: editing,
                reduced: reduced, dark: true, english: false,
                inspect: { opened = $0 }, highlight: { _ in }))
    }
    apply(items)
    var motion = AuroraMotion()
    motion.clock = 2
    stream.frame = motion
    stream.renderOrbit?(motion, CACurrentMediaTime())
    let flight = UpdateFlight(size: size, seat: seat, time: 2, progress: 0, count: items.count)
    let layers = board.layer!.sublayers!
    precondition(layers.count == items.count)
    let buttons = board.accessibilityChildren() as? [NSAccessibilityElement] ?? []
    precondition(buttons.count == items.count)
    for (i, layer) in layers.enumerated() {
        let center = flight.point(i).center
        precondition(hypot(layer.position.x - center.x, layer.position.y - center.y) < 0.01)
        precondition(layer.sublayers?.count == 2 && layer.sublayers!.allSatisfy { $0.contents != nil })
        precondition(board.hitTest(board.convert(center, to: host)) === board)
        precondition(buttons[i].isAccessibilityEnabled() && buttons[i].accessibilityPerformPress())
        precondition(opened == items[i].id)
    }
    precondition(board.hitTest(CGPoint(x: 465, y: 374)) == nil)
    apply(items, editing: true)
    stream.renderOrbit?(motion, CACurrentMediaTime() + 1)
    precondition(
        layers.allSatisfy { $0.opacity == 0 && hypot($0.position.x - seat.x, $0.position.y - seat.y) < 0.01 })
    precondition(board.accessibilityChildren()?.isEmpty != false)
    apply(Array(items.prefix(3)), reduced: true)
    precondition(board.layer?.sublayers?.count == 3)
    apply([])
    precondition(board.layer?.sublayers?.isEmpty != false)
    board.detach()
    precondition(stream.renderOrbit == nil && !stream.inspecting)
    print("Orbit surface passed: artwork, hit targets, accessibility, fold, reduced motion, removal, detach")
}
