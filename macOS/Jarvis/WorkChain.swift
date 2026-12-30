import ApplicationServices
import CryptoKit
import Foundation

/// One bounded result for the Work task list. Ordinary restarts never relaunch these tasks.
struct WorkLaunch: Identifiable, Codable {
    enum Status: String, Codable { case running, succeeded, cancelled, failed }
    let id: UUID
    let parent: UUID
    let chat: UUID
    let profile: String
    let question: UUID
    let round: Int
    let request: String?
    let signature: String
    let provider: String
    let directory: URL
    let level: String
    let text: String
    var started = Date()
    var finished: Date?
    var status: Status = .running
    var failure: String?
    var result: String?
    var journal: WorkJournal?
    var truncated = false
    var memoryScope: WorkMemoryScope?
    var targetID: String?
    var attachmentIDs: [String]?
    var pairedTarget: Bool?
    var remoteServerID: String?
    var remoteDirectory: String?
    var memberID: String?
    var agent: WorkAgent? { WorkAgent(rawValue: provider) }

    // Keep the user's original task for display and idempotency. Only the
    // local worker receives this execution envelope; external chats never do.
    static let executionContext = """
        You are the Work session already started by Jarvis. Perform the assignment here and return the result directly.
        Do not start another Work session or prepare an unsent handoff in place of doing the task.
        Respect the task's limits. If an essential input is missing, begin your reply with [NEEDS_INPUT] and ask for it.
        Assignment:
        """
    mutating func classifyReply(_ reply: String) {
        guard targetID == nil else { return }
        let value = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("[NEEDS_INPUT]") {
            status = .failed
            failure = "needs_input"
            result = String(value.dropFirst("[NEEDS_INPUT]".count).prefix(65536)).trimmingCharacters(in:.whitespacesAndNewlines)
            return
        }
        let draftRequested = text.range(of:#"(?i)(只.{0,4}草稿|写.{0,4}草稿|起草|拟稿|draft (?:a |an |the )?|prepare a draft)"#, options:.regularExpression) != nil
        guard !draftRequested, value.count < 1500,
            value.range(of:#"(?i)(任务草稿|work.{0,16}草稿|unsent (?:work |task )?draft|work draft)"#, options:.regularExpression) != nil,
            value.range(of:#"(?i)([未没].{0,4}(发送|启动|执行)|unsent|not (?:been )?(?:started|sent|executed))"#, options:.regularExpression) != nil
        else { return }
        status = .failed
        failure = "draft_only"
    }

    func matches(_ home: URL, chat id: UUID) -> Bool {
        chat == id && profile == Self.profileID(home)
    }
    static func profileID(_ home: URL) -> String {
        digest([home.standardizedFileURL.path])
    }
    static func digest(_ fields: [String]) -> String {
        SHA256.hash(data: Data(fields.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func page(offset: Int) -> [String: Any] {
        var out: [String: Any] = [
            "id": id.uuidString, "agent": provider, "directory": directory.path, "access": level,
            "sender": "jarvis", "jarvis_id": targetID ?? WorkRoute.native(id).session,
            "transport": targetID == nil ? "cli" : (pairedTarget == true ? "jarvis" : "desktop"),
            "memory_scope": memoryScope?.mode.rawValue ?? "off",
            "memory_sources": memoryScope?.sources.sorted() ?? [],
            "round": round, "status": status.rawValue, "started_at": started.ISO8601Format(),
        ]
        if let remoteServerID {
            out["host"] = "remote:" + remoteServerID
            out["directory"] = remoteDirectory ?? "~"
            out["transport"] = "ssh"
            if failure == "unconfirmed_after_restart" { out["status"] = "unverifiable"; out["liveness"] = "unverifiable" }
        }
        if let memberID { out["target_id"] = memberID; out["jarvis_id"] = memberID }
        if let targetID {
            out["target_id"] = targetID
            out["access"] = pairedTarget == true ? "receiver_controlled" : "external"
        }
        if let journal {
            out["workers"] = journal.children.prefix(32).map {
                ["id": $0.id, "name": $0.title, "status": $0.phase.rawValue, "latest": String($0.note.prefix(400))]
            }
        }
        if let request { out["request_id"] = request }
        if let finished { out["finished_at"] = finished.ISO8601Format() }
        if let failure { out["error"] = failure }
        if let result {
            let slice = result.unicodeScalars.dropFirst(offset).prefix(2001)
            out["result"] = String(slice.prefix(2000))
            if slice.count > 2000 { out["next_offset"] = offset + 2000 }
            if truncated { out["truncated"] = true }
        }
        return out
    }
}
