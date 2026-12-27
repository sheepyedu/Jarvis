import Foundation
import JarvisMobileCore
@testable import DeskTwin

@main struct Run {
    @MainActor static func main() async {
        let lab = RelayLab()
        do {
            try await lab.start()
            let suites: [(String, @MainActor (RelayLab) async throws -> Void)] = [
                ("A",security),("B",concurrency),("C",recovery),("D",voice),("E",journeys)
            ]
            for (id, action) in suites {
                ev.active = id
                print("Starting \(id)"); fflush(stdout)
                do { try await action(lab) } catch { ev.problem(error) }
                try ev.save()
            }
        } catch { ev.problem(error) }
        do { try await lab.stop() } catch { ev.problem(error) }
        do { try ev.scan() } catch { ev.problem(error) }
        do { try ev.save() } catch { ev.problem(error) }
        print("Recorded \(ev.rows.count) operations, \(ev.errors.count) errors")
        if !ev.errors.isEmpty { exit(1) }
    }
}
