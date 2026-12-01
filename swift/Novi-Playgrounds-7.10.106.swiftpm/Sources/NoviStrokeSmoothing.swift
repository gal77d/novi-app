import PencilKit
import UIKit

/// Tiny post-stroke adjustment only; live PencilKit prediction is never delayed.
/// Protects corners, endpoints, pressure and timing, and bounds displacement below one point.
enum NoviStrokeSmoothing {
    static func smooth(_ drawing: PKDrawing, strength: Double) -> PKDrawing? {
        guard strength > 0, let stroke = drawing.strokes.last, stroke.mask == nil,
              [.pen, .monoline, .fountainPen].contains(stroke.ink.inkType) else { return nil }
        let points = Array(stroke.path)
        guard points.count >= 4, points.count <= 2000 else { return nil }
        let blend = CGFloat(min(100, max(0, strength))) / 100 * 0.35
        var result = points
        var changed = false
        for i in 1..<(points.count - 1) {
            let a = points[i - 1].location, b = points[i].location, c = points[i + 1].location
            let ab = hypot(b.x - a.x, b.y - a.y), bc = hypot(c.x - b.x, c.y - b.y)
            guard ab > 0.05, bc > 0.05, ab < 8, bc < 8 else { continue }
            let alignment = ((b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y)) / (ab * bc)
            guard alignment > 0.65 else { continue }
            let dx = ((a.x + c.x) / 2 - b.x) * blend, dy = ((a.y + c.y) / 2 - b.y) * blend
            let scale = min(1, 0.7 / max(0.001, hypot(dx, dy)))
            let point = points[i]
            let moved = CGPoint(x: b.x + dx * scale, y: b.y + dy * scale)
            if #available(iOS 26.0, *) {
                result[i] = PKStrokePoint(location: moved,
                                          timeOffset: point.timeOffset, size: point.size, opacity: point.opacity,
                                          force: point.force, azimuth: point.azimuth, altitude: point.altitude,
                                          secondaryScale: point.secondaryScale, threshold: point.threshold)
            } else {
                result[i] = PKStrokePoint(location: moved,
                                          timeOffset: point.timeOffset, size: point.size, opacity: point.opacity,
                                          force: point.force, azimuth: point.azimuth, altitude: point.altitude,
                                          secondaryScale: point.secondaryScale)
            }
            changed = changed || abs(dx) + abs(dy) > 0.001
        }
        guard changed else { return nil }
        let path = PKStrokePath(controlPoints: result, creationDate: stroke.path.creationDate)
        let replacement = PKStroke(ink: stroke.ink, path: path, transform: stroke.transform, mask: nil)
        var strokes = drawing.strokes; strokes[strokes.count - 1] = replacement
        return PKDrawing(strokes: strokes)
    }
}
