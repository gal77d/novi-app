import UIKit
import PencilKit

// MARK: - Native PencilKit pen configuration

/// Novi keeps its own toolbar language, but the live handwriting path is now Apple's
/// PencilKit end-to-end. There is no custom sampling, prediction, geometry or Metal
/// renderer between the Apple Pencil and the pixels on screen.
enum NoviInkBehavior: String, CaseIterable, Identifiable, Codable {
    case pressurePen = "Pressure Pen"
    case fountainPen = "Fountain Pen"
    case ballpoint = "Ballpoint"

    var id: String { rawValue }

    var inkType: PKInkingTool.InkType {
        switch self {
        case .pressurePen: return .pen
        case .fountainPen: return .fountainPen
        case .ballpoint: return .monoline
        }
    }
}

/// Retained as a compatibility value so the existing Novi toolbar/hosts do not need
/// unrelated surgery. `enabled` no longer turns on a second renderer.
struct NoviInkPipelineConfiguration: Equatable {
    var enabled: Bool = false
    var stabilization: Double = 0
    var behavior: NoviInkBehavior = .ballpoint
    var width: CGFloat = 0.75
    var isHighlighter = false

    static let disabled = NoviInkPipelineConfiguration(enabled: false)
}

/// A deliberately thin PKCanvasView subclass.
///
/// Production handwriting is:
/// Apple Pencil -> PKCanvasView -> PKDrawing -> PencilKit renderer.
///
/// Keeping the subclass lets older notebooks decode their temporary NoviInk payload
/// and migrate it into PKDrawing once, but the custom renderer is never installed.
class NoviPipelineCanvas: PKCanvasView {
    private lazy var shapeHold = NoviShapeHoldController(canvas: self)
    var isHoldingShape: Bool { shapeHold.isHoldingShape }
    func configureShapeHold(enabled: Bool) { shapeHold.setEnabled(enabled) }
    var teacherSelectionRecognizer: NoviTeacherLassoRecognizer?
    var noviInkData = Data()
    var onNoviInkDataChanged: ((Data) -> Void)?
    private var lastMigratedLegacyInkData: Data?

    /// The old custom Pen is permanently inactive. Draw-and-hold therefore follows
    /// the native PencilKit replacement path as well.
    var isNoviPenActive: Bool { false }

    func configureInkingPipeline(_ configuration: NoviInkPipelineConfiguration) {
        // Native PencilKit owns every live tool, including the ordinary pen.
        // This hard reset also repairs canvases opened after the experimental builds
        // that disabled PencilKit's drawing recognizer.
        if !drawingGestureRecognizer.isEnabled {
            drawingGestureRecognizer.isEnabled = true
        }
        isDrawingEnabled = true
    }

    /// No camera bridge is required: PencilKit owns input, zoom and rendering in the
    /// same coordinate system, which eliminates the former offset/double-transform bug.
    func synchronizeNoviInkCamera() {}

    var noviInkDocumentBounds: CGRect? {
        let document = NoviInkPersistence.decode(noviInkData)
        guard let first = document.strokes.first else { return nil }
        return document.strokes.dropFirst().reduce(first.bounds.cgRect) { partial, stroke in
            partial.union(stroke.bounds.cgRect)
        }
    }

    func undoNoviInk() { undoManager?.undo() }
    func redoNoviInk() { undoManager?.redo() }

    func straightenLastNoviStroke(from start: CGPoint, to end: CGPoint) {
        // Kept only for source compatibility. Native draw-and-hold is handled by
        // NoviPaperHost using the committed PKStroke's own coordinates.
    }

    /// Converts strokes made by the short-lived custom renderer to native PKStroke
    /// objects. This is a one-time compatibility bridge; all new ink is PKDrawing.
    ///
    /// Returns true when at least one legacy stroke was migrated.
    @discardableResult
    func migrateLegacyNoviInkIntoPencilKitIfNeeded() -> Bool {
        guard !noviInkData.isEmpty else { return false }
        if lastMigratedLegacyInkData == noviInkData {
            noviInkData = Data()
            onNoviInkDataChanged?(Data())
            return false
        }
        let legacyData = noviInkData
        let document = NoviInkPersistence.decode(legacyData)
        guard !document.strokes.isEmpty else {
            noviInkData = Data()
            onNoviInkDataChanged?(Data())
            return false
        }

        var native = drawing.strokes
        native.reserveCapacity(native.count + document.strokes.count)
        var migrated = 0

        for stroke in document.strokes {
            let samples = stroke.actualSamples.filter { $0.kind != .predicted }
            guard let first = samples.first else { continue }

            let config = stroke.configuration
            let red = CGFloat(max(0, min(1, config.colorRGBA.x)))
            let green = CGFloat(max(0, min(1, config.colorRGBA.y)))
            let blue = CGFloat(max(0, min(1, config.colorRGBA.z)))
            let alpha = CGFloat(max(0, min(1, config.colorRGBA.w)))
            let color = UIColor(red: red, green: green, blue: blue, alpha: alpha)

            let inkType: PKInkingTool.InkType
            switch config.style {
            case .ball: inkType = .monoline
            case .fountain: inkType = .fountainPen
            case .brush: inkType = .pen
            }

            let baseWidth = CGFloat(max(0.25, config.baseWidth))
            let firstTime = first.timestamp
            var points: [PKStrokePoint] = []
            points.reserveCapacity(max(2, samples.count))

            for sample in samples {
                let pressure = CGFloat(max(0, min(1, sample.pressure)))
                let widthScale: CGFloat
                if config.style == .ball || config.pressureSensitivity <= 0.001 {
                    widthScale = 1
                } else {
                    widthScale = 0.72 + pressure * CGFloat(0.62 * config.pressureSensitivity)
                }
                // Programmatically constructed PencilKit strokes need a point size
                // large enough to render consistently; live native strokes do not use
                // this compatibility value.
                let width = max(3.0, baseWidth * widthScale * 3.6)
                points.append(
                    PKStrokePoint(
                        location: CGPoint(x: CGFloat(sample.position.x), y: CGFloat(sample.position.y)),
                        timeOffset: max(0, sample.timestamp - firstTime),
                        size: CGSize(width: width, height: width),
                        opacity: 1,
                        force: pressure,
                        azimuth: CGFloat(sample.azimuth),
                        altitude: CGFloat(sample.altitude)
                    )
                )
            }

            // PencilKit expects a drawable path. Preserve tap/dot strokes by creating
            // a nearly coincident second sample rather than dropping them.
            if points.count == 1, let p = points.first {
                points.append(
                    PKStrokePoint(
                        location: CGPoint(x: p.location.x + 0.01, y: p.location.y),
                        timeOffset: p.timeOffset + 0.01,
                        size: p.size,
                        opacity: p.opacity,
                        force: p.force,
                        azimuth: p.azimuth,
                        altitude: p.altitude
                    )
                )
            }

            guard points.count >= 2 else { continue }
            let path = PKStrokePath(controlPoints: points, creationDate: Date())
            native.append(PKStroke(ink: PKInk(inkType, color: color), path: path))
            migrated += 1
        }

        if migrated > 0 {
            drawing = PKDrawing(strokes: native)
        }

        // Clear the compatibility payload regardless: it must never be rendered beside
        // PencilKit again. Remember the source bytes so a SwiftUI update carrying the
        // pre-migration value cannot import the same strokes a second time.
        lastMigratedLegacyInkData = legacyData
        noviInkData = Data()
        onNoviInkDataChanged?(Data())
        return migrated > 0
    }
}
