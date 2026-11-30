import SwiftUI
import UIKit

/// A focusable view that receives the remote's clicks and swipes directly, so a screen (the TV guide)
/// can move its own highlight instead of tvOS moving focus between views.
struct RemoteInput: UIViewRepresentable {
    var onPress: (UIPress.PressType) -> Bool
    var onFocus: (Bool) -> Void
    var allowLeave: (UIFocusHeading) -> Bool

    func makeUIView(context: Context) -> RemoteInputView {
        let v = RemoteInputView()
        v.backgroundColor = .clear
        update(v)
        for dir in [UISwipeGestureRecognizer.Direction.up, .down, .left, .right] {
            let g = UISwipeGestureRecognizer(target: v, action: #selector(RemoteInputView.swiped(_:)))
            g.direction = dir
            v.addGestureRecognizer(g)
        }
        return v
    }
    func updateUIView(_ v: RemoteInputView, context: Context) { update(v) }
    private func update(_ v: RemoteInputView) { v.onPress = onPress; v.onFocus = onFocus; v.allowLeave = allowLeave }
}

final class RemoteInputView: UIView {
    var onPress: ((UIPress.PressType) -> Bool)?
    var onFocus: ((Bool) -> Void)?
    var allowLeave: ((UIFocusHeading) -> Bool)?
    private var handled = Set<UIPress.PressType>()

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        onFocus?(isFocused)
    }

    // swipes would otherwise move focus away (e.g. to the tab bar); only allowed when the screen says so
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        if context.previouslyFocusedView === self { return allowLeave?(context.focusHeading) ?? true }
        return true
    }

    @objc func swiped(_ g: UISwipeGestureRecognizer) {
        switch g.direction {
        case .up: _ = onPress?(.upArrow)
        case .down: _ = onPress?(.downArrow)
        case .left: _ = onPress?(.leftArrow)
        case .right: _ = onPress?(.rightArrow)
        default: break
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for p in presses {
            if onPress?(p.type) == true { handled.insert(p.type) } else { rest.insert(p) }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { !handled.contains($0.type) }
        for p in presses { handled.remove(p.type) }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { !handled.contains($0.type) }
        for p in presses { handled.remove(p.type) }
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}
