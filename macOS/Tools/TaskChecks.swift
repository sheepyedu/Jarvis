import Foundation

enum TaskExamples {
    static func facts(_ now: Date) -> [TodoFact] {
        let samples: [(String, String, Bool?)] = [
            ("feishu", "我明天上午会核对展览入口的动线和展板尺寸，再把结果发给你。", true),
            ("gmail", "关于下周展览，请再确认入口处的展板宽度，好让我安排印刷。", false),
            ("jarvis", "我已答应把场地勘察记录整理成一页简报，周三前交给团队。", true),
            ("messages", "请你在送印前核对印刷清单，尤其是喷绘数量。", false),
            ("done", "约好展览场地", true), ("done", "收齐三张作品图", true),
            ("whatsapp", "我已经把灯光方案发给你了。", false),
        ]
        return samples.enumerated().map { i, row in
            TodoFact(
                id: TodoDiscovery.hash("fixture-\(i)"), source: row.0, date: now.addingTimeInterval(-Double(i)),
                text: row.1, mine: row.2)
        }
    }
    static let reply = """
        {"todos":[
           {"title":"核对印刷清单","reason":"送印前需要确认喷绘数量","evidence":[{"ref":4,"summary":"对方请我在送印前核对印刷清单。","quote":"送印前核对印刷清单"}]},
           {"title":"将场地勘察记录整理成一页简报","reason":"已答应周三前交给团队","evidence":[{"ref":3,"summary":"我承诺将场地记录整理成一页。","quote":"周三前交给团队"}]},
           {"title":"确认展览入口的动线和展板尺寸","reason":"印刷安排在等待入口尺寸确认","evidence":[{"ref":1,"summary":"我答应明天上午核对入口动线和展板尺寸。","quote":"我明天上午会核对展览入口的动线和展板尺寸"},{"ref":2,"summary":"印刷方需要我确认入口处的展板宽度。","quote":"请再确认入口处的展板宽度"}]}
        ],"completed":[{"title":"落实展览场地，收齐三张作品图。","evidence":[{"ref":5,"summary":"展览场地已约好。","quote":"约好展览场地"},{"ref":6,"summary":"三张作品图已收齐。","quote":"收齐三张作品图"}]}]}
        """
}

@MainActor func checkTaskEngine(_ folder: URL) throws {
    let sample = JarvisStore(dataFolder: folder.appendingPathComponent("ai-tasks"))
    let date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(13 * 3600)
    let facts = TaskExamples.facts(date)
    let ids = Set(facts.map(\.id))
    var temp = sample.desk
    func apply(_ reply: String) throws -> Int {
        try TodoDiscovery.apply(reply, evidence: facts, newIDs: ids, now: date, english: false, to: &temp)
    }
    let n = try apply(TaskExamples.reply)
    precondition(n == 3 && temp.todos[0].proofs?.map(\.appID) == ["feishu", "gmail"])
    precondition(temp.tracking?.results.count == 1 && temp.todos[2].proofs?.first?.mine == false)
    let repeated = try apply(TaskExamples.reply)
    precondition(repeated == 0 && temp.todos.count == 3 && temp.tracking?.results.count == 1)
    sample.desk = temp
    sample.discardTodo(temp.todos[0])
    temp = sample.desk
    let again = try apply(TaskExamples.reply)
    precondition(again == 0 && temp.todos.count == 2)
    let fake = """
        {"todos":[{"title":"Wrong attribution","reason":"Wrong reason","evidence":[{"ref":999,"summary":"No record","quote":"Unverified"}]}],"completed":[{"title":"Mistaken completion","evidence":[{"ref":7,"summary":"Other person","quote":"灯光方案"}]}]}
        """
    do {
        _ = try apply(fake)
        preconditionFailure("Should reject fabricated or other-person completion")
    } catch TodoDiscovery.Failure.invalidReply {}
    for text in ["", "not JSON", "{}", TaskExamples.reply.replacingOccurrences(of: "quote", with: "broken")] {
        do {
            _ = try apply(text)
            preconditionFailure("Malformed output")
        } catch {}
    }
    let old = try JSONDecoder().decode(PersonalDesk.self, from: Data(#"{"todos":[],"chats":[],"notes":{}}"#.utf8))
    precondition(old.tracking == nil)
    let reloaded = JarvisStore(dataFolder: sample.home)
    precondition(reloaded.desk.todos.count == 2 && reloaded.desk.todos.first?.proofs?.first?.appID == "jarvis")
    print("AI tasks passed for attribution, completion, deduplication, removal and persistence")
}
