import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

extension ConnectorInfo {
    // Fixed by the host. Manifest data cannot opt out.
    var thirdParty: Bool {id.hasPrefix("local-") || local != nil || id=="wechat" || ExtraSource.info(id)?.thirdParty == true}
}
struct ThirdPartyMark:View {
    @EnvironmentObject private var app:OddotStore
    var body:some View {
        Text(app.t("第三方","Third party")).font(.caption2.weight(.medium)).foregroundStyle(Aizuri.warning)
            .padding(.vertical,3).padding(.horizontal,7).background(Aizuri.warning.opacity(0.09),in:.rect(cornerRadius:4)).fixedSize()
    }
}
struct SourceWarning: View {
    @EnvironmentObject private var app:OddotStore
    var body: some View {
        Label(app.t("来自第三方的连接器。请仔细甄别来源和权限，避免泄露个人信息。",
             "Third-party connector. Verify the publisher and permissions to protect your privacy."),systemImage:"exclamationmark.shield")
            .font(.callout).foregroundStyle(Aizuri.warning).fixedSize(horizontal:false,vertical:true)
            .padding(12).frame(maxWidth:.infinity,alignment:.leading).printSurface(Aizuri.field, radius: 8, edge: Aizuri.warning.opacity(0.52))
    }
}

/// Catalogs supply data only. Switching catalogs never moves a user's bindings or credentials.
enum ConnectorMarket: String, CaseIterable, Sendable {
    case oddot, legacy
    static let preference = "oddot.connectors.market.v1"

    var base: URL {
        let name = self == .oddot ? "oddot" : ProfileMigration.previousName.lowercased()
        return URL(string: "https://syhy.work/\(name)-connectors/")!
    }

    var format: String { self == .oddot ? LocalConnector.currentFormat : LocalConnector.previousFormat }

