import SwiftUI
import AVKit
import ImageIO

enum ChatImageSource:AttributedStringKey {
    typealias Value=String
    static let name="local.jarvis.media.source"
}
enum ChatFileSource:AttributedStringKey {
    typealias Value=String
    static let name="local.jarvis.file.source"
}

private struct ProjectRoots:EnvironmentKey { static let defaultValue=[URL]() }
extension EnvironmentValues {
    var chatProjectRoots:[URL] {
        get {self[ProjectRoots.self]}
        set {self[ProjectRoots.self]=newValue}
    }
}
extension WorkHistory {
    // Only an explicit, absolute link from a full-access Home reply may refer to
    // an existing project. No credential, archived, or remote directories.
    var chatProjects:[URL] {
        var seen=Set<String>()
        return rows.compactMap { row in
            guard row.archived != true,row.desktop==nil,let root=row.folder,root.isFileURL,
                  root.host?.isEmpty != false,!root.pathComponents.contains(where:{$0.hasPrefix(".") || $0=="Library"}),
                  seen.insert(root.path).inserted else{return nil}
            return root
        }.sorted {$0.path.count > $1.path.count}
    }
}

private struct MediaRoot:EnvironmentKey {static let defaultValue:URL?=nil}
extension EnvironmentValues {
    var chatMediaRoot:URL? {
        get {self[MediaRoot.self]}
        set {self[MediaRoot.self]=newValue}
    }
}

/// Like Orca's deferred images, keep a label if media is missing and
/// decode a bounded thumbnail only for a mounted row. Never probe remote
/// URLs, profile directories or absolute paths outside eligible projects.
struct ChatRichParagraph:View {
    let value:AttributedString
    let english:Bool
    @Environment(\.chatMediaRoot) private var root
    @Environment(\.chatProjectRoots) private var projects
    @Environment(\.openURL) private var open
    private struct Part:Identifiable {
        let id:Int
        var body:AttributedString
        var path:String?
    }
    private var parts:[Part] {
        var rows=[Part]()
        for run in value.runs {
            let body=AttributedString(value[run.range])
            let path=run[ChatImageSource.self]
            if path==nil,!rows.isEmpty,rows.last?.path==nil {rows[rows.count-1].body.append(body)}
            else {rows.append(Part(id:rows.count,body:body,path:path))}
        }
        return rows
    }
    // Use short, per-paragraph indices, never deliver assistant URLs to NSWorkspace.
    private func linked(_ value:AttributedString,root:URL)->some View {
        var text=AttributedString()
        var files=[TranscriptFile]()
        var previous:String?
        for run in value.runs {
            let path=run[ChatFileSource.self]
            var span=AttributedString(value[run.range])
            if let path,let file=TranscriptFile.parse(path) {
                if previous != path {
                    files.append(file)
                    span=AttributedString("▤ ")+span
                }
                span.link=URL(string:"jarvis-file://inline/\(files.count-1)")
                span.foregroundColor = .accentColor
            }
            previous=path
            text.append(span)
        }
        let links=files
        return Text(text).font(.system(size:14)).lineSpacing(4).textSelection(.enabled)
            .fixedSize(horizontal:false,vertical:true)
            .environment(\.openURL,OpenURLAction { url in
                if url.scheme=="jarvis-file",let index=Int(url.lastPathComponent),links.indices.contains(index) {
                    let file=links[index]
                    ChatPreviewWindows.shared.show(file,in:file.base(root,projects:projects),en:english)
                    return .handled
                }
                if WorkMarkdown.permitted(url) {open(url);return .handled}
                return .discarded
            })
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            ForEach(parts) { part in
                if let path=part.path {
                    if let root,let item=TranscriptFile.parse(path),item.previewable {
                        ChatMediaCard(file:item,root:item.base(root,projects:projects),english:english)
                    } else if let url=URL(string:path),WorkMarkdown.permitted(url) {
                        Link(destination:url) { Label(String(part.body.characters),systemImage:"photo") }
                    } else {Text(part.body).foregroundStyle(.secondary)}
                } else if let root,part.body.runs.contains(where:{$0[ChatFileSource.self] != nil}) {
                    linked(part.body,root:root)
                } else if InlineMath.contains(part.body) {
                    FormulaParagraph(value:part.body,size:14)
                } else {Text(part.body).font(.system(size:14)).lineSpacing(4).textSelection(.enabled)}
            }
        }
    }
}

