import Foundation
import PencilKit
@preconcurrency import UIKit

/// Observes only Apple Pencil touches, never cancels PencilKit's own drawing recognizer,
/// and promotes a sufficiently straight stroke after a short endpoint hold.
final class NoviDrawHoldGestureRecognizer: UIGestureRecognizer {
    var holdDuration: TimeInterval = 0.42
    var onPencilBegan: (() -> Void)?
    var onPreview: ((CGPoint, CGPoint) -> Void)?
    var onPreviewEnded: (() -> Void)?
    var onCommit: ((CGPoint, CGPoint) -> Void)?

    private var points: [CGPoint] = []
    private var holdWork: DispatchWorkItem?
    private var snapped = false
    private var lastMovedPoint: CGPoint?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, touch.type == .pencil, let view else {
            state = .failed
            return
        }
        points = [touch.location(in: view)]
        lastMovedPoint = points.first
        snapped = false
        onPencilBegan?()
        scheduleHoldCheck()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, let view else { return }
        let coalesced = event.coalescedTouches(for: touch) ?? [touch]
        for sample in coalesced {
            let point = sample.location(in: view)
            if points.last.map({ hypot(point.x - $0.x, point.y - $0.y) > 0.75 }) ?? true {
                points.append(point)
            }
        }

        guard let current = points.last else { return }
        let moved = lastMovedPoint.map { hypot(current.x - $0.x, current.y - $0.y) } ?? 0
        if moved > 2.2 {
            lastMovedPoint = current
            if snapped, let first = points.first {
                onPreview?(first, current)
            }
            scheduleHoldCheck()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        holdWork?.cancel()
        if let touch = touches.first, let view {
            let finalPoint = touch.location(in: view)
            if points.last != finalPoint { points.append(finalPoint) }
        }

        if snapped, let first = points.first, let last = points.last {
            onCommit?(first, last)
            state = .recognized
        } else {
            state = .failed
        }
        onPreviewEnded?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        holdWork?.cancel()
        onPreviewEnded?()
        state = .cancelled
    }

    override func reset() {
        holdWork?.cancel()
        holdWork = nil
        points.removeAll(keepingCapacity: true)
        lastMovedPoint = nil
        snapped = false
        super.reset()
    }

    private func scheduleHoldCheck() {
        holdWork?.cancel()
        guard !snapped else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  !self.snapped,
                  self.isGoodLineCandidate(),
                  let first = self.points.first,
                  let last = self.points.last else { return }
            self.snapped = true
            self.onPreview?(first, last)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + holdDuration, execute: work)
    }

    private func isGoodLineCandidate() -> Bool {
        guard points.count >= 2,
              let first = points.first,
              let last = points.last else { return false }

        let endDistance = hypot(last.x - first.x, last.y - first.y)
        guard endDistance >= 30 else { return false }

        var pathLength: CGFloat = 0
        var maxDeviation: CGFloat = 0
        for index in 1..<points.count {
            pathLength += hypot(points[index].x - points[index - 1].x, points[index].y - points[index - 1].y)
        }

        let allowedDeviation = max(7, min(18, endDistance * 0.085))
        for point in points {
            maxDeviation = max(maxDeviation, perpendicularDistance(point, toLineFrom: first, to: last))
        }

        let directness = endDistance / max(pathLength, 0.001)
        return maxDeviation <= allowedDeviation && directness >= 0.88
    }

    private func perpendicularDistance(_ point: CGPoint, toLineFrom a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let denominator = max(hypot(dx, dy), 0.001)
        return abs(dy * point.x - dx * point.y + b.x * a.y - b.y * a.x) / denominator
    }
}
