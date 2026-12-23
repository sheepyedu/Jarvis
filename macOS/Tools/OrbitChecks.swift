import Foundation

/// No real accounts, keychain, app preferences or connector databases.
@main struct OrbitChecks {
    static func main() throws {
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
