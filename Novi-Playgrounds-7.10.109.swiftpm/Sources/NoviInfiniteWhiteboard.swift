import SwiftUI
@preconcurrency import UIKit
@preconcurrency import PencilKit

/// Infinite Whiteboard built around PencilKit's own scroll/zoom system.
/// The PKCanvasView always stays viewport-sized; only its logical contentSize is large.
/// Pan/zoom therefore move a camera over stable world coordinates instead of rewriting
/// every stroke on every gesture frame.
struct NoviInfiniteWhiteboardCanvas: UIViewRepresentable {
    let template: PaperTemplate
    let drawingData: Data
    let noviInkData: Data
    let visuals: [NoviWhiteboardVisual]
    let zoomScale: Double?
    let offsetX: Double?
    let offsetY: Double?
    @ObservedObject var inkController: NoviInkController
    let onDrawingChanged: (Data) -> Void
    let onNoviInkChanged: (Data) -> Void
    let onVisualsChanged: ([NoviWhiteboardVisual]) -> Void
    let onViewportChanged: (Double, Double, Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onDrawingChanged: onDrawingChanged,
            onVisualsChanged: onVisualsChanged,
            onViewportChanged: onViewportChanged
        )
    }

    func makeUIView(context: Context) -> NoviInfiniteWhiteboardHost {
        let host = NoviInfiniteWhiteboardHost()
        context.coordinator.host = host
        host.inkController = inkController
        host.canvas.configureShapeHold(enabled: inkController.drawAndHoldEnabled && inkController.selectedTool.isInking)
        host.canvas.delegate = context.coordinator
        host.onScribbleDrawingChanged = { [weak host, weak coordinator = context.coordinator] in
            guard let host else { return }
            coordinator?.canvasViewDrawingDidChange(host.canvas)
        }
        host.setTemplate(template)

        let drawing = (try? PKDrawing(data: drawingData)) ?? PKDrawing()
        host.canvas.onNoviInkDataChanged = onNoviInkChanged
        let migrated = host.setInitialContent(drawing: drawing, visuals: visuals)
        host.canvas.noviInkData = noviInkData
        let migratedLegacyInk = host.canvas.migrateLegacyNoviInkIntoPencilKitIfNeeded()
        host.setInitialViewport(
            zoomScale: zoomScale,
            offsetX: offsetX,
            offsetY: offsetY
        )

        if migrated || migratedLegacyInk {
            DispatchQueue.main.async {
                context.coordinator.persist(
                    drawingData: host.canvas.drawing.dataRepresentation(),
                    visuals: host.visuals
                )
            }
        }

        DispatchQueue.main.async {
            inkController.attach(host.canvas)
        }
        return host
    }

    func updateUIView(
        _ host: NoviInfiniteWhiteboardHost,
        context: Context
    ) {
        context.coordinator.onDrawingChanged = onDrawingChanged
        host.canvas.onNoviInkDataChanged = onNoviInkChanged
        if host.canvas.noviInkData != noviInkData {
            host.canvas.noviInkData = noviInkData
            if host.canvas.migrateLegacyNoviInkIntoPencilKitIfNeeded() {
                onDrawingChanged(host.canvas.drawing.dataRepresentation())
            }
        }
        context.coordinator.onVisualsChanged = onVisualsChanged
        context.coordinator.onViewportChanged = onViewportChanged
        context.coordinator.host = host
        host.inkController = inkController
        host.canvas.configureShapeHold(enabled: inkController.drawAndHoldEnabled && inkController.selectedTool.isInking)
        host.setTemplate(template)
        host.updateVisualsFromStore(visuals)

        if host.window != nil {
            inkController.attach(host.canvas)
        }
    }

    static func dismantleUIView(
        _ host: NoviInfiniteWhiteboardHost,
        coordinator: Coordinator
    ) {
        host.onScribbleDrawingChanged = nil
        coordinator.flush(host)
        host.inkController?.detach(host.canvas)
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var onDrawingChanged: (Data) -> Void
        var onVisualsChanged: ([NoviWhiteboardVisual]) -> Void
        var onViewportChanged: (Double, Double, Double) -> Void
        weak var host: NoviInfiniteWhiteboardHost?
        private var saveWork: DispatchWorkItem?
        private let persistenceQueue = DispatchQueue(label: "com.novi.whiteboard-ink-persistence", qos: .userInitiated)
        private var persistenceGeneration = 0
        private var deliveredGeneration = 0
        private var strokeIsActive = false

        init(
            onDrawingChanged: @escaping (Data) -> Void,
            onVisualsChanged: @escaping ([NoviWhiteboardVisual]) -> Void,
            onViewportChanged: @escaping (Double, Double, Double) -> Void
        ) {
            self.onDrawingChanged = onDrawingChanged
            self.onVisualsChanged = onVisualsChanged
            self.onViewportChanged = onViewportChanged
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !strokeIsActive else { return }
            host?.applyPendingScribble()
            saveWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak canvasView] in
                guard let self, let canvasView else { return }
                self.persistDrawingSnapshot(canvasView.drawing)
            }
            saveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.70, execute: work)
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            strokeIsActive = true
            host?.pencilStrokeActive = true
            saveWork?.cancel()
            canvasView.panGestureRecognizer.isEnabled = false
            canvasView.pinchGestureRecognizer?.isEnabled = false
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            strokeIsActive = false
            host?.pencilStrokeActive = false
            host?.applyPendingScribble()
            canvasView.panGestureRecognizer.isEnabled = true
            canvasView.pinchGestureRecognizer?.isEnabled = true
            persistDrawingSnapshot(canvasView.drawing)
        }

        private func persistDrawingSnapshot(_ drawing: PKDrawing) {
            persistenceGeneration += 1
            let generation = persistenceGeneration
            persistenceQueue.async { [weak self] in
                let data = drawing.dataRepresentation()
                DispatchQueue.main.async {
                    guard let self, generation > self.deliveredGeneration else { return }
                    self.deliveredGeneration = generation
                    self.onDrawingChanged(data)
                }
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            host?.viewportDidChange()
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            host?.viewportDidChange()
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate, let host { persistViewport(from: host) }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            if let host { persistViewport(from: host) }
        }

        func scrollViewDidEndZooming(
            _ scrollView: UIScrollView,
            with view: UIView?,
            atScale scale: CGFloat
        ) {
            host?.viewportDidChange()
            if let host { persistViewport(from: host) }
        }

        func persist(drawingData: Data, visuals: [NoviWhiteboardVisual]) {
            saveWork?.cancel()
            saveWork = nil
            onDrawingChanged(drawingData)
            onVisualsChanged(visuals)
        }

        func persistViewport(from host: NoviInfiniteWhiteboardHost) {
            let viewport = host.viewportState
            onViewportChanged(Double(viewport.zoom), Double(viewport.offset.x), Double(viewport.offset.y))
        }

        func flush(_ host: NoviInfiniteWhiteboardHost) {
            saveWork?.cancel()
            saveWork = nil
            onDrawingChanged(host.canvas.drawing.dataRepresentation())
            onVisualsChanged(host.visuals)
            persistViewport(from: host)
        }
    }
}

