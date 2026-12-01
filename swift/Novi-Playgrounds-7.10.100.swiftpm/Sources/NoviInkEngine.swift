import UIKit
import PencilKit

/// Novi's production ordinary-Pen engine.
///
/// Design invariants:
/// - one Apple Pencil recognizer
/// - one live Metal mesh
/// - predicted samples are temporary and never persisted
/// - PencilKit is display/navigation only while Novi Pen is active
/// - no JSON encoding or PKDrawing mutation on the Pencil movement path
final class NoviInkEngine {
    private weak var canvas: PKCanvasView?
    private let metal = NoviMetalInkView()
    private let collector = NoviPencilInputCollector()
    private let pencilRecognizer = NoviPencilStrokeGestureRecognizer(target: nil, action: nil)

    private var document = NoviInkDocument()
    private var actual: [NoviRawInkSample] = []
    private var predicted: [NoviRawInkSample] = []
    private var activeConfiguration = NoviPenConfiguration.everyday
    private var redoStrokes: [NoviStroke] = []
    private var legacyStrokeCountAtBegin = 0
    private var callbacksInstalled = false

    private let persistenceQueue = DispatchQueue(label: "com.novi.ink.persistence.v2", qos: .utility)
    private var persistenceGeneration: UInt64 = 0
    private var deliveredPersistenceGeneration: UInt64 = 0

    private(set) var diagnostics = NoviInkDiagnostics()
    var onDocumentChanged: ((Data) -> Void)?

    init(canvas: PKCanvasView) {
        self.canvas = canvas
    }

    func installIfNeeded() {
        guard let canvas, let parent = canvas.superview else { return }

        let changedParent = metal.superview !== parent
        if changedParent {
            metal.removeFromSuperview()
        }
        parent.insertSubview(metal, aboveSubview: canvas)
        metal.frame = canvas.frame
        metal.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        if pencilRecognizer.view !== canvas {
            pencilRecognizer.view?.removeGestureRecognizer(pencilRecognizer)
            canvas.addGestureRecognizer(pencilRecognizer)
            // Defensive ordering in addition to isDrawingEnabled=false. If an OS
            // version internally revives PencilKit's writer, it still has to wait
            // for Novi's Pencil recognizer to fail. For Pencil, Novi does not fail.
            canvas.drawingGestureRecognizer.require(toFail: pencilRecognizer)
        }

        if !callbacksInstalled {
            callbacksInstalled = true
            pencilRecognizer.onBegan = { [weak self] touch, event in
                self?.begin(touch: touch, event: event)
            }
            pencilRecognizer.onMoved = { [weak self] touch, event in
                self?.move(touch: touch, event: event)
            }
            pencilRecognizer.onEnded = { [weak self] touch, event in
                self?.end(touch: touch, event: event)
            }
            pencilRecognizer.onCancelled = { [weak self] in
                self?.cancel()
            }
        }

        if changedParent { metal.setDocument(document) }
        metal.setCamera(zoom: canvas.zoomScale, offset: canvas.contentOffset)
    }

    func setInputEnabled(_ enabled: Bool, configuration: NoviPenConfiguration) {
        activeConfiguration = configuration
        installIfNeeded()
        if pencilRecognizer.isEnabled != enabled {
            pencilRecognizer.isEnabled = enabled
        }
        if !enabled { cancel() }
    }

    func setDocumentData(_ data: Data) {
        document = NoviInkPersistence.decode(data)
        redoStrokes.removeAll(keepingCapacity: true)
        metal.setDocument(document)
    }

    func synchronizeCamera() {
        guard let canvas else { return }
        installIfNeeded()
        metal.frame = canvas.frame
        metal.setCamera(zoom: canvas.zoomScale, offset: canvas.contentOffset)
    }

    func begin(touch: UITouch, event: UIEvent?) {
        guard pencilRecognizer.isEnabled, let canvas else { return }
        installIfNeeded()
        collector.resetStroke()
        actual.removeAll(keepingCapacity: true)
        predicted.removeAll(keepingCapacity: true)
        legacyStrokeCountAtBegin = canvas.drawing.strokes.count

        appendActual(collector.actual(for: touch, event: event, in: canvas, pagePoint: pagePoint))
        predicted = boundedPredictions(
            collector.predicted(for: touch, event: event, in: canvas, pagePoint: pagePoint)
        )
        rebuildActive()
    }

