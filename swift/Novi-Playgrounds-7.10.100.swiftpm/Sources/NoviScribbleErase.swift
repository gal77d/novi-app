import UIKit
import PencilKit

/// Recognises only a dense, fast back-and-forth pen stroke over existing ink.
/// Runs on Pencil-up; the native live stroke and prediction path remain untouched.
enum NoviScribbleErase {
    static func erase(before: PKDrawing, after: PKDrawing) -> PKDrawing? {
        guard !before.strokes.isEmpty, after.strokes.count == before.strokes.count + 1,
              let scribble = after.strokes.last,
              [.pen, .monoline, .fountainPen].contains(scribble.ink.inkType),
              scribble.mask == nil else { return nil }
        let samples = Array(scribble.path)
        guard samples.count >= 15, samples.count <= 3000,
              let first = samples.first, let last = samples.last,
              last.timeOffset - first.timeOffset < 2.5 else { return nil }
        let points = samples.map { $0.location.applying(scribble.transform) }
        guard isScribble(points) else { return nil }
        let rect = scribble.renderBounds.insetBy(dx: -2, dy: -2)
        let retained = before.strokes.filter { stroke in
            guard [.pen, .monoline, .fountainPen, .pencil].contains(stroke.ink.inkType),
                  stroke.renderBounds.intersects(rect) else { return true }
            let sampled = Array(stroke.path.interpolatedPoints(by: .distance(4)))
            guard !sampled.isEmpty else { return true }
            let hits = sampled.filter { rect.contains($0.location.applying(stroke.transform)) }.count
            // Entire strokes are removed only when most of the stroke is covered.
            return Double(hits) / Double(sampled.count) < 0.65
        }
        guard retained.count < before.strokes.count else { return nil }
        return PKDrawing(strokes: retained)
    }

    /// Raw motion was already classified; examine the committed native stroke once it arrives.
    static func eraseCommitted(_ drawing: PKDrawing, area: CGRect, started: Date) -> PKDrawing? {
        guard drawing.strokes.count >= 2, let last = drawing.strokes.last,
              last.path.creationDate >= started.addingTimeInterval(-0.5),
              last.renderBounds.intersects(area) else { return nil }
        let old = Array(drawing.strokes.dropLast())
        let retained = old.filter { stroke in
            guard [.pen, .monoline, .fountainPen, .pencil].contains(stroke.ink.inkType),
                  stroke.renderBounds.intersects(area) else { return true }
            let sampled = Array(stroke.path.interpolatedPoints(by: .distance(3)))
            guard !sampled.isEmpty else { return true }
            let hits = sampled.filter { area.contains($0.location.applying(stroke.transform)) }.count
            return Double(hits) / Double(sampled.count) < 0.6
        }
        return retained.count < old.count ? PKDrawing(strokes: retained) : nil
    }

    static func isScribble(_ points: [CGPoint]) -> Bool {
        guard points.count >= 15 else { return false }
        let xs = points.map(\.x), ys = points.map(\.y)
        let width = (xs.max() ?? 0) - (xs.min() ?? 0)
        let height = (ys.max() ?? 0) - (ys.min() ?? 0)
        guard max(width, height) >= 24, min(width, height) >= 6 else { return false }
        let horizontal = width >= height
        var sign: CGFloat = 0, turns = 0, travel: CGFloat = 0, run: CGFloat = 0
        for i in 1..<points.count {
            let dx = points[i].x - points[i - 1].x, dy = points[i].y - points[i - 1].y
            travel += hypot(dx, dy)
            let delta = horizontal ? dx : dy
            guard abs(delta) > 0.5 else { continue }
            let direction: CGFloat = delta > 0 ? 1 : -1
            if sign != 0 && direction != sign {
                if run >= max(6, max(width, height) * 0.22) { turns += 1 }
                run = 0
            }
            sign = direction; run += abs(delta)
        }
        return turns >= 5 && travel >= hypot(width, height) * 4.0
    }
}