final class NoviInfiniteWhiteboardHost: UIView, UIPencilInteractionDelegate {
    static let worldSize = CGSize(width: 12_000, height: 12_000)
    static let worldCentre = CGPoint(x: 6_000, y: 6_000)

    let backgroundView = NoviInfiniteWhiteboardBackgroundView()
    let visualContainer = UIView()
    let canvas = NoviPipelineCanvas(frame: .zero)

    weak var inkController: NoviInkController?

    private(set) var visuals: [NoviWhiteboardVisual] = []
    private var visualViews: [UUID: UIImageView] = [:]
    private let pencilInteraction = UIPencilInteraction()
    private var didPrepareInitialContent = false
    private var didPositionInitialViewport = false
    private var requestedInitialZoom: CGFloat?
    private var requestedInitialOffset: CGPoint?
    private var lastBoundsSize: CGSize = .zero
    private var awaitingMigratedVisualSync = false

    private let scribbleGesture = NoviScribbleGesture(target: nil, action: nil)
    private var pendingScribble: (area: CGRect, started: Date)?
    private var applyingScribble = false
    var pencilStrokeActive = false
    var onScribbleDrawingChanged: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        backgroundColor = .white
        clipsToBounds = true

        backgroundView.isUserInteractionEnabled = false
        addSubview(backgroundView)