    func move(touch: UITouch, event: UIEvent?) {
        guard pencilRecognizer.isEnabled, let canvas else { return }
        // UIKit predictions are disposable: every real event invalidates the old tail.
        predicted.removeAll(keepingCapacity: true)
        appendActual(collector.actual(for: touch, event: event, in: canvas, pagePoint: pagePoint))
        predicted = boundedPredictions(
            collector.predicted(for: touch, event: event, in: canvas, pagePoint: pagePoint)
        )
        rebuildActive()
    }

    func end(touch: UITouch, event: UIEvent?) {
        guard pencilRecognizer.isEnabled, let canvas else { return }
        predicted.removeAll(keepingCapacity: true)
        appendActual(collector.actual(for: touch, event: event, in: canvas, pagePoint: pagePoint))

        guard let stroke = NoviStrokeFinalizer.finalize(
            actual,
            configuration: activeConfiguration,
            proofMode: NoviInkDebug.proofMode
        ) else {
            cancel()
            removeUnexpectedLegacyStroke(afterExpectedCount: legacyStrokeCountAtBegin)
            return
        }

        document.strokes.append(stroke)
        redoStrokes.removeAll(keepingCapacity: true)
        metal.finishActiveStroke(stroke)
        diagnostics.renderedFrameCount = metal.renderedFrameCount
        publishDocumentChange()

        actual.removeAll(keepingCapacity: true)
        predicted.removeAll(keepingCapacity: true)
        removeUnexpectedLegacyStroke(afterExpectedCount: legacyStrokeCountAtBegin)
    }

    func cancel() {
        actual.removeAll(keepingCapacity: true)
        predicted.removeAll(keepingCapacity: true)
        metal.clearActive()
    }

    func undo() {
        guard let removed = document.strokes.popLast() else { return }
        redoStrokes.append(removed)
        metal.setDocument(document)
        publishDocumentChange()
    }

    func redo() {
        guard let restored = redoStrokes.popLast() else { return }
        document.strokes.append(restored)
        metal.setDocument(document)
        publishDocumentChange()
    }

    func straightenLastStroke(fromViewPoint start: CGPoint, toViewPoint end: CGPoint) {
        guard !document.strokes.isEmpty else { return }
        let a = pagePoint(start)
        let b = pagePoint(end)
        let delta = SIMD2<Float>(Float(b.x - a.x), Float(b.y - a.y))
        guard NoviInkGeometry.length(delta) >= 2 else { return }

        let previous = document.strokes.removeLast()
        let configuration = previous.configuration
        let midpoint = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
        let t0 = previous.actualSamples.first?.timestamp ?? 0
        let meanPressure: Float = {
            guard !previous.actualSamples.isEmpty else { return 0.5 }
            let sum = previous.actualSamples.reduce(Float(0)) { $0 + $1.pressure }
            return max(0.05, sum / Float(previous.actualSamples.count))
        }()
        let altitude = previous.actualSamples.last?.altitude ?? Float.pi / 2
        let azimuth = previous.actualSamples.last?.azimuth ?? 0
        let roll = previous.actualSamples.last?.roll

        let points = [a, midpoint, b]
        let raw = points.enumerated().map { index, point in
            NoviRawInkSample(
                sequence: UInt64(index + 1),
                timestamp: t0 + Double(index) * 0.05,
                position: SIMD2(Float(point.x), Float(point.y)),
                pressure: meanPressure,
                altitude: altitude,
                azimuth: azimuth,
                roll: roll,
                kind: .actual,
                estimatedPropertiesMask: 0,
                confidence: 1
            )
        }

        if let straight = NoviStrokeFinalizer.finalize(raw, configuration: configuration) {
            document.strokes.append(straight)
        } else {
            document.strokes.append(previous)
        }
        redoStrokes.removeAll(keepingCapacity: true)
        metal.setDocument(document)
        publishDocumentChange()
    }

    func eraseWholeStroke(atPagePoint point: CGPoint) {
        let p = SIMD2<Float>(Float(point.x), Float(point.y))
        guard let index = document.strokes.lastIndex(where: { stroke in
            let padding = max(2, stroke.configuration.baseWidth * 2)
            return p.x >= stroke.bounds.x - padding &&
                p.x <= stroke.bounds.x + stroke.bounds.width + padding &&
                p.y >= stroke.bounds.y - padding &&
                p.y <= stroke.bounds.y + stroke.bounds.height + padding
        }) else { return }
        document.strokes.remove(at: index)
        redoStrokes.removeAll(keepingCapacity: true)
        metal.setDocument(document)
        publishDocumentChange()
    }