    func endpoint(_ path: String, submitting: Bool) throws -> URL {
        if submitting {
            guard self == .oddot, path == "share" else { throw URLError(.badURL) }
        } else {
            guard path == "index.json" || path.range(of: #"^packages/[a-z0-9-]{1,40}\.json\z"#, options: .regularExpression) != nil
            else { throw URLError(.badURL) }
        }
        return base.appendingPathComponent(path)
    }
}

struct ExchangePackage: Codable, Identifiable, Sendable {
    let id,name,scope,sha256:String
    var signature:String? = nil
    var hasKit: Bool? = nil
    var builtin:ExtraSource? { ExtraSource.downloads.first{$0.id==id} }
    var valid:Bool {
        (builtin != nil || id.range(of:#"^community-[0-9a-f]{24}\z"#,options:.regularExpression) != nil)
        && sha256.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil
        && (1...60).contains(name.count) && (1...90).contains(scope.count)
        && [name,scope].allSatisfy { $0.rangeOfCharacter(from: .controlCharacters) == nil }
    }
    var installedID:String {builtin?.id ?? "local-hub-"+id}
    static func shareURL(for id:String, market: ConnectorMarket = .oddot) -> URL? {
        guard id != "wechat" else { return nil }
        let key = String(id.hasPrefix("local-hub-") ? id.dropFirst("local-hub-".count) : id[...])
        guard ExtraSource.downloads.contains(where:{$0.id == key}) ||
              key.range(of:#"^community-[0-9a-f]{24}\z"#, options:.regularExpression) != nil else{return nil}
        return market.base.appendingPathComponent("packages/"+key+".zip")
    }
    func kitURL(in market: ConnectorMarket) -> URL? {
        guard hasKit == true else { return nil }
        return Self.shareURL(for: installedID, market: market)
    }
    static func index(_ data: Data) throws -> [Self] {
        let entries = try JSONDecoder().decode([Self].self, from: data)
        guard entries.allSatisfy(\.valid), Set(entries.map(\.id)).count == entries.count
        else { throw LocalConnector.Problem.invalid }
        return entries
    }
    static let retryKey="oddot.connectors.publicRetry.v1"
    static var retryDefault:Bool {
        UserDefaults.standard.object(forKey:ReleaseFeed.directRetryPreference) as? Bool ?? true
    }
    static func request(_ path:String, market: ConnectorMarket = .oddot, post:Data?=nil,directSubmission:Bool=false) async throws->Data {
        let url = try market.endpoint(path, submitting: post != nil)
        let retry = post == nil && (UserDefaults.standard.object(forKey:retryKey) as? Bool ?? retryDefault)
        do {
            return try await transfer(url, post:post, direct:post != nil && directSubmission, timeout:retry ? 5:20)
        } catch let error as URLError where error.code == .timedOut && retry {
            try Task.checkCancellation()
            return try await transfer(url,post:nil,direct:true,timeout:20)
        }
    }
    private static func transfer(_ url:URL,post:Data?,direct:Bool,timeout:TimeInterval) async throws->Data {
        var req=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:timeout)
        if let post {
            req.httpMethod="POST"
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
            req.httpBody=post
        }
        let config=URLSessionConfiguration.ephemeral
        config.httpCookieStorage=nil
        config.urlCredentialStorage=nil
        if direct {config.connectionProxyDictionary=[:]}
        let session=URLSession(configuration:config,delegate:NoExchangeRedirect(),delegateQueue:nil)
        defer {session.finishTasksAndInvalidate()}
        let (bytes,response)=try await session.bytes(for:req)
        guard let http=response as? HTTPURLResponse,(200...299).contains(http.statusCode),http.url==req.url else{throw URLError(.badServerResponse)}
        var data=Data()
        for try await byte in bytes {
            guard data.count < 1024*1024 else{throw URLError(.dataLengthExceedsMaximum)}
            data.append(byte)
        }
        return data
    }
    static func digest(_ data:Data)->String { SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined() }
    static func verify(_ data:Data,signature:String?)->Bool {
        guard let signature,let sig=Data(base64Encoded:signature.trimmingCharacters(in:.whitespacesAndNewlines)),
              let rawKey=Data(base64Encoded:sourceSigningPublicKey),
              let pub=try? Curve25519.Signing.PublicKey(rawRepresentation:rawKey) else{return false}
        return pub.isValidSignature(sig,for:data)
    }
    // A signature authenticates the bytes. Bind them to the selected reader as well.
    static func trusted(_ data:Data, for source:ExtraSource, signature:String?, market: ConnectorMarket = .oddot) -> Bool {
        guard source.thirdParty, data.count <= 262144,
              let package = try? LocalConnector.package(data, use: .catalog),
              package.id == "hub-" + source.id,
              package.format == market.format else { return false }
        // Only current definitions have client-side pins. A legacy definition always
        // needs a valid publisher signature, including when reopened from disk.
        if market == .oddot, sourceDigests[source.id] == digest(data) { return true }
        return verify(data, signature:signature)
    }
    static func sidecar(for file:URL, data:Data) -> String? {
        guard file.lastPathComponent == "connector.json",
              let bytes = try? LocalConnector.read(file.deletingLastPathComponent().appendingPathComponent("connector.sig"), max:1024),
              let signature = String(data:bytes,encoding:.utf8),
              verify(data,signature:signature) else { return nil }
        return signature
    }
    static func install(_ data:Data,source:ExtraSource,root:URL,signature:String?=nil, market: ConnectorMarket = .oddot)throws {
        guard trusted(data,for:source,signature:signature,market:market) else { throw LocalConnector.Problem.mismatch }
        let folder=source.location(root)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard try folder.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else {throw LocalConnector.Problem.invalid}
        // Keep the signed bytes untouched. Publish the definition only after the
        // signature is durable, so a failed first install cannot appear connected.
        if let signature, verify(data,signature:signature) {
            let bytes = Data(signature.trimmingCharacters(in:.whitespacesAndNewlines).utf8)
            try bytes.write(to:source.file(root,"definition.sig"),options:.atomic)
        }
        try data.write(to:source.file(root,"definition.json"),options:.atomic)
    }
    @MainActor func download(_ hub:ConnectorHub, from market: ConnectorMarket = .oddot) async throws->ConnectorInfo {
        guard valid else{throw LocalConnector.Problem.invalid}
        let data = try await Self.request("packages/"+id+".json", market: market)
        try Task.checkCancellation()
        return try await importDefinition(data, into: hub, from: market)
    }

    @MainActor func importDefinition(_ data: Data, into hub: ConnectorHub, from market: ConnectorMarket) async throws -> ConnectorInfo {
        guard valid, Self.digest(data) == sha256 else { throw LocalConnector.Problem.mismatch }
        if let builtin {
            try Self.install(data,source:builtin,root:hub.root,signature:signature,market:market)
            await hub.refreshAndWait()
            return builtin.item(hub.root)
        }
        // Community submissions can only install a local, data-free guide.
        let pack = try LocalConnector.package(data, use: .catalog)
        guard pack.format == market.format, "local-" + pack.id == installedID,
              pack.name == name, pack.scope == scope else { throw LocalConnector.Problem.mismatch }
        let row = try LocalConnector.checked(.init(id:installedID, name:pack.name, scope:pack.scope, guide:pack.guide, agent:pack.agent))
        try hub.updateLocal(row,adding:true)
        return row.info
    }
}
private final class NoExchangeRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {completionHandler(nil)}
}

struct ConnectorExchange:View {
    @AppStorage(ConnectorMarket.preference) private var market: ConnectorMarket = .oddot
    let open: (ConnectorInfo) -> Void