        visualContainer.backgroundColor = .clear
        visualContainer.isUserInteractionEnabled = false
        addSubview(visualContainer)

        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .pencilOnly
        canvas.isScrollEnabled = true
        canvas.alwaysBounceHorizontal = false
        canvas.alwaysBounceVertical = false
        canvas.bounces = false
        canvas.bouncesZoom = false
        canvas.minimumZoomScale = 0.075
        canvas.maximumZoomScale = 8.0
        canvas.zoomScale = 1.0
        canvas.contentSize = Self.worldSize
        canvas.decelerationRate = .fast
        canvas.panGestureRecognizer.minimumNumberOfTouches = 1
        canvas.panGestureRecognizer.maximumNumberOfTouches = 1
        // Whiteboard navigation is finger-only. Apple Pencil belongs exclusively
        // to NoviInk while Pen is selected, preventing a pan recognizer from adding
        // latency or competing with the stroke gesture.
        canvas.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        canvas.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3.8)
        addSubview(canvas)
        scribbleGesture.enabledForTool = { [weak self] in
            self?.inkController?.selectedTool == .pen
                && self?.inkController?.scribbleToEraseEnabled == true
        }
        scribbleGesture.began = { [weak self] in self?.pendingScribble = nil }
        scribbleGesture.candidate = { [weak self] area, started in
            guard let self else { return }
            self.pendingScribble = (area, started)
            DispatchQueue.main.async { [weak self] in self?.applyPendingScribble() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.applyPendingScribble() }
        }
        canvas.addGestureRecognizer(scribbleGesture)

        pencilInteraction.delegate = self
        addInteraction(pencilInteraction)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        backgroundView.frame = bounds
        visualContainer.frame = bounds
        canvas.frame = bounds

        let fitMinimum = max(
            0.08,
            max(
                bounds.width / Self.worldSize.width,
                bounds.height / Self.worldSize.height
            )
        )
        canvas.minimumZoomScale = min(1, fitMinimum)

        if lastBoundsSize != bounds.size {
            lastBoundsSize = bounds.size
            if !didPositionInitialViewport, bounds.width > 50, bounds.height > 50 {
                positionInitialViewport()
                didPositionInitialViewport = true
            }
            viewportDidChange()
        }
    }

    var viewportState: (zoom: CGFloat, offset: CGPoint) {
        (canvas.zoomScale, canvas.contentOffset)
    }

    func applyPendingScribble() {
        if canvas.isHoldingShape { pendingScribble = nil; return }
        guard !pencilStrokeActive, !applyingScribble,
              inkController?.selectedTool == .pen,
              inkController?.scribbleToEraseEnabled == true,
              let pending = pendingScribble,
              let erased = NoviScribbleErase.eraseCommitted(canvas.drawing, area: pending.area, started: pending.started) else { return }
        pendingScribble = nil
        applyingScribble = true
        let original = PKDrawing(strokes: Array(canvas.drawing.strokes.dropLast()))
        canvas.undoManager?.registerUndo(withTarget: self) { host in host.restoreScribbleDrawing(original) }
        canvas.drawing = erased
        applyingScribble = false
        onScribbleDrawingChanged?()
    }

    private func restoreScribbleDrawing(_ drawing: PKDrawing) {
        let current = canvas.drawing
        canvas.undoManager?.registerUndo(withTarget: self) { host in host.restoreScribbleDrawing(current) }
        canvas.drawing = drawing
        onScribbleDrawingChanged?()
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        inkController?.togglePenEraser()
    }

    func setInitialViewport(zoomScale: Double?, offsetX: Double?, offsetY: Double?) {
        if let zoomScale, zoomScale.isFinite {
            requestedInitialZoom = CGFloat(max(0.075, min(8.0, zoomScale)))
        }
        if let offsetX, let offsetY, offsetX.isFinite, offsetY.isFinite {
            requestedInitialOffset = CGPoint(x: offsetX, y: offsetY)
        }
        setNeedsLayout()
    }

    func setTemplate(_ template: PaperTemplate) {
        backgroundView.template = template
    }

    /// Migrates only whiteboards that still live in the old viewport-sized coordinate
    /// system. Already-world-sized whiteboards (including the former 12k format) are left
    /// untouched. The migration happens once, never during normal pan/zoom.
    @discardableResult
    func setInitialContent(drawing: PKDrawing, visuals incomingVisuals: [NoviWhiteboardVisual]) -> Bool {
        guard !didPrepareInitialContent else { return false }
        didPrepareInitialContent = true

        var migratedDrawing = drawing
        var migratedVisuals = incomingVisuals

        var combinedBounds: CGRect?
        if !drawing.strokes.isEmpty, !drawing.bounds.isNull {
            combinedBounds = drawing.bounds
        }
        for visual in incomingVisuals {
            combinedBounds = combinedBounds?.union(visual.frame) ?? visual.frame
        }

        var didMigrate = false
        if let bounds = combinedBounds,
           !bounds.isNull,
           bounds.width > 1,
           bounds.height > 1 {
            let centralWorld = CGRect(x: 2_500, y: 2_500, width: 7_000, height: 7_000)
            if !bounds.intersects(centralWorld) {
                let dx = Self.worldCentre.x - bounds.midX
                let dy = Self.worldCentre.y - bounds.midY
                let transform = CGAffineTransform(translationX: dx, y: dy)
                if !migratedDrawing.strokes.isEmpty {
                    migratedDrawing.transform(using: transform)
                }
                for index in migratedVisuals.indices {
                    var visual = migratedVisuals[index]
                    visual.apply(visual.frame.applying(transform))
                    migratedVisuals[index] = visual
                }
                didMigrate = true
            }
        }

        canvas.drawing = migratedDrawing
        setVisuals(migratedVisuals)
        awaitingMigratedVisualSync = didMigrate && migratedVisuals != incomingVisuals
        setNeedsLayout()
        return didMigrate
    }

    func setVisuals(_ newVisuals: [NoviWhiteboardVisual]) {
        guard newVisuals != visuals else {
            layoutVisualsForViewport()
            return
        }
        visuals = newVisuals

        let incoming = Set(newVisuals.map(\.id))
        let staleIDs = visualViews.keys.filter { !incoming.contains($0) }
        for id in staleIDs {
            visualViews[id]?.removeFromSuperview()
            visualViews.removeValue(forKey: id)
        }

        for visual in newVisuals {
            let view: UIImageView
            if let existing = visualViews[visual.id] {
                view = existing
            } else {
                let created = UIImageView()
                created.contentMode = .scaleAspectFit
                created.clipsToBounds = true
                created.backgroundColor = .white
                created.layer.cornerRadius = 14
                created.layer.borderWidth = 1
                created.layer.borderColor = UIColor.black.withAlphaComponent(0.12).cgColor
                created.layer.shadowColor = UIColor.black.cgColor
                created.layer.shadowOpacity = 0.15
                created.layer.shadowRadius = 8
                created.layer.shadowOffset = CGSize(width: 0, height: 4)
                visualContainer.addSubview(created)
                visualViews[visual.id] = created
                view = created
            }
            view.image = UIImage(data: visual.imageData)
        }

        layoutVisualsForViewport()
    }

    func updateVisualsFromStore(_ newVisuals: [NoviWhiteboardVisual]) {
        if awaitingMigratedVisualSync {
            if newVisuals == visuals {
                awaitingMigratedVisualSync = false
            } else {
                return
            }
        }
        setVisuals(newVisuals)
    }

    func viewportDidChange() {
        canvas.synchronizeNoviInkCamera()
        let scale = max(canvas.zoomScale, 0.0001)
        backgroundView.worldScale = scale
        backgroundView.worldOffset = CGPoint(
            x: -canvas.contentOffset.x,
            y: -canvas.contentOffset.y
        )
        backgroundView.setNeedsDisplay()
        layoutVisualsForViewport()
    }

    private func positionInitialViewport() {
        let zoom = requestedInitialZoom ?? 1.0
        canvas.setZoomScale(zoom, animated: false)

        if let requestedInitialOffset {
            canvas.setContentOffset(clampedOffset(requestedInitialOffset), animated: false)
            return
        }

        let target: CGPoint
        // New NoviMetal strokes are persisted separately from legacy PKDrawing.
        // A whiteboard containing only new ink must reopen around that ink rather
        // than jumping back to the empty world centre.
        if let noviBounds = canvas.noviInkDocumentBounds, !noviBounds.isNull {
            target = CGPoint(x: noviBounds.midX, y: noviBounds.midY)
        } else if !canvas.drawing.strokes.isEmpty, !canvas.drawing.bounds.isNull {
            target = CGPoint(x: canvas.drawing.bounds.midX, y: canvas.drawing.bounds.midY)
        } else if let first = visuals.first {
            let union = visuals.dropFirst().reduce(first.frame) { $0.union($1.frame) }
            target = CGPoint(x: union.midX, y: union.midY)
        } else {
            target = Self.worldCentre
        }

        let scale = max(canvas.zoomScale, 0.0001)
        let desired = CGPoint(
            x: target.x * scale - bounds.width / 2,
            y: target.y * scale - bounds.height / 2
        )
        canvas.setContentOffset(clampedOffset(desired), animated: false)
    }

    private func clampedOffset(_ point: CGPoint) -> CGPoint {
        let maxX = max(0, Self.worldSize.width * canvas.zoomScale - bounds.width)
        let maxY = max(0, Self.worldSize.height * canvas.zoomScale - bounds.height)
        return CGPoint(
            x: max(0, min(maxX, point.x)),
            y: max(0, min(maxY, point.y))
        )
    }

    private func layoutVisualsForViewport() {
        let scale = max(canvas.zoomScale, 0.0001)
        let offset = canvas.contentOffset
        for visual in visuals {
            guard let view = visualViews[visual.id] else { continue }
            view.frame = CGRect(
                x: visual.frame.minX * scale - offset.x,
                y: visual.frame.minY * scale - offset.y,
                width: visual.frame.width * scale,
                height: visual.frame.height * scale
            )
        }
    }
}

