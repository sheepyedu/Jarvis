import CryptoKit
import Foundation

/// Store a receipt and the guides only. An external snapshot is opened explicitly,
/// never when displaying the catalog or generating a digest.
struct LocalConnector: Codable, Identifiable, Sendable {
    struct Entry: Codable, Sendable {
        let title: String
        let summary: String
    }
    struct Package: Decodable {
        let format, id, name, scope, guide, agent: String
        let records: [Entry]?
    }

    let id, name, scope, guide, agent: String
    var sourcePath: String?
    var synced: Date?
    var count: Int?
    var failed = false

    var info: ConnectorInfo {
        var item = ConnectorInfo(id, name, name, scope, scope)
        item.local = self
        item.connected = sourcePath != nil && synced != nil
        item.lastSync = synced
        item.issue = failed
        return item
    }

    enum Problem: Error {
        case invalid, size, duplicate, sensitive, missing, mismatch, incompatiblePackage
        func message(_ en: Bool) -> String {
            switch self {
            case .incompatiblePackage:
                return en
                    ? "Choose the original connector ZIP for this version. Source archives, repacked files and data exports are unsupported."
                    : "请选择本版配套的原始连接器 ZIP 文件。不支持源码包、重新打包的文件和数据导出文件。"
            case .invalid:
                return en
                    ? "Use a Markdown guide or an Oddot v1 JSON file. See the template for the required fields."
                    : "请选择 Markdown 指南或符合模板的奇异点 v1 JSON 文件。"
            case .size:
                return en
                    ? "Keep guides under 128 KB and snapshots under 2 MB (up to 500 entries)."
                    : "指南限 128 KB，快照限 2 MB，最多 500 条记录。"
            case .duplicate:
                return en
                    ? "This name or ID is already in use. Open the existing connector to refresh it."
                    : "同名或同 ID 的连接器已存在。请打开已有连接器进行同步。"
            case .sensitive:
                return en ? "Remove credentials from the guide before importing." : "指南中疑似含有凭据，请先移除。"
            case .missing:
                return en
                    ? "Could not read this local file. Check its location and permissions." : "无法读取本机文件，请检查位置和访问权限。"
            case .mismatch:
                return en
                    ? "Choose the matching package or a snapshot with only a records array."
                    : "请选择同一连接器的文件，或只包含 records 数组的快照。"
            }
        }
    }

    enum Candidate {
        case wechat(WeChatPackage)
        case local(LocalConnector)
    }

