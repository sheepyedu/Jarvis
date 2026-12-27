import Foundation

/// Resolve a coherent endpoint + auth pair for a single Claude Code process.
/// Like Orca's structured launch overlay, never copy this into the app's
/// environment, a model prompt, diagnostics, a snapshot or another provider.
enum ClaudeLocal {
    static let aliases = ["opus":"ANTHROPIC_DEFAULT_OPUS_MODEL", "sonnet":"ANTHROPIC_DEFAULT_SONNET_MODEL", "haiku":"ANTHROPIC_DEFAULT_HAIKU_MODEL"]
    static let keys: Set<String> = Set(aliases.values).union(["ANTHROPIC_BASE_URL", "ANTHROPIC_API_KEY",
        "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_MODEL", "CLAUDE_CODE_SUBAGENT_MODEL", "CLAUDE_CODE_AUTO_MODE_SERVER"])
    private static func settings(_ path:URL) -> [String:Any] {
        let fm = FileManager.default
        let file = path.resolvingSymlinksInPath()
        guard let attr = try? fm.attributesOfItem(atPath:file.path), attr[.type] as? FileAttributeType == .typeRegular,
              let bytes = attr[.size] as? Int, bytes <= 2_000_000,
              let data = try? Data(contentsOf:file),
              let json = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return [:] }
        return json
    }
    static func environment(_ inherited:[String:String] = ProcessInfo.processInfo.environment,
                            home:URL = FileManager.default.homeDirectoryForCurrentUser) -> [String:String] {
        let config = inherited["CLAUDE_CONFIG_DIR"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath:$0) : nil }
        let root = config ?? home.appendingPathComponent(".claude")
        let file = root.appendingPathComponent("settings.json")
        var result = [String:String]()
        if let config {result["CLAUDE_CONFIG_DIR"]=config.path}
        let settings = Self.settings(file)
        var local = (settings["env"] as? [String:Any] ?? [:]).compactMapValues{$0 as? String}
        if local["ANTHROPIC_MODEL"] == nil {local["ANTHROPIC_MODEL"]=settings["model"] as? String}
        let credentials = ["ANTHROPIC_AUTH_TOKEN","ANTHROPIC_API_KEY"]
        let own = credentials.contains{local[$0]?.isEmpty==false} || local["ANTHROPIC_BASE_URL"] != nil
        let scope = own ? local : inherited
        if let raw=scope["ANTHROPIC_BASE_URL"] {
            guard let url=URLComponents(string:raw),let host=url.host,!host.isEmpty,url.user==nil,url.password==nil,
                  url.query==nil,url.fragment==nil,url.url != nil,
                  url.scheme=="https" || (url.scheme=="http" && ["localhost","127.0.0.1","::1","[::1]"].contains(host)) else{return result}
        }
        for key in keys {
            var value=scope[key]
            if !own && key.contains("MODEL") {value=value ?? local[key]}
            guard let value,!value.isEmpty,!value.contains("\0"),value.utf8.count < 32768 else{continue}
            result[key]=value
        }
        return result
    }
    // Read only the user and managed layers. Never use a project's settings or run login helpers to open a menu.
    static func models(_ inherited:[String:String] = ProcessInfo.processInfo.environment,
                       home:URL = FileManager.default.homeDirectoryForCurrentUser,
                       managed:URL = URL(fileURLWithPath:"/Library/Application Support/ClaudeCode/managed-settings.json")) -> [WorkModel] {
        let env = environment(inherited,home:home)
        let root = env["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath:$0) } ?? home.appendingPathComponent(".claude")
        let user = settings(root.appendingPathComponent("settings.json"))
        let policy = settings(managed)
        let picker = (policy["modelPicker"] ?? user["modelPicker"]) as? [String:Any] ?? [:]
        let ids = (["ANTHROPIC_MODEL"] + aliases.values.sorted()).compactMap { env[$0] }
        let mapping = aliases.compactMapValues { env[$0] }
        return WorkModel.claudeModels(picker:picker, ids:ids, aliases:mapping)
    }
    static func model() -> String? {
        guard let model=environment()["ANTHROPIC_MODEL"],WorkOptions.valid(model) else{return nil}
        return model
    }
    static func mapped(_ name:String) -> String {
        let e=environment()
        guard let key=aliases[name], let value=e[key], WorkOptions.valid(value) else{return name}
        return value
    }
    static var apiConfigured:Bool {
        let env=environment()
        return env["ANTHROPIC_API_KEY"] != nil || env["ANTHROPIC_AUTH_TOKEN"] != nil && env["ANTHROPIC_BASE_URL"] != nil
    }
}
