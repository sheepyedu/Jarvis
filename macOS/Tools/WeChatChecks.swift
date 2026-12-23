import Foundation

enum WeChatChecks {
    static func run() {
        precondition(WeChatQuery.keyword("  展览  ") == "展览")
        precondition(WeChatQuery.keyword("  ") == nil)
        precondition(WeChatQuery.keyword("a\nb") == nil)
        precondition(WeChatQuery.keyword("a\0b") == nil)
        precondition(WeChatQuery.keyword(String(repeating: "展", count: 120)) != nil)
        precondition(WeChatQuery.keyword(String(repeating: "展", count: 121)) == nil)
        let row = #"{"chat":"展览筹备","sender":"弥生","body":"展览 [🔗](file:///tmp/test)","time":1720103300,"mine":false}"#
        func decode(_ lines: [String], status: Int32 = 0) -> [WeChatQuery.Hit]? {
            let data = Data("{\"ok\":true,\"rows\":[\(lines.joined(separator: ","))]}".utf8)
            return try? WeChatQuery.decode(data, status: status)
        }
        precondition(decode([])?.isEmpty == true)
        precondition(decode([row])?.first?.body == "展览 [🔗](file:///tmp/test)")
        precondition(decode([row])?.first?.mine == false)
        precondition(decode([row.replacingOccurrences(of: "false", with: "null")])?.first?.mine == nil)
        precondition(decode([row.replacingOccurrences(of: "false", with: "true")])?.first?.mine == true)
        precondition(decode([row], status: 1) == nil)
        precondition(decode([row, "{}"]) == nil)
        precondition(decode(Array(repeating: row, count: 11)) == nil)
        precondition(decode([row.replacingOccurrences(of: "展览", with: String(repeating: "展", count: 241))]) == nil)
        for (code, expected) in [("timeout", WeChatQuery.Failure.timeout), ("DO_NOT_ECHO", .unavailable)] {
            do {
                let data = Data("{\"ok\":false,\"error\":\"\(code)\"}".utf8)
                _ = try WeChatQuery.decode(data, status: 1)
                preconditionFailure("Failed replies must not be presented as successful searches")
            } catch {
                precondition(error as? WeChatQuery.Failure == expected)
                precondition(
                    !expected.hint(false).contains("DO_NOT_ECHO") && !expected.hint(true).contains("DO_NOT_ECHO"))
            }
        }
        print("WeChat passed keyword bounds, attribution, result count, status and private errors")
    }

    #if JARVIS_PREVIEW
        @MainActor static func example() -> WeChatSearch {
            WeChatSearch(
                keyword: "展板",
                hits: [
                    .init(
                        time: 1_798_086_300, chat: "冬季展览筹备", sender: "小梁", body: "展板的纸样到了，明早十点可以一起看一下颜色。", mine: false
                    ),
                    .init(time: 1_798_085_100, chat: "冬季展览筹备", sender: "我", body: "收到，我会带着展板清单到现场。", mine: true),
                    .init(
                        time: 1_798_082_100, chat: "陈禾", sender: "陈禾", body: "我把展板宽度标在平面图上了，入口留了 1.5 米。", mine: false),
                ])
        }
    #endif
}
