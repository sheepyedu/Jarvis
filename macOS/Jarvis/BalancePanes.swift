import SwiftUI

/// NSSplitView gives a newly inserted pane only its minimum width. Match
/// the shaded proposal once, leaving subsequent divider moves to AppKit.
struct BalancePanes:NSViewRepresentable {
    let count:Int
    let vertical:Bool
    final class Probe:NSView {
        var generation=0
        var shape=""
        func refresh(count:Int,vertical:Bool) {
            let key=String(count)+String(vertical)
            guard shape != key else{return}
            shape=key
            generation+=1
            let revision=generation
            DispatchQueue.main.async { [weak self] in
                guard let self,self.generation==revision else{return}
                var ancestor=self.superview
                while let view=ancestor {
                    if let split=view as? NSSplitView,split.arrangedSubviews.count==count,split.isVertical != vertical {
                        let extent=vertical ? split.bounds.height:split.bounds.width
                        guard extent>0 else{return}
                        let step=(extent+split.dividerThickness)/CGFloat(count)
                        for index in (0..<(count-1)).reversed() {
                            split.setPosition((step*CGFloat(index+1)-split.dividerThickness).rounded(),ofDividerAt:index)
                        }
                        return
                    }
                    ancestor=view.superview
                }
            }
        }
    }
    func makeNSView(context:Context)->Probe { Probe() }
    func updateNSView(_ view:Probe,context:Context) {view.refresh(count:count,vertical:vertical)}
}
