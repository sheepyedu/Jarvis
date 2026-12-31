import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

extension ConnectorInfo {
    // Fixed by the host. Manifest data cannot opt out.
    var thirdParty: Bool {id.hasPrefix("local-") || local != nil || id=="wechat" || ExtraSource.info(id)?.thirdParty == true}
}
struct ThirdPartyMark:View {
    @EnvironmentObject private var app:JarvisStore
    var body:some View {
        Text(app.t("第三方","Third party")).deskFont(.caption2.weight(.medium)).foregroundStyle(.orange)
            .padding(.vertical,3).padding(.horizontal,7).background(.orange.opacity(0.12),in:Capsule()).fixedSize()
    }
}
struct SourceWarning: View {
    @EnvironmentObject private var app:JarvisStore
    var body: some View {
        Label(app.t("来自第三方的连接器。请仔细甄别来源和权限，避免泄露个人信息。",
             "Third-party connector. Verify the publisher and permissions to protect your privacy."),deskIcon:"exclamationmark.shield")
            .deskFont(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            .padding(12).frame(maxWidth:.infinity,alignment:.leading).background(.orange.opacity(0.07),in:.rect(cornerRadius:12))
    }
}

struct ExchangePackage:Codable,Identifiable {
    let id,name,scope,sha256:String
    var signature:String? = nil
    static let base=URL(string:"https://syhy.work/jarvis-connectors/")!
    var builtin:ExtraSource? { ExtraSource.downloads.first{$0.id==id} }
    var valid:Bool {
        (builtin != nil || id.range(of:#"^community-[0-9a-f]{24}\z"#,options:.regularExpression) != nil)
        && sha256.count==64 && name.count<=60 && scope.count<=90
    }
    var installedID:String {builtin?.id ?? "local-hub-"+id}
    static func shareURL(for id:String) -> URL? {
        guard id != "wechat" else { return nil }
        let key = String(id.hasPrefix("local-hub-") ? id.dropFirst("local-hub-".count) : id[...])
        guard ExtraSource.downloads.contains(where:{$0.id == key}) ||
              key.range(of:#"^community-[0-9a-f]{24}\z"#, options:.regularExpression) != nil else{return nil}
        return base.appendingPathComponent("packages/"+key+".zip")
    }
    static let retryKey="jarvis.connectors.publicRetry.v1"
    static var retryDefault:Bool {
        UserDefaults.standard.object(forKey:ReleaseFeed.directRetryPreference) as? Bool ?? true
    }
    static func request(_ path:String,post:Data?=nil,directSubmission:Bool=false) async throws->Data {
        let publicFile = path=="index.json" || path.range(of:#"^packages/[a-z0-9-]{1,40}\.json\z"#,options:.regularExpression) != nil
        guard post == nil ? publicFile : path=="share" else {throw URLError(.badURL)}
        let retry = publicFile && (UserDefaults.standard.object(forKey:retryKey) as? Bool ?? retryDefault)
        do {
            return try await transfer(path, post:post, direct:post != nil && directSubmission, timeout:retry ? 5:20)
        } catch let error as URLError where error.code == .timedOut && retry {
            try Task.checkCancellation()
            return try await transfer(path,post:nil,direct:true,timeout:20)
        }
    }
    private static func transfer(_ path:String,post:Data?,direct:Bool,timeout:TimeInterval) async throws->Data {
        var req=URLRequest(url:base.appendingPathComponent(path),cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:timeout)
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
    static func trusted(_ data:Data, for source:ExtraSource, signature:String?) -> Bool {
        guard source.thirdParty, data.count <= 262144,
              let package = try? LocalConnector.package(data),
              package.id == "hub-" + source.id, package.records == nil else { return false }
        return sourceDigests[source.id] == digest(data) || verify(data, signature:signature)
    }
    static func sidecar(for file:URL, data:Data) -> String? {
        guard file.lastPathComponent == "connector.json",
              let bytes = try? LocalConnector.read(file.deletingLastPathComponent().appendingPathComponent("connector.sig"), max:1024),
              let signature = String(data:bytes,encoding:.utf8),
              verify(data,signature:signature) else { return nil }
        return signature
    }
    static func install(_ data:Data,source:ExtraSource,root:URL,signature:String?=nil)throws {
        guard trusted(data,for:source,signature:signature) else { throw LocalConnector.Problem.mismatch }
        let folder=source.location(root)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard try folder.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else {throw LocalConnector.Problem.invalid}
        try data.write(to:source.file(root,"definition.json"),options:.atomic)
        if let signature,verify(data,signature:signature) {
            try Data(signature.trimmingCharacters(in:.whitespacesAndNewlines).utf8).write(to:source.file(root,"definition.sig"),options:.atomic)
        }
    }
    @MainActor func download(_ hub:ConnectorHub) async throws->ConnectorInfo {
        guard valid else{throw LocalConnector.Problem.invalid}
        let data=try await Self.request("packages/"+id+".json")
        guard Self.digest(data)==sha256 else{throw LocalConnector.Problem.mismatch}
        if let builtin {
            try Self.install(data,source:builtin,root:hub.root,signature:signature)
            await hub.refreshAndWait()
            return builtin.item(hub.root)
        }
        #if JARVIS_SANDBOX
        let file=SandboxRuntime.scratchDirectory.appendingPathComponent(UUID().uuidString+".json")
        #else
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".json")
        #endif
        defer{try? FileManager.default.removeItem(at:file)}
        try data.write(to:file,options:.withoutOverwriting)
        guard case .local(let row)=try LocalConnector.parse(file),row.id==installedID,row.sourcePath==nil else{throw LocalConnector.Problem.invalid}
        try hub.updateLocal(row,adding:true)
        return row.info
    }
}
private final class NoExchangeRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {completionHandler(nil)}
}

struct ConnectorExchange:View {
    @EnvironmentObject private var app:JarvisStore
    @ObservedObject private var hub=ConnectorHub.shared
    @AppStorage(ExchangePackage.retryKey) private var retry=ExchangePackage.retryDefault
    @State private var items:[ExchangePackage]=[]
    @State private var waiting=false
    @State private var issue=false
    @State private var approval:ExchangePackage?
    @State private var share:ConnectorInfo?
    let open:(ConnectorInfo)->Void
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            Text(app.t("已连接","Connected")).deskFont(.headline)
            if !hub.items.contains(where:\.connected) {
                Text(app.t("还没有已连接的来源。可以从下方下载，也可以导入本机文件。","No connected sources. Download below or import a local file."))
                    .deskFont(.callout).foregroundStyle(.secondary)
            }
            ForEach(hub.items.filter(\.connected)) { item in
                HStack {
                    ConnectorLogo(id:item.id,size:24)
                    Button(item.title(app.english)){open(item)}.buttonStyle(.plain)
                    if item.thirdParty { ThirdPartyMark() }
                    Spacer()
                    Button(app.t("分享","Share"),deskIcon:"square.and.arrow.up"){share=item}
                }.padding(.horizontal,12).frame(height:44)
                .deskCard(12, lightFill: .quaternary.opacity(0.35), lightBorder: Color.clear)
            }
            HStack {
                Text(app.t("其他连接器","Other connectors")).deskFont(.headline)
                Spacer()
                Link(app.t("浏览网站","Open website"),destination:ExchangePackage.base)
                Button(app.t("刷新","Refresh"),deskIcon:"arrow.clockwise"){Task{await refresh()}}.disabled(waiting)
            }.padding(.top,8)
            SourceWarning()
            Toggle(app.t("公开目录或下载超时时，允许直连网站重试一次","Allow one direct retry if public catalog or download requests time out"),isOn:$retry).deskFont(.caption)
            if waiting {ProgressView().controlSize(.small)}
            if issue {Text(app.t("目录或下载不可用，请检查网络或版本后重试。","Unable to load or verify. Check your connection or app version.")).foregroundStyle(.orange)}
            ForEach(items) { entry in
                HStack(spacing:12) {
                    ConnectorLogo(id:entry.id,size:34)
                    VStack(alignment:.leading,spacing:4) {
                        HStack {Text(verbatim:entry.builtin.map{app.english ? $0.en:$0.zh} ?? entry.name).fontWeight(.medium);ThirdPartyMark()}
                        Text(verbatim:entry.builtin.map{app.english ? $0.english:$0.scope} ?? entry.scope).deskFont(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Link(app.t("完整包","Full kit"),destination:ExchangePackage.base.appendingPathComponent("packages/"+entry.id+".zip"))
                    if let saved=hub.items.first(where:{$0.id==entry.installedID}) {
                        Button(app.t("打开","Open")){open(saved)}
                    } else {Button(app.t("下载","Download")){approval=entry}.disabled(waiting)}
                }.padding(14)
                .deskCard(15, lightFill: .quaternary.opacity(0.4), lightBorder: Color.clear)
            }
        }.deskSheet(item:$share){item in ShareDefinition(item:item)}
        .deskAlert(app.t("下载第三方连接器？","Download third-party connector?"),isPresented:Binding(get:{approval != nil},set:{if !$0{approval=nil}}),presenting:approval){entry in
            DeskAlertButton(app.t("取消","Cancel"),role:.cancel){}
            DeskAlertButton(app.t("下载并导入","Download and import")){
                Task {
                    waiting=true;issue=false;defer{waiting=false}
                    do {let result=try await entry.download(hub);open(result)}catch{issue=true}
                }
            }
        }message:{entry in Text(entry.name+" · "+entry.scope+"\n"+app.t("先核对指南。下载不会授予数据访问权限。","Review the guide. Downloading grants no data access."))}
        .task{await refresh()}
    }
    func refresh() async {
        guard !waiting else{return}
        waiting=true;defer{waiting=false}
        do {
            let data=try await ExchangePackage.request("index.json")
            let result=try JSONDecoder().decode([ExchangePackage].self,from:data)
            guard result.allSatisfy(\.valid),Set(result.map(\.id)).count==result.count else{throw LocalConnector.Problem.invalid}
            items=result;issue=false
        }catch{issue=true}
    }
}

struct ShareDefinition:View {
    @EnvironmentObject private var app:JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    let item:ConnectorInfo
    @State private var name=""
    @State private var scope=""
    @State private var guide=""
    @State private var consent=false
    @State private var status=""
    @State private var sending=false
    @State private var direct=false
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {Text(app.t("分享连接器","Share connector")).deskFont(.title2.bold());ThirdPartyMark();Spacer()
                DeskPanelClose(app.t("关闭", "Close"), shortcut: nil) { dismiss() }
            }
            if let url=ExchangePackage.shareURL(for:item.id) {
                ShareLink(item:url) {
                    Label(app.t("分享目录中的完整包","Share the kit from the directory"),deskIcon:"link")
                }
                Divider()
            }
            Text(app.t("只发布可复用的 JSON 快照模板。请填写首次接入步骤。以下三项文字会提交至 syhy.work 审核，不会上传绑定、凭证或同步记录。",
                "Publish a JSON snapshot template. Only the three public fields below go to syhy.work for review. Bindings, credentials and records stay local.")).deskFont(.callout)
            TextField(app.t("名称","Name"),text:$name)
            TextField(app.t("读取范围","Scope"),text:$scope)
            if let local=item.local {
                Button(app.t("填入原接入说明，提交前请检查隐私","Use original instructions and check privacy before sharing")) {
                    guide=local.guide
                    consent=false
                }
            }
            TextEditor(text:$guide).deskNativeScrollBar().frame(height:140).deskEditorField()
            .onChange(of:[name,scope,guide]) { _,_ in consent=false }
            Toggle(app.t("本次直连 syhy.work 提交，跳过系统代理","Submit directly to syhy.work without the system proxy this time"),isOn:$direct).disabled(sending)
            Toggle(app.t("确认可以公开以上内容，已去除私密信息。","I removed private details and authorize publication."),isOn:$consent)
            HStack{Text(status).deskFont(.caption);Spacer()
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
                }.buttonStyle(.deskPrimary).disabled(!consent || sending || name.isEmpty || scope.isEmpty || guide.isEmpty || guide.count>4000)
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }.textFieldStyle(.desk).padding(DeskSurfaceStyle.titledInsets()).frame(width:530).onAppear{
            name=String((item.title(app.english)+(item.local == nil ? app.t(" · 快照"," · Snapshot"):"")).prefix(50))
            scope=item.scope(app.english)
            guide=app.t("在来源应用中将获授权的内容导出为 JSON。文件顶层使用 records 数组，每条记录包含 title 和 summary 两项文字。在 MemoraX Work 的详情页选择该文件并同步。","Export authorized data as a JSON records array with title and summary strings. Select the file in MemoraX Work and sync.")
        }
    }
}
