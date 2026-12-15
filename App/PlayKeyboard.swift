import SwiftUI
import UIKit

/// A responder only while playing. Text fields and system shortcuts keep
/// their normal responder chain outside the game.
struct PlayKeyboard: UIViewRepresentable {
    let game: Game
    final class Input: UIView {
        weak var game: Game?
        private var held = Set<UIKeyboardHIDUsage>()
        override var canBecomeFirstResponder: Bool { true }
        override func point(inside point: CGPoint,with event: UIEvent?) -> Bool { false }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { becomeFirstResponder() } else { clear() }
        }
        override func resignFirstResponder() -> Bool {
            clear()
            return super.resignFirstResponder()
        }
        func clear() {
            held.removeAll()
            game?.clearKeys()
        }
        private func refresh() {
            guard let game,!game.paused else { clear(); return }
            func axis(_ positive: UIKeyboardHIDUsage,_ negative: UIKeyboardHIDUsage) -> Float {
                (held.contains(positive) ? 1 : 0) - (held.contains(negative) ? 1 : 0)
            }
            game.keys.walk = SIMD2(axis(.keyboardD,.keyboardA),axis(.keyboardW,.keyboardS))
            game.keyLook = SIMD2(axis(.keyboardRightArrow,.keyboardLeftArrow),axis(.keyboardUpArrow,.keyboardDownArrow))
            game.keys.sprint = held.contains(.keyboardLeftShift) || held.contains(.keyboardRightShift)
            game.keys.jump = held.contains(.keyboardSpacebar)
            game.keys.crouch = held.contains(.keyboardC)
        }
        private func begin(_ key: UIKey) -> Bool {
            guard let game,let world = game.world,!game.paused,!game.measuring,
                  key.modifierFlags.intersection([.command,.control,.alternate]).isEmpty else { return false }
            let code = key.keyCode
            switch code {
            case .keyboardW,.keyboardA,.keyboardS,.keyboardD,.keyboardLeftShift,.keyboardRightShift,
                 .keyboardC,.keyboardSpacebar,.keyboardLeftArrow,.keyboardRightArrow,.keyboardUpArrow,
                 .keyboardDownArrow,.keyboardEscape,.keyboardE,.keyboardF,.keyboardV,.keyboardQ,.keyboardR: break
            default: return false
            }
            guard held.insert(code).inserted else { return true }
            let watching = game.cameraMode == .cinema
            game.activity()
            if watching { return true }
            if code == .keyboardEscape {
                if game.cameraMode == .photo { game.exitCamera() } else { game.pause() }
            } else if game.cameraMode == .player {
                switch code {
                case .keyboardE: game.pause(); game.panel = .inventory
                case .keyboardF where world.save.survival == nil:
                    world.save.player.flying.toggle(); world.save.player.velocity = 0
                    game.objectWillChange.send()
                case .keyboardV: world.save.player.third.toggle(); game.cut += 1
                case .keyboardQ,.keyboardR: game.editBlock(code == .keyboardR)
                default: break
                }
            }
            return true
        }
        override func pressesBegan(_ presses: Set<UIPress>,with event: UIPressesEvent?) {
            var other = presses
            for press in presses {
                if let key = press.key,begin(key) { other.remove(press) }
            }
            refresh()
            if !other.isEmpty { super.pressesBegan(other,with:event) }
        }
        override func pressesEnded(_ presses: Set<UIPress>,with event: UIPressesEvent?) {
            var other = presses
            for press in presses {
                if let code = press.key?.keyCode,held.remove(code) != nil { other.remove(press) }
            }
            refresh()
            if !other.isEmpty { super.pressesEnded(other,with:event) }
        }
        override func pressesCancelled(_ presses: Set<UIPress>,with event: UIPressesEvent?) {
            clear()
            super.pressesCancelled(presses,with:event)
        }
    }
    func makeUIView(context: Context) -> Input {
        let view = Input()
        view.game = game
        return view
    }
    func updateUIView(_ view: Input,context: Context) {
        if view.window != nil && !view.isFirstResponder { view.becomeFirstResponder() }
    }
    static func dismantleUIView(_ view: Input,coordinator: ()) { view.clear() }
}
