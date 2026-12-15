import SwiftUI
import UIKit

/// Each control owns its first touch until UIKit ends or cancels it, including
/// drags outside its bounds. Other controls can still acquire different touches.
struct TouchArea: UIViewRepresentable {
    var change: (CGPoint,CGPoint) -> Void
    var release: (Bool) -> Void = { _ in }
    var doubleTap: (() -> Void)?

    final class Pad: UIView {
        var change: ((CGPoint,CGPoint) -> Void)?
        var release: ((Bool) -> Void)?
        var doubleTap: (() -> Void)?
        private var owner: UITouch?
        private var start = CGPoint.zero
        private var last = CGPoint.zero
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard owner == nil, let t = touches.first else { return }
            if t.tapCount==2, let doubleTap { doubleTap(); return }
            owner = t
            start = t.location(in:self); last = start
            change?(.zero,.zero)
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let t = owner, touches.contains(t) else { return }
            let p = t.location(in:self)
            change?(CGPoint(x:p.x-start.x,y:p.y-start.y),CGPoint(x:p.x-last.x,y:p.y-last.y))
            last = p
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let t = owner, touches.contains(t) else { return }
            touchesMoved(touches,with:event)
            finish(false)
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            if let t = owner, touches.contains(t) { finish(true) }
        }
        func finish(_ cancelled: Bool) {
            guard owner != nil else { return }
            owner = nil; release?(cancelled)
        }
    }
    func makeUIView(context: Context) -> Pad {
        let pad = Pad()
        pad.isMultipleTouchEnabled = true
        pad.isExclusiveTouch = false
        return pad
    }
    func updateUIView(_ pad: Pad,context: Context) {
        pad.change = change; pad.release = release
        pad.doubleTap = doubleTap
    }
    static func dismantleUIView(_ pad: Pad, coordinator: ()) { pad.finish(true) }
}
