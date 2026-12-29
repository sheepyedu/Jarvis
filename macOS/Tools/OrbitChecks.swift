import AppKit

/// No real accounts, keychain, app preferences or connector databases.
@main struct OrbitChecks {
    static func checkRibbon() {
        let art = OrbitBadgeSize.home
        precondition(art.logo >= 27 && art.codex >= art.logo && art.disc < art.halo)
        precondition(art.halo + 1.1 < UpdateFlight.hitDiameter && OrbitBadgeSize.dream.disc <= 32)
        for (w, h) in [(661, 670), (720, 560), (930, 748), (1440, 900)] {
            let size = CGSize(width: w, height: h)
            let width = UpdateFlight.titleWidth(in: size)
            let prompt = CGRect(x: (size.width - width) / 2, y: size.height * 0.52 - 68, width: width, height: 136)
            let seat = CGPoint(x: 120, y: 335)
            for count in [1, 2, 12, 20, 41, 72] {
                let times = (0..<120).map { Double($0) * 0.73 } + [718.8, 1_124.496]
                for time in times {
                    let flight = UpdateFlight(size: size, seat: seat, time: time, progress: 0, count: count)
                    let points = flight.points()
                    precondition(points.count == count)
                    for (i, point) in points.enumerated() {
                        let orbit = flight.orbit(i)
                        precondition(abs(flight.distanceToStrand(angle: orbit.angle, radius: orbit.radius)) < 0.00001)
                        precondition(point.hitDiameter > 0 && point.scale <= point.focusScale + 0.00001)
                        precondition(point.focusScale <= 1 && point.hitRect.minY >= 66)
                        precondition(CGRect(origin: .zero, size: size).contains(point.hitRect))
                        precondition(!point.hitRect.intersects(prompt))
                        let sunY = size.height * 0.52 - min(155, size.height * 0.213) - 5
                        let distance = hypot(point.center.x - size.width / 2 - 22, point.center.y - sunY)
                        precondition(distance > point.hitDiameter / 2 + 12)
                        if count <= 12 {
                            precondition(art.logo * point.scale > 22 && point.hitDiameter >= 46)
                        }
                        for other in points.prefix(i) {
                            let gap = hypot(point.center.x - other.center.x, point.center.y - other.center.y)
                            precondition(gap + 0.001 >= (point.hitDiameter + other.hitDiameter) / 2)
                        }
                    }
                }
                let folded = UpdateFlight(size: size, seat: seat, time: 2, progress: 1, count: count)
                for i in 0..<count {
                    let point = folded.point(i)
                    precondition(point.alpha == 0 && hypot(point.center.x - seat.x, point.center.y - seat.y) < 0.01)
                }
            }
        }
        print("PASS ribbon size, hit clearance, narrow/wide layouts, dense imports and book target")
    }

