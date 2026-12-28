import Foundation

// Swift adapter for Orca's Antigravity questions and Claude prompt replies.
// stablyai/orca @ 4d2636966e10dedccc2e788bc62edda1d9b54d25 (Resources/Orca-LICENSE.txt).
struct ProviderForm {
    typealias Obj = [String: Any]
    let questions: [AgentQuestion]
    let response: ([String: String]) -> Obj?
    static func claude(_ payload: Obj) -> Self? {
        guard payload["subtype"] as? String == "can_use_tool", payload["tool_name"] as? String == "AskUserQuestion",
            let input = payload["input"] as? Obj, let all = input["questions"] as? [Obj]
        else { return nil }
        let rows = all.map { item -> Obj in
            var result = item
            result["id"] = item["question"]
            result["isOther"] = true
            return result
        }
        guard let questions = AgentQuestion.decode(["questions": rows]) else { return nil }
        return Self(questions: questions) { draft in
            var filled = input
            filled["answers"] = draft.mapValues { $0.replacingOccurrences(of: AgentQuestion.separator, with: ", ") }
            var reply: Obj = ["behavior": "allow", "updatedInput": filled]
            if let tool = payload["tool_use_id"] as? String { reply["toolUseID"] = tool }
            return reply
        }
    }
    static func acp(_ method: String, _ p: Obj) -> Self? {
        if method == "session/request_permission" {
            guard let tool = p["toolCall"] as? Obj, let key = tool["toolCallId"] as? String,
                key.hasPrefix("interaction_"),
                let name = tool["title"] as? String, let options = p["options"] as? [Obj], !options.isEmpty
            else { return nil }
            let labels = options.compactMap { $0["name"] as? String }
            guard Set(labels).count == options.count else { return nil }
            return Self(questions: [
                AgentQuestion(
                    id: key, title: name, choices: labels.map { .init(label: $0, detail: "") }, allowsText: false)
            ]) { values in
                guard let text = values[key], let index = labels.firstIndex(of: text),
                    let id = options[index]["optionId"] as? String
                else { return nil }
                return ["outcome": ["outcome": "selected", "optionId": id]]
            }
        }
        guard method == "elicitation/create", p["mode"] as? String == "form",
            let message = p["message"] as? String,
            message.range(of: #"^The agent has (a question|\d+ questions)\.$"#, options: .regularExpression) != nil,
            let properties = (p["requestedSchema"] as? Obj)?["properties"] as? [String: Obj], !properties.isEmpty,
            properties.count <= 40
        else { return nil }
        var fields = [AgentQuestion]()
        var codes = [String: [String: String]]()
        var companions = [String: String]()
        for key in properties.keys {
            for suffix in ["__other", "_custom", "_other"] {
                if let other = properties[key + suffix], other["type"] as? String == "string", other["enum"] == nil,
                    other["oneOf"] == nil
                {
                    companions[key] = key + suffix
                    break
                }
            }
        }
        for key in properties.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending })
        where !companions.values.contains(key) {
            guard let prop = properties[key], let type = prop["type"] as? String,
                ["string", "array", "boolean"].contains(type)
            else { return nil }
            let field = (prop["items"] as? Obj) ?? prop
            var pairs = (field["oneOf"] as? [Obj]) ?? (field["enum"] as? [String] ?? []).map { ["const": $0] }
            if type == "boolean" { pairs = [["const": "true", "title": "Yes"], ["const": "false", "title": "No"]] }
            var options = [AgentQuestion.Choice]()
            for pair in pairs {
                guard let code = pair["const"] as? String else { return nil }
                let name = pair["title"] as? String ?? code
                if code == "other", companions[key] != nil {
                    codes[key, default: [:]][AgentQuestion.separator] = code
                    continue
                }
                guard !name.isEmpty, codes[key]?[name] == nil else { return nil }
                codes[key, default: [:]][name] = code
                options.append(.init(label: name, detail: pair["description"] as? String ?? ""))
            }
            if type == "array" && options.isEmpty { return nil }
            fields.append(
                .init(
                    id: key, title: prop["title"] as? String ?? prop["description"] as? String ?? key,
                    choices: options, allowsText: options.isEmpty || companions[key] != nil, multiple: type == "array"
                ))
        }
        guard !fields.isEmpty, fields.count <= 12 else { return nil }
        return Self(questions: fields) { draft in
            var content = Obj()
            for field in fields {
                let key = field.id
                guard let answer = draft[key] else { return nil }
                if field.choices.isEmpty {
                    content[key] = answer
                    continue
                }
                let labels = field.selected(answer)
                var values = labels.compactMap { codes[key]?[$0] }
                if values.count != labels.count {
                    guard let other = companions[key], labels.count == 1 else { return nil }
                    content[other] = answer
                    if let code = codes[key]?[AgentQuestion.separator] { values = [code] }
                } else if let other = companions[key] {
                    content[other] = ""
                }
                if field.multiple {
                    content[key] = values
                } else if let value = values.first {
                    if properties[key]?["type"] as? String == "boolean" {
                        content[key] = (value == "true")
                    } else {
                        content[key] = value
                    }
                }
            }
            return ["action": "accept", "content": content]
        }
    }
}
