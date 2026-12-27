import Foundation

/// Opt-in, session-local receiver. Queued work never alters an active turn or a draft.
@MainActor extension WorkSession {
    func authorizeSender(_ sender: String?) {
        let setting = node
        let policy = policyRevision
        authorizedSender = sender
        receiver?.cancel()
        receiver = nil
        guard let sender, !sender.isEmpty, sharing else { return }
        receiver = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard self?.node == setting, self?.policyRevision == policy, self?.sharing == true,
                    self?.authorizedSender == sender
                else { return }
                if self?.readyForDelivery == true {
                    do {
                        let data = try await setting.call("worker.next", ["from": sender])
                        if let row = (data["items"] as? [JarvisNode.Object])?.first,
                            self?.readyForDelivery == true, self?.authorizedSender == sender,
                            self?.node == setting, !Task.isCancelled
                        {
                            try await self?.receiveDispatch(row)
                        }
                    } catch { if !Task.isCancelled { self?.error = error.localizedDescription } }
                }
                try? await Task.sleep(for: .seconds(setting.remote.isEmpty ? 5 : 15))
            }
        }
    }
    private var readyForDelivery: Bool {
        !unsettled && folder != nil && handling == nil && !acceptingDelivery
            && (self !== Self.shared || memoryApp?.workDraft.isEmpty == true)
    }
    func receiveDispatch(_ row: JarvisNode.Object) async throws {
        let endpoint = node
        let before = policyRevision
        guard readyForDelivery, sharing, row["to"] as? String == endpoint.actorID,
            let rid = row["run"] as? String, let attempt = row["dispatch"] as? String,
            let text = row["text"] as? String
        else { throw JarvisNode.Failure.service("busy_or_wrong_target") }
        let coords = ["run": rid, "dispatch": attempt]
        acceptingDelivery = true
        defer { acceptingDelivery = false }
        let brief = try await endpoint.call("brief", coords)
        guard brief["spec"] as? String == text, brief["id"] as? String == attempt,
            let sender = brief["origin"] as? String, sender == row["from"] as? String,
            brief["assignee"] as? String == endpoint.actorID,
            let taskID = brief["task"] as? String, taskID == row["task"] as? String,
            brief["state"] as? String == "queued",
            let manifest = brief["manifest"] as? [JarvisNode.Object],
            manifest.count <= 32,
            manifest.compactMap({ $0["id"] as? String }) == row["attachments"] as? [String]
        else { throw JarvisNode.Failure.service("dispatch_mismatch") }
        var permission: JarvisNode.Object = ["memory_scope": brief["memory_scope"] as? String ?? "off"]
        if let sources = brief["memory_sources"] as? [String], !sources.isEmpty {
            permission["memory_sources"] = sources
        }
        let requested =
            WorkMemoryScope(arguments: permission, enabled: Set(permission["memory_sources"] as? [String] ?? []))
            ?? .init(mode: .off)
        let scope = requested.bounded(by: memoryScope)
        #if JARVIS_SANDBOX
        let directory = SandboxRuntime.scratchDirectory
            .appendingPathComponent("Jarvis-Exchange-" + UUID().uuidString, isDirectory: true)
        #else
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Jarvis-Exchange-" + UUID().uuidString, isDirectory: true)
        #endif
        var files = [URL]()
        var launched = false
        defer { if !launched && !manifest.isEmpty { try? FileManager.default.removeItem(at: directory) } }
        if !manifest.isEmpty {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for (index, ref) in manifest.enumerated() {
                guard let doc = ref["doc"] as? String, let file = ref["id"] as? String,
                    let name = ref["name"] as? String, name == (name as NSString).lastPathComponent,
                    name.rangeOfCharacter(from: .controlCharacters) == nil
                else { throw JarvisNode.Failure.service("invalid_attachment") }
                let path = directory.appendingPathComponent(String(index) + "-" + name)
                try await endpoint.download(doc: doc, file: file, to: path)
                files.append(path)
            }
            _ = try WorkFiles(files, agent)
        }
        try Task.checkCancellation()
        guard endpoint == node, before == policyRevision, !active, !unsettled else {
            throw JarvisNode.Failure.service("scope_changed")
        }
        let accept: JarvisNode.Object = [
            "run": rid, "dispatch": attempt, "effective_scope": scope.mode.rawValue,
            "effective_sources": scope.sources.sorted(),
        ]
        // Each live receive invocation owns a unique claim. A reply lost in
        // transport can be replayed by that invocation, never by a second worker.
        let claim = "accept-" + UUID().uuidString
        var acknowledged = false
        var delay = 2
        while !acknowledged {
            try Task.checkCancellation()
            guard endpoint == node, before == policyRevision, sharing else { throw WorkIssue.authorization }
            do {
                let receipt = try await endpoint.call("worker.accept", accept, request: claim)
                guard receipt["state"] as? String == "running", receipt["id"] as? String == attempt else {
                    throw WorkIssue.failed
                }
                if receipt["replayed"] as? Bool == true {
                    let latest = try await endpoint.call("worker.show", coords)
                    guard latest["state"] as? String == "running" else { throw WorkIssue.failed }
                }
                acknowledged = true
            } catch JarvisNode.Failure.service(let code)
                where code.contains("delivery_unconfirmed") || code.contains("unknown_outcome")
            {
                try await Task.sleep(for: .seconds(delay))
                delay = min(30, delay * 2)
            }
        }
        let hasFiles = !files.isEmpty
        let english = memoryApp?.english ?? JarvisLanguage.english
        if endpoint == node, sharing, before == policyRevision, !active, !Task.isCancelled,
            !unsettled, self !== Self.shared || memoryApp?.workDraft.isEmpty == true,
            submit(
                text, english: english, attachments: files, inbound: scope,
                attempt: (rid, attempt, taskID, sender),
                completion: { [weak self] outcome in
                    if hasFiles { try? FileManager.default.removeItem(at: directory) }
                    guard let self else { return }
                    self.stopObserver?.cancel()
                    self.stopObserver = nil
                    let response: String?
                    if case .success(let id) = outcome {
                        response = self.lines.first(where: { $0.id == id })?.text
                    } else {
                        response = nil
                    }
                    let success = response?.isEmpty == false
                    let packet: JarvisNode.Object = [
                        "run": rid, "dispatch": attempt,
                        "status": success ? "completed" : "failed",
                        "result": success ? String((response ?? "").prefix(32000)) : "Work did not finish",
                    ]
                    Task { @MainActor in
                        do {
                            // Stage the result durably before doing any remote status lookup.
                            // Losing the reply cannot lose the work or submit a second attempt.
                            let result = try await endpoint.call(
                                "worker.done", packet, request: "completion-" + attempt, host: true)
                            if result["status"] as? String == "pending" {
                                self.error = self.memoryApp?.t(
                                    "结果已在本机保存，等待补交回执。", "Result saved locally. Waiting to deliver.")
                            }
                        } catch { self.error = error.localizedDescription }
                    }
                })
        {
            launched = true
            stopObserver = Task { @MainActor [weak self] in
                while !Task.isCancelled && self?.active == true && self?.node == endpoint {
                    try? await Task.sleep(for: .seconds(6))
                    guard !Task.isCancelled, let answer = try? await endpoint.call("worker.show", coords),
                        !Task.isCancelled
                    else { continue }
                    if ["cancelled", "abandoned"].contains(answer["state"] as? String ?? "") {
                        self?.cancel()
                        return
                    }
                }
            }
            return
        }
        _ = try await endpoint.call(
            "worker.done", ["run": rid, "dispatch": attempt, "status": "failed", "result": "Work unavailable"],
            request: "completion-" + attempt, host: true)
        throw JarvisNode.Failure.service("worker_unavailable")
    }
}

