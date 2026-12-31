import SwiftUI

/// Only this overlay observes pointer motion. No tab, process or draft
/// changes ownership until the user commits a valid drop.
@MainActor final class PaneDrag: ObservableObject {
    struct Proposal:Equatable {
        var layout:WorkSplit
        var bounds:CGRect
        var swap:Bool
        var blank:UUID?
    }
    var previous:UUID?
    var deck = CGRect.zero
    var frames=[UUID:CGRect]()
    var labels=[UUID:CGRect]()
    @Published var proposal:Proposal?
    @Published var pointer:CGPoint?
    var source:UUID?
    var title=""
    func reset() { pointer=nil;proposal=nil;source=nil }
    func propose(_ work:WorkSession,at p:CGPoint,tabs:WorkTabs,header:Bool)->Proposal? {
        guard work.surface != .desktop,tabs.all.contains(where:{$0===work}),deck.width>0,deck.height>0 else{return nil}
        let group=tabs.split.ids.compactMap { id in tabs.all.first{$0.tab==id && $0.surface != .desktop} }
        let label=tabs.visible.first { $0 !== work && labels[$0.tab]?.contains(p)==true && $0.surface != .desktop }
        guard deck.contains(p) || label != nil else{return nil}
        let target=label ?? tabs.panes.first{frames[$0.tab]?.contains(p)==true} ?? tabs.current
        guard target.surface != .desktop else{return nil}
        var layout=WorkSplit()
        var blank:UUID?
        let local=CGPoint(x:p.x-deck.minX,y:p.y-deck.minY)
        let side:WorkSplit.Side=label == nil ? .nearest(local,deck.size):.trailing
        var swap=false
        if group.count>=2 && (group.contains(where:{$0===target}) || work===target) {
            layout.ids=group.map(\.tab)
            layout.vertical=tabs.split.vertical
            if let a=layout.ids.firstIndex(of:work.tab) {
                guard let b=layout.ids.firstIndex(of:target.tab),a != b else{return nil}
                layout.ids.swapAt(a,b)
                swap=true
            } else {
                guard group.count==2 else{return nil}
                let fraction=layout.vertical ? local.y/deck.height : local.x/deck.width
                let position=label.flatMap { layout.ids.firstIndex(of:$0.tab) }.map{$0+1} ?? min(2,max(0,Int(fraction*3)))
                layout.ids.insert(work.tab,at:position)
            }
        } else {
            guard !header else{return nil}
            var anchor=target.tab
            if target===work {
                let others=tabs.visible.filter{$0 !== work && $0.surface != .desktop}
                if let other=others.first(where:{$0.tab==previous}) ?? others.first {anchor=other.tab}
                else {guard tabs.other.count<24 else{return nil};anchor=proposal?.blank ?? UUID();blank=anchor}
            }
            layout.place(work.tab,near:anchor,side:side)
        }
        guard let slot=layout.ids.firstIndex(of:work.tab) else{return nil}
        let n=CGFloat(layout.ids.count)
        var box=deck
        if layout.vertical {box.size.height /= n;box.origin.y += CGFloat(slot)*box.height}
        else {box.size.width /= n;box.origin.x += CGFloat(slot)*box.width}
        if swap,let actual=frames[target.tab] {box=actual}
        return Proposal(layout:layout,bounds:box.insetBy(dx:5,dy:5),swap:swap,blank:blank)
    }
    func move(_ work:WorkSession,at p:CGPoint,tabs:WorkTabs,header:Bool,commit:Bool) {
        let candidate=propose(work,at:p,tabs:tabs,header:header)
        if !commit {
            source=work.tab
            title=WorkHistory.shared.rows.first{$0.id==work.address}?.customTitle ?? work.tabTitle
            if candidate != proposal {proposal=candidate}
            pointer=p
            return
        }
        defer {reset()}
        guard let candidate else{return}
        var next=candidate.layout
        if let blank=candidate.blank,let index=next.ids.firstIndex(of:blank) {
            let new=tabs.add(from:work)
            new.surface = .chat
            next.ids[index]=new.tab
        }
        tabs.split=next
        tabs.selected=work === WorkSession.shared ? nil : work.tab
    }
}

struct PaneHandle:ViewModifier {
    let tabs:WorkTabs
    let work:WorkSession
    let header:Bool
    @GestureState private var dragging=false
    func body(content:Content)->some View {
        content.contentShape(Rectangle())
            .onGeometryChange(for:CGRect.self){$0.frame(in:.global)} action:{
                if !header {tabs.paneDrag.labels[work.tab]=$0}
            }
            .simultaneousGesture(DragGesture(minimumDistance:7,coordinateSpace:.global)
                .updating($dragging){_,value,_ in value=true}
                .onChanged { tabs.paneDrag.move(work,at:$0.location,tabs:tabs,header:header,commit:false) }
                .onEnded { tabs.paneDrag.move(work,at:$0.location,tabs:tabs,header:header,commit:true) })
            .onChange(of:dragging) { _,running in
                if !running && tabs.paneDrag.source==work.tab {tabs.paneDrag.reset()}
            }
            .onDisappear {
                if !header { tabs.paneDrag.labels[work.tab]=nil }
                if tabs.paneDrag.source==work.tab {tabs.paneDrag.reset()}
            }
    }
}

struct PaneDragOverlay:View {
    @ObservedObject var drag:PaneDrag
    let en:Bool
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body:some View {
        GeometryReader { geo in
            let origin=geo.frame(in:.global).origin
            if let pointer=drag.pointer {
                let p=CGPoint(x:pointer.x-origin.x,y:pointer.y-origin.y)
                if let cue=drag.proposal {
                    let box=cue.bounds.offsetBy(dx:-origin.x,dy:-origin.y)
                    let label=cue.swap ? (en ? "Swap panes":"交换位置") :
                        (cue.layout.vertical ? (en ? "Split vertically":"上下分屏") : (en ? "Split side by side":"左右分屏"))
                    RoundedRectangle(cornerRadius:15,style:.continuous)
                        .fill(.gray.opacity(0.23)).shadow(color:.black.opacity(0.18),radius:12,y:4)
                        .overlay {RoundedRectangle(cornerRadius:15).stroke(.secondary.opacity(0.6),lineWidth:1.5)}
                        .overlay {
                            Label(label,deskIcon:cue.swap ? "arrow.left.arrow.right" : (cue.layout.vertical ? "rectangle.split.1x2":"rectangle.split.2x1"))
                                .deskFont(.callout.weight(.medium)).padding(.horizontal,14).padding(.vertical,8)
                                .background(.regularMaterial,in:Capsule())
                        }
                        .frame(width:max(0,box.width),height:max(0,box.height))
                        .position(x:box.midX,y:box.midY)
                        .animation(reduceMotion ? nil : .easeOut(duration:0.13),value:box)
                }
                Label(drag.title,deskIcon:"rectangle.on.rectangle")
                    .deskFont(.callout.weight(.semibold)).lineLimit(1).frame(maxWidth:156)
                    .padding(9).background(.thickMaterial,in:.rect(cornerRadius:10))
                    .shadow(color:.black.opacity(0.24),radius:8,y:3)
                    .position(x:min(geo.size.width-90,max(90,p.x)),y:min(geo.size.height-19,max(19,p.y-23)))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