/// Only a provider image-generation event can point into Codex's output
/// directory. Ordinary Markdown keeps the chat's original file permissions.
struct GeneratedImageRow:View {
    let step:ChatActivity.Step
    let en:Bool
    @Environment(\.chatMediaRoot) private var root
    @Environment(\.chatProjectRoots) private var projects
    static func reference(_ path:String,root:URL,projects:[URL])->(TranscriptFile,URL)? {
        let outputs=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/generated_images",isDirectory:true)
        let prefix=outputs.path+"/"
        if path.hasPrefix(prefix),let file=TranscriptFile.parse(String(path.dropFirst(prefix.count))),file.image {
            return (file,outputs)
        }
        guard let file=TranscriptFile.parse(path),file.image else{return nil}
        return (file,file.base(root,projects:projects))
    }
    var body:some View {
        if step.state == .failed {
            Label(en ? "Image generation failed":"图片生成失败",systemImage:"photo.badge.exclamationmark")
        } else if let path=step.generatedImage,let root,let (file,base)=Self.reference(path,root:root,projects:projects) {
            ChatMediaCard(file:file,root:base,english:en)
        } else if step.state == .running {
            HStack {ProgressView().controlSize(.small);Text(en ? "Generating image…":"正在生成图片…")}
        } else {
            Label(en ? "No local image returned":"客户端未返回本地图片",systemImage:"photo")
        }
    }
}

enum ChatThumbnail {
    static func image(_ url:URL,limit:Int=1152)->CGImage? {
        guard let source=CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary) else{return nil}
        let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceThumbnailMaxPixelSize:limit,kCGImageSourceShouldCacheImmediately:true,
            kCGImageSourceCreateThumbnailWithTransform:true]
        return CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
    }
    static func asset(_ url:URL)->AVURLAsset {
        AVURLAsset(url:url,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
    }
    static func poster(_ url:URL) async ->CGImage? {
        let generator=AVAssetImageGenerator(asset:asset(url))
        generator.appliesPreferredTrackTransform=true
        generator.maximumSize=CGSize(width:960,height:600)
        return try? await generator.image(at:.zero).image
    }
}

// Same decode concurrency as Orca's native-chat-image-thumbnail-queue.ts.
// Views can leave the viewport while queued; those jobs do no disk work.
actor ThumbnailJobs {
    static let shared=ThumbnailJobs()
    private let thumbnails:NSCache<NSString,CGImage> = {
        let cache=NSCache<NSString,CGImage>()
        cache.totalCostLimit=24*1024*1024
        cache.countLimit=16
        return cache
    }()
    private var active=0
    private var waiting=[CheckedContinuation<Void,Never>]()
    func load(_ file:TranscriptFile,in root:URL) async ->CGImage? {
        if active>=2 {
            await withCheckedContinuation {waiting.append($0)}
        } else {active+=1}
        defer {
            if waiting.isEmpty {active-=1} else {waiting.removeFirst().resume()}
        }
        guard !Task.isCancelled,let url=file.regular(in:root) else{return nil}
        let details=try? url.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey])
        let key="\(url.path)|\(details?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(details?.fileSize ?? 0)" as NSString
        if let image=thumbnails.object(forKey:key) {return image}
        let image:CGImage?
        if file.video {image=await ChatThumbnail.poster(url)}
        else if file.image {image=await Task.detached(priority:.utility) {ChatThumbnail.image(url)}.value}
        else {return nil}
        if let image,!Task.isCancelled {thumbnails.setObject(image,forKey:key,cost:image.bytesPerRow*image.height)}
        return image
    }
}