final class NoviInfiniteWhiteboardBackgroundView: UIView {
    var template: PaperTemplate = .blank {
        didSet { setNeedsDisplay() }
    }

    var worldScale: CGFloat = 1
    var worldOffset: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        isOpaque = true
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        UIColor.white.setFill()
        ctx.fill(rect)

        switch template {
        case .blank:
            return

        case .ruled:
            drawLines(ctx: ctx, rect: rect, baseSpacing: 38, horizontal: true, vertical: false, alpha: 0.34)

        case .grid:
            drawLines(ctx: ctx, rect: rect, baseSpacing: 38, horizontal: true, vertical: true, alpha: 0.30)

        case .dotted:
            drawDots(ctx: ctx, rect: rect, baseSpacing: 30)

        case .cornell:
            drawLines(ctx: ctx, rect: rect, baseSpacing: 38, horizontal: true, vertical: false, alpha: 0.34)
        }
    }

    private func drawLines(
        ctx: CGContext,
        rect: CGRect,
        baseSpacing: CGFloat,
        horizontal: Bool,
        vertical: Bool,
        alpha: CGFloat
    ) {
        let spacing = displaySpacing(base: baseSpacing)
        UIColor.systemGray.withAlphaComponent(alpha).setStroke()
        ctx.setLineWidth(1)

        if vertical {
            var x = firstLine(offset: worldOffset.x, spacing: spacing, minimum: rect.minX)
            while x <= rect.maxX + spacing {
                ctx.move(to: CGPoint(x: x, y: rect.minY))
                ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
                x += spacing
            }
        }

        if horizontal {
            var y = firstLine(offset: worldOffset.y, spacing: spacing, minimum: rect.minY)
            while y <= rect.maxY + spacing {
                ctx.move(to: CGPoint(x: rect.minX, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += spacing
            }
        }

        ctx.strokePath()
    }

    private func drawDots(ctx: CGContext, rect: CGRect, baseSpacing: CGFloat) {
        let spacing = displaySpacing(base: baseSpacing)
        UIColor.systemGray.withAlphaComponent(0.42).setFill()
        let radius = max(0.85, min(1.2, worldScale))

        var x = firstLine(offset: worldOffset.x, spacing: spacing, minimum: rect.minX)
        while x <= rect.maxX + spacing {
            var y = firstLine(offset: worldOffset.y, spacing: spacing, minimum: rect.minY)
            while y <= rect.maxY + spacing {
                ctx.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                y += spacing
            }
            x += spacing
        }
    }

    private func displaySpacing(base: CGFloat) -> CGFloat {
        let raw = max(1, base * worldScale)
        // Smooth lower bound: unlike the former 2x/3x LOD jumps, this function is
        // continuous while pinching, so ruled/grid/dotted paper does not visibly pop.
        return sqrt(raw * raw + 144)
    }

    private func firstLine(offset: CGFloat, spacing: CGFloat, minimum: CGFloat) -> CGFloat {
        let phase = offset.truncatingRemainder(dividingBy: spacing)
        let normalized = phase >= 0 ? phase : phase + spacing
        return minimum - minimum.truncatingRemainder(dividingBy: spacing) + normalized - spacing
    }
}
