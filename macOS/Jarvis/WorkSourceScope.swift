import Foundation

/// Snapshot only the account and selection metadata, never tokens or record bodies.
/// A changed selection invalidates an in-flight grant even if the connector ID stays the same.
struct WorkSourceScope: Equatable, Sendable {
    let signature: String
    let account: String
    let count: Int?
    let all: Bool
    let exclusions: Int
    let kinds: [String]

    // Ignore only recognized rolling cache windows in Dreaming. A changed account,
    // include/exclude set, custom date range or provider setting still revokes a run.
    // Background agent memory grants keep their original exact snapshot semantics.
    static func dreamOptions(_ config:[String:Any], source:String) -> [String:Any] {
        var visible=config
        if ["tencent-meeting","zoom"].contains(source) {
            visible["counts"]=nil
            visible["as_of"]=nil
        }
        guard source=="usage" || source=="calendar",
              let a=config["start"] as? String, let b=config["end"] as? String else {return visible}
        let dates=ISO8601DateFormatter()
        let cal=Calendar.current
        guard let start=dates.date(from:a), let end=dates.date(from:b), cal.startOfDay(for:start)==start else{return visible}
        let roll = source=="usage" ?
            cal.date(byAdding:.day,value:6,to:start)==cal.startOfDay(for:end) :
            cal.date(byAdding:.day,value:61,to:start)==end
        if roll {
            visible["start"]=nil;visible["end"]=nil
            visible["rollingWindow"]=source
        }
        return visible
    }
    static func snapshot(_ selected: Set<String>, root: URL, dreaming:Bool = false) -> [String: Self] {
        let authorized = selected.intersection(ConnectorInfo.managedSources.union(["wechat"]))
        let cloud = authorized.filter { MemoryTools.projection($0)?.file == "connectors/records" }
        var subscriptions = [String: [String]]()
        if !cloud.isEmpty {
            let keys = cloud.sorted().map { "'" + $0 + ":default'" }.joined(separator: ",")
            let rows = ConnectorBridge.rows(
                root.appendingPathComponent("connectors/records.sqlite3"),
                "SELECT s.source,s.account,o.options FROM state s LEFT JOIN snapshot_options o ON o.source=s.source WHERE s.source IN ("
                    + keys + ")")
            for row in rows where row.count == 3 {
                let source = String(row[0].prefix(while: { $0 != ":" }))
                if cloud.contains(source) && row[0] == source + ":default" { subscriptions[source] = row }
            }
        }
        var result = [String: Self]()
        for slot in selected.compactMap(ConnectorAccount.init) where slot.readable(root) {
            guard let base = snapshot([slot.provider], root: slot.directory(root), dreaming: dreaming)[slot.provider] else { continue }
            result[slot.id] = Self(signature: StableDigest.hash([slot.id, base.signature]), account: base.account,
                                   count: base.count, all: base.all, exclusions: base.exclusions, kinds: base.kinds)
        }
        for source in authorized {
            let raw: Data
            var account = ""
            if cloud.contains(source) {
                let row = subscriptions[source] ?? []
                account = row.count == 3 ? row[1] : ""
                raw = row.count == 3 ? Data(row[2].utf8) : Data()
            } else if ["feishu", "x", "browser", "github", "messages", "whatsapp"].contains(source) {
                let path = root.appendingPathComponent(source).appendingPathComponent("settings.json")
                if FileManager.default.fileExists(atPath: path.path) {
                    guard let record = try? LocalConnector.read(path, max: 2_097_152) else { continue }
                    raw = record
                } else {
                    raw = Data()
                }
            } else {
                raw = Data()
            }
            let data = raw.isEmpty ? Data("{}".utf8) : raw
            guard let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let stable = try? JSONSerialization.data(withJSONObject: dreaming ? dreamOptions(config,source:source) : config, options: .sortedKeys)
            else { continue }
            if account.isEmpty {
                account =
                    ["uid", "user", "account", "identity"].compactMap { config[$0] }.map { String(describing: $0) }
                    .first ?? ""
            }
            let chosen = ["include", "ids", "profiles", "kinds"].compactMap { config[$0] as? [Any] }.first
            let kinds =
                source == "x"
                ? (config["kinds"] as? [String] ?? []).filter {
                    ["post", "reply", "like", "bookmark", "history"].contains($0)
                } : []
            let dynamic =
                config["all"] as? Bool == true || config["scope"] as? String == "all"
                || (chosen as? [String]) == ["*"]
            let fingerprint = StableDigest.hash([source, account, stable.base64EncodedString()])
            let publicID = account.isEmpty ? "" : String(StableDigest.hash([source, account]).prefix(6))
            result[source] = Self(
                signature: fingerprint, account: publicID, count: chosen?.count, all: dynamic,
                exclusions: (config["exclude"] as? [Any])?.count ?? 0, kinds: kinds)
        }
        return result
    }

    func menuTitle(_ source: ConnectorInfo, en: Bool) -> String {
        var pieces = [source.title(en)]
        if !account.isEmpty { pieces.append((en ? "Account " : "账号 ") + account) }
        if all {
            pieces.append(
                exclusions == 0 ? (en ? "All" : "全部") : (en ? "All except \(exclusions)" : "全部，排除 \(exclusions) 项"))
        } else if !kinds.isEmpty {
            pieces.append(kinds.joined(separator: ", "))
        } else if let count {
            pieces.append(en ? "\(count) selected" : "已选择 \(count) 项")
        } else {
            pieces.append(source.scope(en))
        }
        return pieces.joined(separator: " · ")
    }
}
