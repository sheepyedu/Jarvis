import Foundation

/// Orca's codex-async-question-input.ts and codex-async-questions.ts use an
/// agentMessage item ID plus the index. Keep the wire format out of the chat.
struct NativeQuestionContinuation {
    typealias Object = [String:Any]
    let key: String
    let fields: [AgentQuestion]
    let codex: Bool
    var reply: String?

    static func codex(_ item: Object) -> Self? {
        guard item["type"] as? String == "agentMessage", item["delivery"] as? String == "async",
              let call = item["id"] as? String, !call.isEmpty, call.utf8.count <= 1024,
              let rows = item["questions"] as? [Object], (1...12).contains(rows.count) else { return nil }
        var fields = [AgentQuestion]()
        for (index,row) in rows.enumerated() {
            guard let title = row["title"] as? String, !title.isEmpty, title.utf8.count < 16000,
                  let id = encode(["request_user_input_async",call,index] as [Any])
            else { return nil }
            let labels = row["options"] as? [String] ?? []
            guard labels.count <= 64, labels.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 32000 }) else { return nil }
            fields.append(.init(id:id,title:title,choices:labels.map { .init(label:$0,detail:"") }))
        }
        return Self(key:"question:"+call, fields:fields, codex:true)
    }

    // An obsolete local AskUserQuestion hook can fail before the CLI even asks
    // its host for input. Never retry arbitrary tools or bypass permission denials.
    static func missingQuestionHook(_ result: Object) -> Bool {
        guard result["type"] as? String == "tool_result", result["is_error"] as? Bool == true,
              let error = result["content"] as? String else { return false }
        return error.hasPrefix("PreToolUse:AskUserQuestion hook error:") &&
            error.contains("can't open file") && error.contains("[Errno 2] No such file or directory")
    }

    static func encode(_ obj: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject:obj,options:.sortedKeys) else { return nil }
        return String(decoding:data,as:UTF8.self).replacingOccurrences(of:"<",with:"\\u003c")
            .replacingOccurrences(of:">",with:"\\u003e")
    }
    func message(_ answers: [String:String]) -> String? {
        guard answers.count == fields.count, fields.allSatisfy({ !$0.secret && $0.accepts(answers[$0.id] ?? "") })
        else { return nil }
        let rows = fields.map { field in
            ["questionItemId":field.id,"question":field.title,
             "answer":field.selected(answers[field.id] ?? "").joined(separator:", ")]
        }
        guard let body = Self.encode(rows), body.utf8.count <= 512000 else { return nil }
        if codex { return "<send_user_message_question_reply>\n"+body+"\n</send_user_message_question_reply>" }
        return "Here are my answers to your last questions. Continue using these answers, without asking the same questions again.\n"+body
    }
}