    private func pagePoint(_ location: CGPoint) -> CGPoint {
        guard let canvas else { return location }
        let scale = max(canvas.zoomScale, 0.0001)
        return CGPoint(
            x: (location.x + canvas.contentOffset.x) / scale,
            y: (location.y + canvas.contentOffset.y) / scale
        )
    }

    private func appendActual(_ incoming: [NoviRawInkSample]) {
        for sample in incoming {
            if let last = actual.last {
                // CoalescedTouches includes the current event touch. Timestamp-first
                // dedup prevents one UIKit sample from entering the stroke twice.
                guard sample.timestamp > last.timestamp + 0.000_000_5 else { continue }
                let distance = NoviInkGeometry.length(sample.position - last.position)
                if distance < 0.003, sample.timestamp - last.timestamp < 1.0 / 360.0 {
                    continue
                }
            }
            actual.append(sample)
        }
        diagnostics.inputSampleCount = actual.count
        diagnostics.coalescedSampleCount = actual.reduce(into: 0) { count, sample in
            if sample.kind == .coalesced { count += 1 }
        }
    }

    private func boundedPredictions(_ candidates: [NoviRawInkSample]) -> [NoviRawInkSample] {
        guard let lastActual = actual.last, let canvas else { return [] }
        let maxTailInViewPoints: Float = 9.0
        let maxTailInPagePoints = maxTailInViewPoints / Float(max(canvas.zoomScale, 0.0001))
        var output: [NoviRawInkSample] = []
        output.reserveCapacity(min(3, candidates.count))

        var previous = lastActual.position
        var accumulated: Float = 0
        for candidate in candidates.prefix(3) {
            guard candidate.timestamp > lastActual.timestamp else { continue }
            let segment = NoviInkGeometry.length(candidate.position - previous)
            if accumulated + segment > maxTailInPagePoints { break }
            output.append(candidate)
            accumulated += segment
            previous = candidate.position
        }
        return output
    }

    private func rebuildActive() {
        guard !actual.isEmpty else {
            metal.clearActive()
            return
        }

        // One mesh, one renderer. Prediction is appended to the same causal model,
        // so actual points are never drawn again by a separate predicted overlay.
        var displaySamples = actual
        displaySamples.append(contentsOf: predicted)
        let modelled = NoviStylusFilter.model(displaySamples, configuration: activeConfiguration)
        let reduced = NoviModelledSampleReducer.reduce(modelled, baseWidth: activeConfiguration.baseWidth)
        let knots = NoviBrushModel.knots(
            reduced,
            configuration: activeConfiguration,
            proofMode: NoviInkDebug.proofMode
        )

        let mesh: NoviStrokeMesh?
        if knots.count >= 2 {
            mesh = NoviStrokeTessellator.mesh(knots)
        } else if let only = displaySamples.first {
            let dot = NoviStrokeFinalizer.finalize([only], configuration: activeConfiguration)
            mesh = dot?.finalMesh
        } else {
            mesh = nil
        }

        diagnostics.predictedSampleCount = predicted.count
        diagnostics.generatedKnotCount = knots.count
        diagnostics.generatedVertexCount = mesh?.vertices.count ?? 0
        diagnostics.rendererID = .noviMetal
        metal.setActive(mesh: mesh, configuration: activeConfiguration)
    }

    private func publishDocumentChange() {
        persistenceGeneration &+= 1
        let generation = persistenceGeneration
        let snapshot = document
        persistenceQueue.async { [weak self] in
            let data = NoviInkPersistence.encode(snapshot)
            DispatchQueue.main.async { [weak self] in
                guard let self, generation >= self.deliveredPersistenceGeneration else { return }
                self.deliveredPersistenceGeneration = generation
                self.onDocumentChanged?(data)
            }
        }
    }

    private func removeUnexpectedLegacyStroke(afterExpectedCount expectedCount: Int) {
        guard let canvas else { return }
        DispatchQueue.main.async { [weak canvas] in
            guard let canvas else { return }
            let strokes = canvas.drawing.strokes
            guard strokes.count > expectedCount else { return }
            canvas.drawing = PKDrawing(strokes: Array(strokes.prefix(expectedCount)))
        }
    }
}
