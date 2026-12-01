import UIKit

/// Dedicated Apple-Pencil writer for Novi's custom ink engine.
///
/// Finger pan/pinch never enters this recognizer. While ordinary Pen is active the
/// recognizer wins the Pencil sequence and cancels delivery to the legacy PKCanvasView,
/// giving Novi a true single-writer path rather than two renderers racing each other.
final class NoviPencilStrokeGestureRecognizer: UIGestureRecognizer {
    var onBegan: ((UITouch, UIEvent?) -> Void)?
    var onMoved: ((UITouch, UIEvent?) -> Void)?
    var onEnded: ((UITouch, UIEvent?) -> Void)?
    var onCancelled: (() -> Void)?

    private weak var trackedTouch: UITouch?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard trackedTouch == nil,
              let pencil = touches.first(where: { $0.type == .pencil }) else {
            state = .failed
            return
        }
        trackedTouch = pencil
        state = .began
        onBegan?(pencil, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let trackedTouch else { return }
        guard let pencil = touches.first(where: { $0 === trackedTouch }) ?? touches.first(where: { $0.type == .pencil }) else { return }
        state = .changed
        onMoved?(pencil, event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let trackedTouch else { return }
        guard let pencil = touches.first(where: { $0 === trackedTouch }) ?? touches.first(where: { $0.type == .pencil }) else {
            onCancelled?()
            state = .cancelled
            return
        }
        onEnded?(pencil, event)
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        onCancelled?()
        state = .cancelled
    }

    override func reset() {
        trackedTouch = nil
        super.reset()
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Novi Pen should be allowed to prevent PencilKit's internal drawing
        // recognizer, but it does not consume finger navigation gestures because
        // this recognizer receives Pencil touch types only.
        true
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }
}