    static func read(_ url: URL, max: Int) throws -> Data {
        guard url.isFileURL,
            let props = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            props.isRegularFile == true, props.isSymbolicLink != true
        else { throw Problem.missing }
        guard let size = props.fileSize, size <= max else { throw Problem.size }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: max + 1), !bytes.isEmpty else { throw Problem.invalid }
        guard bytes.count <= max else { throw Problem.size }
        return bytes
    }

    private static func validate(_ entries: [Entry]) throws {
        guard entries.count <= 500 else { throw Problem.size }
        for row in entries {
            guard !row.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                row.title.count <= 200, row.summary.count <= 4000
            else { throw Problem.invalid }
        }
    }

    enum PackageUse {
        case localImport, boundSnapshot, catalog
    }

    static let currentFormat = "oddot.connector.v1"
    static let previousFormat = ProfileMigration.previousName.lowercased() + ".connector.v1"

    static func package(_ data: Data, use: PackageUse = .localImport) throws -> Package {
        let accepted: Set<String> = ["format", "id", "name", "scope", "guide", "agent", "records"]
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            Set(obj.keys).isSubset(of: accepted),
            let pack = try? JSONDecoder().decode(Package.self, from: data),
            pack.id.range(of: #"^[a-z][a-z0-9-]{1,39}\z"#, options: .regularExpression) != nil
        else { throw Problem.invalid }
        switch use {
        case .localImport:
            guard pack.format == currentFormat else { throw Problem.invalid }
        case .boundSnapshot:
            guard pack.format == currentFormat || (pack.format == previousFormat && pack.records != nil)
            else { throw Problem.invalid }
        case .catalog:
            // ExchangePackage checks the selected origin, digest and publisher on the original bytes.
            guard obj["records"] == nil, pack.format == currentFormat || pack.format == previousFormat
            else { throw Problem.invalid }
        }
        if let entries = pack.records { try validate(entries) }
        return pack
    }

    static func parse(_ url: URL, now: Date = Date()) throws -> Candidate {
        var item: Self
        switch url.pathExtension.lowercased() {
        case "zip": return .wechat(try WeChatPackage(url))
        case "md", "markdown":
            guard let text = String(data: try read(url, max: 131072), encoding: .utf8), !text.contains("\0"),
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw Problem.invalid }
            let heading = text.components(separatedBy: .newlines).first { $0.hasPrefix("# ") }
            let title =
                heading.map { String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
                ?? url.deletingPathExtension().lastPathComponent
            let key = SHA256.hash(data: Data(title.lowercased().utf8)).prefix(10).map { String(format: "%02x", $0) }
                .joined()
            item = Self(id: "local-doc-" + key, name: title, scope: "Markdown", guide: text, agent: text)
        case "json":
            let data = try read(url, max: 2_097_152)
            let pack = try package(data)
            item = Self(
                id: "local-" + pack.id, name: pack.name, scope: pack.scope, guide: pack.guide, agent: pack.agent)
            if let rows = pack.records {
                item.sourcePath = url.path
                item.count = rows.count
                item.synced = now
            }
        default: throw Problem.invalid
        }
        return .local(try checked(item))
    }

    static func checked(_ item: Self) throws -> Self {
        for field in [item.name, item.scope, item.guide, item.agent] {
            guard !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !field.contains("\0") else {
                throw Problem.invalid
            }
            if field.range(
                of:
                    #"(?i)-----BEGIN .*PRIVATE KEY|\b(?:gh[pousr]_|sk-|ntn_|ya29\.)[a-z0-9_\-]{12,}|(?:password|token|api[_-]?key)\s*[:=]\s*["']?[A-Za-z0-9_\-]{10,}"#,
                options: .regularExpression) != nil
            {
                throw Problem.sensitive
            }
        }
        guard item.name.count <= 60, item.scope.count <= 90,
            [item.name, item.scope].allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil })
        else { throw Problem.invalid }
        guard item.guide.utf8.count <= 131072, item.agent.utf8.count <= 131072 else { throw Problem.size }
        return item
    }

    func records(at url: URL) throws -> [Entry] {
        struct Snapshot: Decodable { let records: [Entry] }
        let bytes = try Self.read(url, max: 2_097_152)
        if let dict = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any], Set(dict.keys) == ["records"],
            let rows = try? JSONDecoder().decode(Snapshot.self, from: bytes).records
        {
            try Self.validate(rows)
            return rows
        }
        // Old data files remain readable through an existing receipt only.
        let pkg = try Self.package(bytes, use: sourcePath == url.path ? .boundSnapshot : .localImport)
        guard "local-" + pkg.id == id, pkg.name == name, let rows = pkg.records else { throw Problem.mismatch }
        return rows
    }

    private static func folder(_ root: URL) -> URL {
        root.appendingPathComponent("desktop/imports", isDirectory: true)
    }
    private static func valid(_ id: String) -> Bool {
        id.range(of: #"^local-[a-z][a-z0-9-]{1,39}\z"#, options: .regularExpression) != nil
    }
    static func list(root: URL) -> [Self] {
        let urls =
            (try? FileManager.default.contentsOfDirectory(
                at: folder(root), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return urls.sorted { $0.path < $1.path }.compactMap { path in
            guard path.pathExtension == "json", let data = try? read(path, max: 2_097_152),
                let row = try? JSONDecoder().decode(Self.self, from: data),
                valid(row.id), row.id + ".json" == path.lastPathComponent
            else { return nil }
            return row
        }
    }
    func save(root: URL, adding: Bool) throws {
        guard Self.valid(id) else { throw Problem.invalid }
        let dir = Self.folder(root)
        let path = dir.appendingPathComponent(id + ".json")
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if adding {
            let catalog =
                ConnectorInfo.catalog + [ConnectorInfo.syncSettings, ConnectorInfo.wechat]
                + Self.list(root: root).map(\.info)
            guard !fm.fileExists(atPath: path.path),
                !catalog.contains(where: { other in
                    other.id == id
                        || [other.zh, other.en].contains {
                            $0.localizedCaseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces))
                                == .orderedSame
                        }
                })
            else { throw Problem.duplicate }
        }
        let bytes = try JSONEncoder().encode(self)
        guard bytes.count <= 2_097_152 else { throw Problem.size }
        try bytes.write(to: path, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }
    func forget(root: URL) throws {
        guard Self.valid(id) else { throw Problem.invalid }
        try FileManager.default.removeItem(at: Self.folder(root).appendingPathComponent(id + ".json"))
    }
}

/// The archive is matched byte-for-byte before reading fixed UTF-8 slices. Never extract
/// paths, run commands, or trust an imported manifest to choose an executable.
struct WeChatPackage: Sendable {
    private let data: Data
    let digest:String
    private static func guideRanges(for digest: String) -> [String: Range<Int>]? {
        switch digest {
        case WeChatPackageIndex.sha256: return WeChatPackageIndex.guides
        case GuidePack62658610Index.sha256: return GuidePack62658610Index.guides
        case Released994WeChatPackageIndex.sha256: return Released994WeChatPackageIndex.guides
        case PreviousWeChatPackageIndex.sha256: return PreviousWeChatPackageIndex.guides
        default: return nil
        }
    }
    static func approved(_ value:String?)->Bool {
        guard let value else { return false }
        return guideRanges(for: value) != nil
    }
    static func path(_ root: URL) -> URL {
        root.appendingPathComponent("desktop/packages/Oddot-WeChat.zip")
    }
    init(_ url: URL) throws {
        guard let bytes = try? LocalConnector.read(url, max: 262144) else {throw LocalConnector.Problem.incompatiblePackage}
        digest=SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
        guard Self.approved(digest)
        else { throw LocalConnector.Problem.incompatiblePackage }
        data = bytes
    }
    func guide(_ name: String) -> String? {
        guard let range = Self.guideRanges(for: digest)?[name], range.upperBound <= data.count else { return nil }
        return String(data: data[range], encoding: .utf8)
    }
    func install(root: URL) throws {
        let file = Self.path(root)
        let fm = FileManager.default
        let folder = file.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try folder.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw LocalConnector.Problem.invalid
        }
        try data.write(to: file, options: .atomic)
    }
}
