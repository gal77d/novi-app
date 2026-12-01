import UIKit
import PencilKit

/// Passive raw-touch observer. It never replaces PencilKit input or its smoothing.
final class NoviScribbleGesture: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var began: (() -> Void)?
    var candidate: ((CGRect, Date) -> Void)?
    var enabledForTool: (() -> Bool)?
    private var tracked: UITouch?
    private var points: [CGPoint] = []
    private var startTime: TimeInterval = 0
    private var started = Date()
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false; delaysTouchesBegan = false; delaysTouchesEnded = false
        delegate = self
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard enabledForTool?() == true, let touch = touches.first, touch.type == .pencil else { state = .failed; return }
        tracked = touch; points = []; startTime = touch.timestamp; started = Date()
        began?(); append(touch, event: event); state = .began
    }
    private func append(_ touch: UITouch, event: UIEvent) {
        guard let canvas = view as? PKCanvasView else { return }
        let zoom = max(0.001, canvas.zoomScale)
        for sample in event.coalescedTouches(for: touch) ?? [touch] {
            let point = sample.location(in: canvas)
            let logical = CGPoint(x: point.x / zoom, y: point.y / zoom)
            if let last = points.last, hypot(logical.x - last.x, logical.y - last.y) < 0.7 { continue }
            if points.count < 5000 { points.append(logical) }
        }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        if (view as? PKCanvasView)?.isZooming == true { state = .cancelled; return }
        append(tracked, event: event); state = .changed
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { state = .failed; return }
        append(tracked, event: event)
        if tracked.timestamp - startTime < 4, NoviScribbleErase.isScribble(points) {
            let xs = points.map(\.x), ys = points.map(\.y)
            let rect = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0,
                              width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
            candidate?(rect.insetBy(dx: -3, dy: -3), started)
        }
        state = .ended
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }
    override func reset() { super.reset(); tracked = nil; points = [] }
}