    @MainActor static func checkTargets() {
        let size = CGSize(width: 720, height: 560)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        let view = OrbitSurface(frame: host.bounds)
        host.addSubview(view)
        let stream = AuroraStream()
        stream.frame = AuroraMotion(clock: 2)
        let items = ["wechat", "feishu", "gmail"].map {
            ConnectorUpdate(ConnectorInfo($0, "测试 " + $0, "Test " + $0, "", ""), at: nil, "示例", "Example")
        }
        let marker = UpdateFlight(size: size, seat: .zero, time: 2, progress: 0, count: items.count).point(0)
        var opened = ""
        func configure(dark: Bool, editing: Bool = false, dreaming: Bool = false) {
            view.configure(OrbitCanvas(
                stream: stream, items: items, seat: .zero, editing: editing, reduced: true, dark: dark,
                english: dark, dreaming: dreaming, inspect: { opened = $0 }, highlight: { _ in }))
        }
        func key(_ characters: String, _ code: UInt16) {
            view.keyDown(with: NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
        }
        for dark in [false, true] {
            configure(dark: dark)
            let targets = view.accessibilityChildren() as? [NSAccessibilityElement] ?? []
            precondition(view.acceptsFirstResponder && targets.count == items.count)
            precondition(targets[0].accessibilityLabel() == items[0].name(dark))
            let layers = view.layer?.sublayers?.first?.sublayers ?? []
            precondition(layers.count == 2 && layers.allSatisfy { $0.contents != nil && $0.contentsScale >= 3 })
            let edge = CGPoint(x: marker.hitRect.maxX - 0.5, y: marker.center.y)
            precondition(view.hitTest(view.convert(edge, to: host)) === view)
            precondition(view.hitTest(view.convert(CGPoint(x: edge.x + 1, y: edge.y), to: host)) == nil)
            func mouse(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: view.convert(edge, to: nil), modifierFlags: [], timestamp: 0,
                                   windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            view.mouseMoved(with: mouse(.mouseMoved))
            precondition(stream.inspecting && view.layer?.sublayers?.first?.animation(forKey: "focus") == nil)
            view.mouseDown(with: mouse(.leftMouseDown))
            view.mouseUp(with: mouse(.leftMouseUp))
            precondition(opened == items[0].id && !stream.inspecting)
            view.mouseDown(with: mouse(.leftMouseDown))
            precondition(stream.inspecting)
            view.mouseUp(with: mouse(.leftMouseUp))
            key("\u{f703}", 124)
            key("\u{f703}", 124)
            key("\r", 36)
            precondition(opened == items[1].id && !stream.inspecting)
            precondition(targets[2].accessibilityPerformPress() && opened == items[2].id)
            configure(dark: dark, editing: true)
            precondition(!view.acceptsFirstResponder && !targets[0].accessibilityPerformPress())
            configure(dark: dark, dreaming: true)
            precondition(!view.acceptsFirstResponder && !targets[0].accessibilityPerformPress())
            precondition(view.accessibilityChildren()?.isEmpty != false && view.hitTest(view.convert(edge, to: host)) == nil)
        }
        view.detach()
        precondition(stream.renderOrbit == nil && !stream.inspecting)
        print("PASS ribbon edge clicks, keyboard, reduced motion, bilingual accessibility and Dream protection")
    }

    @MainActor static func main() throws {
        checkRibbon()
        checkTargets()
        precondition(UpdateFlight.dreamCount==20)
        for size in [CGSize(width:720,height:560),CGSize(width:1100,height:760),CGSize(width:1440,height:900)] {
            var dispersed=false
            for frame in 0..<1800 {
                let flight=UpdateFlight(size:size,seat:.zero,time:Double(frame)/60,progress:0,count:20)
                var visible=0
                for i in 0..<20 {
                    let point=flight.infall(i)
                    precondition((0...1).contains(point.alpha) && CGRect(origin:.zero,size:size).contains(point.center))
                    let m=point.transform
                    precondition(m.a.isFinite && m.b.isFinite && m.c.isFinite && m.d.isFinite)
                    precondition(m.a == m.d && m.a > 0)
                    if point.alpha>0.1 { visible+=1 }
                    else if point.drift>0 {
                        let flakes = (0..<64).map { point.mote($0) }
                        precondition(flakes.allSatisfy { (0...1).contains($0.alpha) && $0.point.x.isFinite && $0.point.y.isFinite })
                        if flakes.contains(where: { $0.alpha>0.1 }) { visible+=1 }
                        if flakes.contains(where: { $0.alpha>0.2 && hypot($0.point.x-30,$0.point.y-30)>25 }) { dispersed=true }
                        if point.drift>0.97 { precondition(flakes.allSatisfy { $0.alpha==0 }) }
                    }
                }
                precondition(visible>=18)
            }
            precondition(dispersed)
        }
        print("PASS twenty slots, at least 18 visible, finite transforms, disintegration and horizon fade over 5400 frames")
        let now = Date(timeIntervalSince1970: 1_768_118_400)
        func connected(_ id: String, age: TimeInterval = 20) -> ConnectorInfo {
            var item = ConnectorInfo(id, "测试 " + id, "Example " + id, "", "")
            item.connected = true
            item.lastSync = now.addingTimeInterval(-age)
            return item
        }
        func digest(_ item: ConnectorInfo) -> ConnectorUpdate {
            ConnectorUpdate(item, at: item.lastSync, "私有摘要", "Private digest")
        }
        func orbit(_ items: [ConnectorInfo], _ recent: [ConnectorUpdate] = []) -> [ConnectorUpdate] {
            ConnectorUpdate.orbit(items, recent: recent, now: now)
        }

        let active = connected("gmail")
        var off = connected("calendar")
        off.selected = false
        var paused = connected("browser")
        paused.paused = true
        var failed = connected("github")
        failed.issue = true
        var removed = connected("notion")
        removed.connected = false
        var waiting = connected("messages")
        waiting.lastSync = nil
        let future = connected("zoom", age: -1)
        let noSummary = connected("whatsapp")
        let expired = connected("x", age: 86_401)
        let boundary = connected("feishu", age: 86_400)
        let rows = [expired, active, off, paused, failed, waiting, removed, noSummary, future, boundary]
        let digests = rows.filter { $0.id != noSummary.id && $0.lastSync != nil }.map(digest)
        let markers = orbit(rows, digests)
        precondition(orbit([], digests).isEmpty && orbit([removed], digests).isEmpty)
        precondition(markers.map(\.id) == ConnectorInfo.catalog.filter { row in
            rows.contains { $0.id == row.id && $0.connected }
        }.map(\.id))
        let byID = Dictionary(uniqueKeysWithValues: markers.map { ($0.id, $0) })
        precondition(byID[active.id] == digest(active) && byID[boundary.id] == digest(boundary))
        precondition(byID[off.id]?.state == .disabled && byID[paused.id]?.state == .paused)
        precondition(byID[failed.id]?.state == .issue && byID[future.id]?.state == .issue)
        precondition(byID[waiting.id]?.state == .waiting && byID[future.id]?.date == nil)
        precondition(byID[expired.id]?.state == .quiet && byID[noSummary.id]?.state == .quiet)
        precondition(markers.filter(\.isMuted).allSatisfy { $0.date == nil })
        precondition(markers.filter(\.hasDigest).count == 2)
        for marker in markers where !marker.hasDigest {
            for english in [true, false] {
                let text = marker.summary(english) + marker.moment(english)
                precondition(!text.isEmpty && !text.contains("私有摘要") && !text.contains("Private digest"))
            }
        }
        let refreshed = connected("gmail", age: 1)
        precondition(orbit([refreshed], digests).first?.state == .quiet)
        precondition(orbit([active, active], digests + digests) == [digest(active)])
        let conflict = connected(off.id)
        precondition(orbit([conflict, off], digests) == orbit([off, conflict], digests))
        precondition(orbit([conflict, off], digests).first?.state == .disabled)
        precondition(orbit([refreshed, active], digests).first?.state == .issue)

        // Guide-only imports stay out of the orbit. Receipts with sync metadata
        // work without opening the external file named in the import.
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let guide = LocalConnector(id: "local-guide", name: "Guide", scope: "", guide: "", agent: "")
        var imported = [ConnectorInfo]()
        for i in 1...32 {
            let source = LocalConnector(
                id: "local-x\(i)", name: "Imported \(i)", scope: "", guide: "", agent: "",
                sourcePath: root.appendingPathComponent("missing-\(i)").path, synced: now, count: i)
            imported.append(source.info)
        }
        let recent = ConnectorBridge.updates(imported, now: now, root: root)
        let all = rows + imported + [guide.info]
        let sources = orbit(all, digests + recent)
        precondition(sources.count == markers.count + imported.count)
        precondition(sources.filter(\.hasDigest).count == 2 + imported.count)
        precondition(sources == orbit(all.reversed(), (recent + digests).reversed()))
        precondition(sources.map(\.id) == orbit(all).map(\.id))
        precondition(orbit([guide.info]).isEmpty)
        print("Orbit checks passed for \(sources.count) connected apps, status, privacy, refresh, duplicates and imports")
    }
}
