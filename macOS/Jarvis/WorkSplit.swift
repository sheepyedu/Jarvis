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
            .background {
                if split && tabs.panes.first === work {
                    BalancePanes(count:tabs.panes.count,vertical:tabs.split.vertical)
                }
            }
            .overlay { if split { RoundedRectangle(cornerRadius:12).stroke(tabs.current === work ? Color.indigo.opacity(0.58):.secondary.opacity(0.16)).allowsHitTesting(false) } }
            .simultaneousGesture(TapGesture().onEnded { if split { tabs.selected = work === WorkSession.shared ? nil:work.tab } })
            .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action: {
                tabs.paneDrag.frames[work.tab]=$0
            }.id(work.tab)
    }
}