struct ChatMediaCard:View {
    let file:TranscriptFile
    let root:URL
    let english:Bool
    @State private var bitmap:CGImage?
    @State private var ratio:CGFloat=1.78
    @State private var retry=0
    @State private var visible=false
    @State private var missing=false
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
        Button {ChatPreviewWindows.shared.show(file,in:root,en:english)} label:{
            VStack(alignment:.leading,spacing:7) {
                if file.image || file.video {
                    ZStack {
                        if let bitmap {
                            Image(decorative:bitmap,scale:1).resizable().scaledToFit()
                        } else {
                            Color.secondary.opacity(0.06)
                            Image(systemName:missing ? "exclamationmark.triangle":file.icon)
                                .font(.title2).foregroundStyle(.secondary)
                        }
                        if file.video && !missing {
                            Image(systemName:"play.circle.fill").font(.system(size:40)).foregroundStyle(.white)
                                .shadow(color:.black.opacity(0.5),radius:6)
                        }
                    }
                    .frame(maxWidth:520)
                    .aspectRatio(ratio,contentMode:.fit)
                    .frame(maxWidth:520,maxHeight:300)
                    .clipShape(.rect(cornerRadius:10))
                }
            }
        }.buttonStyle(.plain).help(english ? "Preview":"预览")
        HStack(spacing:12) {
            Button {ChatPreviewWindows.shared.show(file,in:root,en:english)} label:{
                Label((file.path as NSString).lastPathComponent,systemImage:file.icon)
                    .font(.callout).lineLimit(1).truncationMode(.middle)
            }
            if missing {
                Button(english ? "Retry":"重新加载") {retry+=1}
            } else {
                FileActions(file:file,root:root,en:english)
            }
        }.buttonStyle(.plain).foregroundStyle(.tint)
        }
        .onScrollVisibilityChange(threshold:0.01) {visible=$0}
        .onAppear {visible=true}
        .onDisappear {visible=false;bitmap=nil}
        .task(id:visible ? root.path+"/"+file.id+String(retry):"") {
            guard visible else {
                try? await Task.sleep(for:.seconds(2))
                if !Task.isCancelled {bitmap=nil}
                return
            }
            guard file.image || file.video else{return}
            missing=false
            for delay in [0,250,750,1500,3000] {
                if delay>0 {try? await Task.sleep(for:.milliseconds(delay))}
                guard !Task.isCancelled else{return}
                let value=await ThumbnailJobs.shared.load(file,in:root)
                guard !Task.isCancelled else{return}
                if let value {
                    ratio=CGFloat(value.width)/CGFloat(max(1,value.height))
                    bitmap=value
                    return
                }
            }
            bitmap=nil
            missing=true
        }
    }
}

struct ChatMediaPlayer:View {
    let url:URL
    let image:Bool
    let en:Bool
    @State private var player:AVPlayer?
    @State private var full:NSImage?
    @State private var zoom:CGFloat=1
    @State private var failed=false
    var body:some View {
        Group {
            if let player {
                VideoPlayer(player:player)
            } else if let full {
                VStack {
                    GeometryReader { proxy in
                        let ratio=min(proxy.size.width/max(1,full.size.width),proxy.size.height/max(1,full.size.height))*zoom
                        ScrollView([.horizontal,.vertical]) {
                            Image(nsImage:full).resizable()
                                .frame(width:full.size.width*ratio,height:full.size.height*ratio)
                                .frame(minWidth:proxy.size.width,minHeight:proxy.size.height)
                        }.defaultScrollAnchor(.center)
                    }
                    HStack {
                        Button {zoom=max(1,zoom/1.5)} label:{Image(systemName:"minus.magnifyingglass")}
                        Button(en ? "Fit":"适应窗口"){zoom=1}
                        Button {zoom=min(12,zoom*1.5)} label:{Image(systemName:"plus.magnifyingglass")}
                        Button(en ? "Copy image":"复制图片"){
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([full])
                        }
                    }
                }
            } else if failed {
                ContentUnavailableView(en ? "Unsupported media":"此媒体无法播放或显示",systemImage:"exclamationmark.triangle")
            } else {ProgressView()}
        }
        .task(id:url) {
            guard url.isFileURL else {failed=true;return}
            if image {
                let pixels=await Task.detached(priority:.userInitiated) { [url] in ChatThumbnail.image(url,limit:6144) }.value
                if let pixels {full=NSImage(cgImage:pixels,size:.zero)}
                else {failed=true}
            } else {
                let asset=ChatThumbnail.asset(url)
                guard (try? await asset.load(.isPlayable))==true else{failed=true;return}
                if !Task.isCancelled {player=AVPlayer(playerItem:AVPlayerItem(asset:asset))}
            }
        }
        .onDisappear {player?.pause();player=nil}
    }
}