extension JarvisNode {
    /// Resolve only the attempt that acknowledged this request. No fallback to
    /// the recipient's latest message when a turn is shared or replaced.
    @MainActor func dispatch(
        text: String, run: String, target: String, ticket: UUID, scope: WorkMemoryScope, attachments: [String],
        authorized: @MainActor () -> Bool
    ) async throws -> String {
        func reliable(_ op: String, _ args: Object, _ token: String) async throws -> Object {
            var delay = 2
            while true {
                try Task.checkCancellation()
                guard authorized() else { throw WorkIssue.authorization }
                do { return try await call(op, args, request: token) } catch Failure.service(let code)
                    where code.contains("delivery_unconfirmed") || code.contains("unknown_outcome")
                {
                    try await Task.sleep(for: .seconds(delay))
                    delay = min(30, delay * 2)
                }
            }
        }
        let task = try await reliable("task.create", ["run": run, "spec": text], "task-" + ticket.uuidString)
        guard let taskID = task["id"] as? String else { throw WorkIssue.noAnswer }
        var args: Object = ["run": run, "task": taskID, "to": target, "attachments": attachments]
        args.merge(scope.packet) { _, new in new }
        let launch = try await reliable("worker.start", args, "start-" + ticket.uuidString)
        guard let dispatch = launch["id"] as? String else { throw WorkIssue.noAnswer }
        let coords = ["run": run, "dispatch": dispatch]
        do {
            while true {
                try Task.checkCancellation()
                let receipt = try await reliable("worker.show", coords, UUID().uuidString)
                guard receipt["id"] as? String == dispatch, receipt["task"] as? String == taskID,
                    authorized(), receipt["assignee"] as? String == target, receipt["origin"] as? String == actorID
                else { throw WorkIssue.authorization }
                switch receipt["state"] as? String {
                case "completed":
                    guard let answer = receipt["output"] as? String, !answer.isEmpty else { throw WorkIssue.noAnswer }
                    return answer
                case "queued", "running", "waiting": try await Task.sleep(for: .seconds(remote.isEmpty ? 2 : 7))
                default: throw WorkIssue.failed
                }
            }
        } catch is CancellationError {
            _ = try? await call("worker.stop", coords, request: "stop-" + ticket.uuidString, host: true)
            throw CancellationError()
        }
    }
}