    var body: some View {
        // Each market owns its requests, confirmations and rows. An older response
        // cannot replace the newly selected index, even after switching back.
        MarketContent(market: market, select: { market = $0 }, open: open).id(market)
    }
}

private struct MarketContent: View {
    let market: ConnectorMarket
    let select: (ConnectorMarket) -> Void
    @EnvironmentObject private var app:OddotStore
    @ObservedObject private var hub=ConnectorHub.shared
    @AppStorage(ExchangePackage.retryKey) private var retry=ExchangePackage.retryDefault
    @State private var items:[ExchangePackage]=[]
    @State private var waiting=false
    @State private var downloading=false
    @State private var issue: Issue?
    @State private var approval:ExchangePackage?
    @State private var share:ConnectorInfo?
    let open:(ConnectorInfo)->Void
    private enum Issue { case catalog, download }

    private func title(_ entry: ExchangePackage) -> String {
        entry.builtin.map { app.english ? $0.en : $0.zh } ?? entry.name
    }

    private func scope(_ entry: ExchangePackage) -> String {
        entry.builtin.map { app.english ? $0.english : $0.scope } ?? entry.scope
    }

    var body:some View {
        VStack(alignment:.leading,spacing:12){
            HStack {
                Picker(app.t("连接器市场","Connector catalog"), selection: Binding(get: { market }, set: select)) {
                    Text(app.t("奇异点市场","Oddot")).tag(ConnectorMarket.oddot)
                    Text(app.t("旧版市场","Legacy")).tag(ConnectorMarket.legacy)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 212)
                    .accessibilityIdentifier("connectors.market").disabled(downloading)
                Spacer()
                Link(app.t("浏览网站","Open website"),destination:market.base)
                Button(app.t("刷新","Refresh"),systemImage:"arrow.clockwise"){Task{await refresh()}}
                    .disabled(waiting || downloading)
            }
            if market == .legacy {
                Text(app.t("旧版市场仅供浏览和下载。切换市场会保留现有连接，提交模板请切回奇异点市场。",
                           "Browse and download from the legacy catalog. Existing connections stay in place. Switch to Oddot to submit templates."))
                    .font(.callout).foregroundStyle(Aizuri.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Text(app.t("已连接","Connected")).font(.headline)
            if !hub.items.contains(where:\.connected) {
                Text(app.t("还没有已连接的来源。可以从下方下载，也可以导入本机文件。","No connected sources. Download below or import a local file."))
                    .font(.callout).foregroundStyle(Aizuri.secondary)
            }
            ForEach(hub.items.filter(\.connected)) { item in
                HStack {
                    ConnectorLogo(id:item.id,size:24)
                    Button(item.title(app.english)){open(item)}.buttonStyle(.plain)
                    if item.thirdParty { ThirdPartyMark() }
                    Spacer()
                    if market == .oddot {
                        Button(app.t("分享","Share"),systemImage:"square.and.arrow.up"){share=item}
                    }
                }.padding(.horizontal,12).frame(height:44).printSurface(Aizuri.field, radius: 7)
            }
            Text(app.t("其他连接器","Other connectors")).font(.headline).padding(.top,8)
            SourceWarning()
            Toggle(app.t("公开目录或下载超时时，允许直连网站重试一次","Allow one direct retry if public catalog or download requests time out"),isOn:$retry).font(.caption)
            if waiting || downloading {ProgressView().controlSize(.small)}
            if issue == .catalog {
                HStack {
                    Text(app.t("当前市场暂时不可用。","This catalog is unavailable.")).foregroundStyle(Aizuri.warning)
                    Button(market == .oddot ? app.t("切换到旧版市场","Switch to Legacy") : app.t("切换到奇异点市场","Switch to Oddot")) {
                        select(market == .oddot ? .legacy : .oddot)
                    }
                }
            } else if issue == .download {
                Text(app.t("下载或校验失败，请刷新目录后重试。","Download or verification failed. Refresh the catalog and try again."))
                    .foregroundStyle(Aizuri.warning)
            }
            ForEach(items) { entry in
                HStack(spacing:12) {
                    ConnectorLogo(id:entry.id,size:34)
                    VStack(alignment:.leading,spacing:4) {
                        HStack {Text(verbatim:title(entry)).fontWeight(.medium);ThirdPartyMark()}
                        Text(verbatim:scope(entry)).font(.callout).foregroundStyle(Aizuri.secondary)
                    }
                    Spacer()
                    if let url = entry.kitURL(in: market) {
                        Link(app.t("完整包","Full kit"),destination:url)
                    }
                    if let saved=hub.items.first(where:{$0.id==entry.installedID}) {
                        Button(app.t("打开","Open")){open(saved)}
                    } else {Button(app.t("下载定义","Get definition")){approval=entry}.disabled(waiting || downloading)}
                }.padding(14).printSurface(Aizuri.field)
            }
        }.sheet(item:$share){item in
            ShareDefinition(item:item, hasKit:items.contains { $0.installedID == item.id && $0.hasKit == true })
        }
        .alert(app.t("下载第三方连接器？","Download third-party connector?"),isPresented:Binding(get:{approval != nil},set:{if !$0{approval=nil}}),presenting:approval){entry in
            Button(app.t("取消","Cancel"),role:.cancel){}
            Button(app.t("下载并导入","Download and import")){
                Task {
                    downloading=true;issue=nil;defer{downloading=false}
                    do {let result=try await entry.download(hub, from: market);open(result)}catch{issue = .download}
                }
            }
        }message:{entry in
            Text(title(entry)+" · "+scope(entry)+"\n"+app.t(
                "仅下载连接器定义和指南，不包含外部工具，也不会授予数据访问权限。",
                "This downloads the definition and guide only. External tools are separate. No data access is granted."))
        }
        .task{await refresh()}
    }
    func refresh() async {
        guard !waiting else{return}
        waiting=true;issue=nil;items=[];defer{waiting=false}
        do {
            let data = try await ExchangePackage.request("index.json", market: market)
            try Task.checkCancellation()
            items = try ExchangePackage.index(data)
        } catch {
            if !Task.isCancelled { issue = .catalog }
        }
    }
}

struct ShareDefinition:View {
    @EnvironmentObject private var app:OddotStore
    @Environment(\.dismiss) private var dismiss
    let item:ConnectorInfo
    let hasKit:Bool
    @State private var name=""
    @State private var scope=""
    @State private var guide=""
    @State private var consent=false
    @State private var status=""
    @State private var sending=false
    @State private var direct=false
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {Text(app.t("分享连接器","Share connector")).font(.title2.bold());ThirdPartyMark();Spacer()
                Button(app.t("关闭","Close")){dismiss()}}
            if hasKit, let url=ExchangePackage.shareURL(for:item.id) {
                ShareLink(item:url) {
                    Label(app.t("分享目录中的完整包","Share the kit from the directory"),systemImage:"link")
                }
                Divider()
            }
            Text(app.t("只发布可复用的 JSON 快照模板。请填写首次接入步骤。以下三项文字会提交至 syhy.work 审核，不会上传绑定、凭证或同步记录。",
                "Publish a JSON snapshot template. Only the three public fields below go to syhy.work for review. Bindings, credentials and records stay local.")).font(.callout)
            TextField(app.t("名称","Name"),text:$name).insetField()
            TextField(app.t("读取范围","Scope"),text:$scope).insetField()
            if let local=item.local {
                Button(app.t("填入原接入说明，提交前请检查隐私","Use original instructions and check privacy before sharing")) {
                    guide=local.guide
                    consent=false
                }
            }
            TextEditor(text:$guide).scrollContentBackground(.hidden).padding(6).frame(height:140)
                .printSurface(Aizuri.well, radius: Aizuri.smallRadius)
            .onChange(of:[name,scope,guide]) { _,_ in consent=false }
            Toggle(app.t("本次直连 syhy.work 提交，跳过系统代理","Submit directly to syhy.work without the system proxy this time"),isOn:$direct).disabled(sending)
            Toggle(app.t("确认可以公开以上内容，已去除私密信息。","I removed private details and authorize publication."),isOn:$consent)
            HStack{Text(status).font(.caption);Spacer()
                Button(app.t("提交审核","Submit for review")){
                    Task{
                        sending=true; defer{sending=false}
                        do {
                            let data=try JSONSerialization.data(withJSONObject:["name":name,"scope":scope,"guide":guide])
                            let reply=try await ExchangePackage.request("share",post:data,directSubmission:direct)
                            guard let ticket=(try JSONSerialization.jsonObject(with:reply) as? [String:String])?["ticket"] else{throw LocalConnector.Problem.invalid}
                            status=app.t("已提交 · ","Submitted · ")+ticket;consent=false;direct=false
                        }catch{status=app.t("未提交，请检查敏感信息、字数或网络。","Check for sensitive text, length or connection issues.")}
                    }
                }.buttonStyle(.borderedProminent).disabled(!consent || sending || name.isEmpty || scope.isEmpty || guide.isEmpty || guide.count>4000)
            }
        }.padding(24).frame(width:530).sheetTint(Aizuri.jade).onAppear{
            name=String((item.title(app.english)+(item.local == nil ? app.t(" · 快照"," · Snapshot"):"")).prefix(50))
            scope=item.scope(app.english)
            guide=app.t("在来源应用中将获授权的内容导出为 JSON。文件顶层使用 records 数组，每条记录包含 title 和 summary 两项文字。在奇异点的详情页选择该文件并同步。","Export authorized data as a JSON records array with title and summary strings. Select the file in Oddot and sync.")
        }
    }
}
