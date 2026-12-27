import Foundation

/// Home callbacks use the original task and profile, never whichever tab became
/// active after a relaunch. This journal does not contain any access tokens.
struct WorkHandoff: Codable {
    let item: WorkLaunch
    let pair: NativeDestinations.Paired?
    let route: WorkRoute?
    var receipt: WorkDelivery?
    var epoch: String?

    static func file(_ id: UUID, _ home: URL) -> URL {
        home.appendingPathComponent("work-handoffs", isDirectory: true).appendingPathComponent(
            id.uuidString + ".json")
    }
    func store(_ home: URL) throws {
        guard item.profile == WorkLaunch.profileID(home) else { throw WorkIssue.authorization }
        let url = Self.file(item.id, home)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    static func remove(_ id: UUID, _ home: URL) {
        try? FileManager.default.removeItem(at: file(id, home))
    }
    static func saved(_ home: URL) -> [Self] {
        let folder = file(UUID(), home).deletingLastPathComponent()
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])) ?? []
        return files.compactMap { path -> Self? in
            guard let values = try? path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                let data = try? Data(contentsOf: path), let entry = try? JSONDecoder().decode(Self.self, from: data),
                path.lastPathComponent == entry.item.id.uuidString + ".json",
                entry.item.profile == WorkLaunch.profileID(home)
            else { return nil }
            return entry
        }.sorted { $0.item.started < $1.item.started }
    }
    @MainActor func authorized(_ defaults: UserDefaults) -> Bool {
        guard let target = item.targetID, NativeDestinations.epoch(target, orca: route != nil) == (epoch ?? "") else {
            return false
        }
        if let pair {
            let key = pair.node.id.uuidString
            let participants = defaults.dictionary(forKey: "jarvis.runtime.participants")
            return participants?[key] != nil
                && defaults.string(forKey: "jarvis.runtime.host." + key) == pair.node.remote
                && item.targetID == pair.alias
        }
        return OrcaConsent.allowed && route?.external == true && route?.id == item.targetID
            && (receipt == nil || receipt?.route == route)
    }

    /// Only query historical requests. A missing acknowledgement is never permission to send again.
    @MainActor func resolve() async throws -> WorkLaunch? {
        var finished = item
        if let peer = pair {
            let node = peer.node
            let token = item.id.uuidString
            let start = try await node.call("request.show", ["id": "start-" + token])
            guard let launch = start["receipt"] as? JarvisNode.Object,
                let id = launch["id"] as? String, launch["run"] as? String == peer.run,
                launch["assignee"] as? String == peer.recipient, launch["origin"] as? String == node.actorID
            else { return nil }
            let task = try await node.call("request.show", ["id": "task-" + token])
            guard let original = task["receipt"] as? JarvisNode.Object, let taskID = original["id"] as? String,
                original["run"] as? String == peer.run, original["spec"] as? String == item.text,
                launch["task"] as? String == taskID
            else { throw WorkIssue.authorization }
            let reply = try await node.call("worker.show", ["run": peer.run, "dispatch": id])
            guard reply["id"] as? String == id, reply["task"] as? String == taskID,
                reply["assignee"] as? String == peer.recipient, reply["origin"] as? String == node.actorID
            else { throw WorkIssue.authorization }
            switch reply["state"] as? String {
            case "completed":
                guard let output = reply["output"] as? String, !output.isEmpty else { return nil }
                finished.result = output
                finished.status = .succeeded
            case "cancelled", "abandoned": finished.status = .cancelled
            case "failed":
                finished.status = .failed
                finished.failure = "worker_failed"
            default: return nil
            }
        } else if let route, OrcaConsent.allowed {
            if var delivery = receipt {
                if delivery.waiting { delivery = try await WorkBridge.wait(delivery) }
                if delivery.waiting { return nil }
                guard delivery.success else {
                    finished.status = .failed
                    finished.failure = delivery.state
                    finished.finished = Date()
                    return finished
                }
            }
            guard OrcaConsent.allowed,
                let answer = try await NativeDestinations.answer(route, token: "JVR-" + item.id.uuidString)
            else { return nil }
            finished.result = String(answer.unicodeScalars.prefix(65536))
            finished.truncated = answer.unicodeScalars.count > 65536
            finished.status = .succeeded
        } else {
            return nil
        }
        finished.finished = Date()
        return finished
    }
}

@MainActor final class WorkRecovery {
    static let shared = WorkRecovery()
    private var monitor: Task<Void, Never>?
    private var busy = false
    func start(_ app: JarvisStore) {
        guard monitor == nil else { return }
        monitor = Task { @MainActor [weak app] in
            while !Task.isCancelled {
                guard let app else { return }
                await self.poll(app, session: .shared)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
    func poll(_ app: JarvisStore, session: WorkSession) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        // A flush is local-only if there is no pending write. Revoked peers
        // disappear from this roster, so background retries stop as well.
        for key in session.savedParticipants.keys {
            guard let id = UUID(uuidString: key),
                let host = session.defaults.string(forKey: "jarvis.runtime.host." + key), !host.isEmpty
            else { continue }
            let node = JarvisNode(id: id, remote: host)
            _ = try? await node.call("sync.flush", host: true)
        }
        guard app.pending == nil, app.homeAccess == .full, !app.storageProblem else { return }
        for packet in WorkHandoff.saved(app.home) {
            let item = packet.item
            // A speech acknowledgement can end while the original restricted
            // callback is still preparing its answer. Do not publish twice.
            if app.voice.workCallbacks.owns(parent: item.parent) { continue }
            guard let thread = app.desk.chats.first(where: { $0.id == item.chat }),
                thread.entries.contains(where: {
                    $0.id == item.question && $0.user && $0.scope == HomeAccess.full.rawValue
                }),
                !thread.entries.contains(where: { $0.workReceipts?.contains(item.id) == true })
            else {
                WorkHandoff.remove(item.id, app.home)
                continue
            }
            guard !session.workers.keys.contains(item.id), packet.authorized(session.defaults),
                let result = try? await packet.resolve(), packet.authorized(session.defaults),
                app.pending == nil, app.homeAccess == .full, !app.storageProblem,
                let index = app.desk.chats.firstIndex(where: {
                    $0.id == item.chat && $0.entries.contains(where: { $0.id == item.question })
                }),
                FileManager.default.fileExists(atPath: WorkHandoff.file(item.id, app.home).path)
            else { continue }
            if let old = session.launches.firstIndex(where: { $0.id == item.id }) {
                session.launches[old] = result
            } else {
                session.launches.append(result)
            }
            session.storeDispatch(result,app:app)
            WorkHistory.shared.importDispatches([result], in: app)
            let heading = app.t("Work 恢复回执", "Recovered Work receipt") + " · " + String(item.text.prefix(90))
            let body =
                result.result
                ?? (result.status == .cancelled ? app.t("已取消", "Cancelled") : app.t("未能完成", "Did not complete"))
            var response = Entry(
                user: false, text: heading + "\n\n" + body, scope: HomeAccess.full.rawValue,
                tools: [HomeTool.workStatus.rawValue])
            response.workReceipts = [item.id]
            app.desk.chats[index].entries.append(response)
            if !app.storageProblem { WorkHandoff.remove(item.id, app.home) }
        }
    }
}
