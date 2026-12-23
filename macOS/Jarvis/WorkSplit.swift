import SwiftUI

/// Session identities only. A pane never takes ownership of a draft, process or grant.
struct WorkSplit: Equatable {
    enum Side: CaseIterable {
        case leading, trailing, top, bottom
        var vertical: Bool { self == .top || self == .bottom }
        var before: Bool { self == .top || self == .leading }
        static func nearest(_ p: CGPoint, _ size: CGSize) -> Self {
            let x = p.x / max(size.width,1), y = p.y / max(size.height,1)
            if min(x,1-x) < min(y,1-y) {return x < 0.5 ? .leading:.trailing}
            return y < 0.5 ? .top:.bottom
        }
    }
    var ids:[UUID] = []
    var vertical = false
    mutating func place(_ id: UUID, near anchor: UUID, side: Side) {
        guard id != anchor else {return}
        var order = ids.contains(anchor) ? ids : [anchor]
        order.removeAll{$0 == id}
        guard order.count < 3, let position = order.firstIndex(of:anchor) else {return}
        order.insert(id,at:position+(side.before ? 0 : 1))
        ids = order
        vertical = side.vertical
    }
    mutating func remove(_ id: UUID) {
        ids.removeAll{$0 == id}
        if ids.count<2 {ids=[]}
    }
}

extension WorkTabs {
    var panes: [WorkSession] {
        guard split.ids.contains(current.tab), current.surface != .desktop else { return [current] }
        let shown = split.ids.compactMap { id in all.first { $0.tab == id && $0.surface != .desktop } }
        return shown.count < 2 ? [current] : shown
    }
    func removePane(_ work:WorkSession) {
        let survivor = panes.first { $0 !== work }
        split.remove(work.tab)
        if current === work, let survivor { selected = survivor === WorkSession.shared ? nil : survivor.tab }
    }
    func separate(_ tab: WorkSession, near target:WorkSession, side:WorkSplit.Side) {
        guard tab.surface != .desktop, target.surface != .desktop, tab !== target else {return}
        var layout = split
        layout.place(tab.tab,near:target.tab,side:side)
        guard layout.ids.contains(tab.tab) else {return}
        split = layout
        selected = tab === WorkSession.shared ? nil:tab.tab
    }
}

struct WorkPaneDeck: View {
    @ObservedObject var tabs: WorkTabs
    var body: some View {
        let panes = tabs.panes
        Group {
            if panes.count == 1 { pane(tabs.current,false) }
            else if tabs.split.vertical {
                VSplitView {
                    ForEach(panes,id:\.tab) { work in pane(work,true).frame(minHeight:185) }
                }
            } else {
                HSplitView {
                    ForEach(panes,id:\.tab) { work in pane(work,true).frame(minWidth:250) }
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private func pane(_ work:WorkSession,_ split:Bool)->some View {
        WorkStage(work:work,split:split)
            .padding(split ? 6:0).clipped()
            .overlay { if split { RoundedRectangle(cornerRadius:12).stroke(tabs.current === work ? Color.indigo.opacity(0.58):.secondary.opacity(0.16)).allowsHitTesting(false) } }
            .simultaneousGesture(TapGesture().onEnded { if split { tabs.selected = work === WorkSession.shared ? nil:work.tab } })
            .modifier(PaneDrop(tabs:tabs,work:work)).id(work.tab)
    }
}

private let workDragType = "local.jarvis.work-pane"
extension WorkSession {
    func paneProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        let data = Data(tab.uuidString.utf8)
        provider.registerDataRepresentation(forTypeIdentifier:workDragType,visibility:.ownProcess) { done in
            done(data,nil); return nil
        }
        return provider
    }
}
struct PaneDrop: ViewModifier {
    let tabs:WorkTabs
    let work:WorkSession
    @State private var side:WorkSplit.Side?
    @State private var size = CGSize.zero
    func body(content:Content)->some View {
        content.onGeometryChange(for:CGSize.self) {$0.size} action:{size=$0}
            .overlay {
                if let side {
                    RoundedRectangle(cornerRadius:10).fill(.indigo.opacity(0.16))
                        .overlay(RoundedRectangle(cornerRadius:10).stroke(.indigo,lineWidth:2))
                        .frame(width:side.vertical ? size.width:size.width/2,height:side.vertical ? size.height/2:size.height)
                        .position(x:size.width*(side.vertical ? 0.5:side.before ? 0.25:0.75),
                                  y:size.height*(side.vertical ? (side.before ? 0.25:0.75):0.5)).allowsHitTesting(false)
                }
            }.onDrop(of:[workDragType],delegate:Receiver(tabs:tabs,target:work,side:$side,size:size))
    }
    private struct Receiver: DropDelegate {
        let tabs:WorkTabs
        let target:WorkSession
        @Binding var side:WorkSplit.Side?
        let size:CGSize
        func dropUpdated(info:DropInfo)->DropProposal? {
            side = .nearest(info.location,size)
            return DropProposal(operation:.move)
        }
        func dropExited(info:DropInfo) { side=nil }
        func performDrop(info:DropInfo)->Bool {
            side=nil
            let edge = WorkSplit.Side.nearest(info.location,size)
            guard let provider = info.itemProviders(for:[workDragType]).first else {return false}
            provider.loadDataRepresentation(forTypeIdentifier:workDragType) { data,_ in
                guard let data,let id = UUID(uuidString:String(decoding:data,as:UTF8.self)) else {return}
                Task { @MainActor in
                    guard let tab = tabs.all.first(where:{$0.tab==id}),tabs.all.contains(where:{$0===target}) else{return}
                    tabs.separate(tab,near:target,side:edge)
                }
            }
            return true
        }
    }
}
