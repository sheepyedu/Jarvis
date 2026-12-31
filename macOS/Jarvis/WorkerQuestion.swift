import SwiftUI

/// Only the run owner's interactive UI can supply a trusted, one-time decision.
struct WorkerQuestion: Identifiable, Equatable {
    let owner: JarvisNode
    let run: String
    let dispatch: String
    let id: String
    let sender: String
    let question: String

    static func pending(_ owner: JarvisNode, run: String) async throws -> [Self] {
        let response = try await owner.call("worker.list", ["run": run])
        return (response["items"] as? [JarvisNode.Object] ?? []).compactMap { row in
            guard row["state"] as? String == "waiting", let id = row["prompt"] as? String,
                let sender = row["assignee"] as? String, let dispatch = row["id"] as? String,
                let question = row["question"] as? String else { return nil }
            return Self(owner: owner, run: run, dispatch: dispatch, id: id, sender: sender, question: question)
        }
    }

    func decide(allow: Bool) async throws {
        let action = allow ? "approve" : "deny"
        let response = try await owner.call(action, [
            "run": run, "dispatch": dispatch, "prompt": id,
            "reason": allow ? "Owner allowed once" : "Owner denied"
        ], request: action + "-" + id, host: true)
        guard response["id"] as? String == dispatch, response["prompt"] as? String == id,
            response["decision"] as? String == action else { throw WorkIssue.noAnswer }
    }
}

struct WorkerDecisionCard: View {
    let question: WorkerQuestion
    let english: Bool
    let respond: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(english ? "Decision required" : "等待你确认", deskIcon: "hand.raised.fill")
                    .deskFont(.headline).foregroundStyle(.orange)
                Spacer()
                Text(String(question.sender.suffix(8)) + "  ·  " + String(question.dispatch.suffix(8)))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Text(verbatim: question.question).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack {
                Text(english ? "This request only. No system or memory permissions change." : "仅对本次请求生效。不会更改系统或记忆权限。")
                    .deskFont(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(english ? "Deny" : "拒绝") { respond(false) }
                Button(english ? "Allow once" : "允许一次") { respond(true) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(13)
        .background(.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.orange.opacity(0.23)))
    }
}
