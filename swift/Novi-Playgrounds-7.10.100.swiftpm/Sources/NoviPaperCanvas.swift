import SwiftUI
import PencilKit
import UIKit

// Notebook-only. The infinite whiteboard does not use this renderer.
enum NoviPaperMetrics {
    // Keep the calm ~31-line A4 rhythm, but separate the writing inset from the
    // template itself. Notes+ / Goodnotes-style ruled paper visually reaches the
    // paper edge; handwriting still starts at a comfortable inset.
    static func spacing(_ size: CGSize) -> CGFloat { min(size.width, size.height) / 22.5 }
    static func margin(_ size: CGSize) -> CGFloat { min(size.width, size.height) * 0.025 }
    static func fit(page: CGSize, viewport: CGSize) -> CGFloat {
        // Keep generous visible workspace around the notebook so the page floats
        // like the provided reference rather than filling almost the whole display.
        min(viewport.width * 0.84 / page.width, viewport.height * 0.92 / page.height)
    }
}

final class NoviPaperBackground: UIView {
    // A normal notebook page has only a few dozen rules. CATiledLayer was
    // needlessly expensive here and could visibly replace tiles while the
    // user pinched quickly. Keep the page as a tiny set of vector shape
    // layers instead: no tile churn, no seams, and the rules stay crisp while
    // Core Animation scales the page.
    private let ruleLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()
    private let marginLayer = CAShapeLayer()

    var template: PaperTemplate = .ruled {
        didSet {
            if oldValue != template { rebuildTemplate() }
        }
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(red: 1.0, green: 0.998, blue: 0.994, alpha: 1)
        layer.shouldRasterize = false

        // Use softer notebook ruling that stays legible while matching the
        // calmer, lighter reference page instead of reading as heavy dividers.
        ruleLayer.strokeColor = UIColor(white: 0.58, alpha: 0.52).cgColor
        ruleLayer.fillColor = nil
        ruleLayer.lineWidth = 1.0
        ruleLayer.lineCap = .butt
        ruleLayer.lineJoin = .miter
        ruleLayer.contentsScale = UIScreen.main.scale
        ruleLayer.shouldRasterize = false

        dotLayer.strokeColor = nil
        dotLayer.fillColor = UIColor(white: 0.58, alpha: 0.52).cgColor
        dotLayer.contentsScale = UIScreen.main.scale
        dotLayer.shouldRasterize = false

        marginLayer.strokeColor = UIColor(red: 0.85, green: 0.42, blue: 0.42, alpha: 0.34).cgColor
        marginLayer.fillColor = nil
        marginLayer.lineWidth = 1.0
        marginLayer.lineCap = .butt
        marginLayer.contentsScale = UIScreen.main.scale
        marginLayer.shouldRasterize = false

        layer.addSublayer(ruleLayer)
        layer.addSublayer(dotLayer)
        layer.addSublayer(marginLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        ruleLayer.frame = bounds
        dotLayer.frame = bounds
        marginLayer.frame = bounds
        rebuildTemplate()
    }

    private func rebuildTemplate() {
        guard bounds.width > 1, bounds.height > 1 else { return }

        let size = bounds.size
        let step = NoviPaperMetrics.spacing(size)
        let margin = NoviPaperMetrics.margin(size)
        let first: CGFloat = template == .ruled ? 0 : step
        let last: CGFloat = template == .ruled ? size.height : size.height - margin
        let ruleInset: CGFloat = template == .ruled ? 0 : min(6, margin * 0.2)
        let left = ruleInset
        let divider = size.width * 0.25
        let right = size.width - ruleInset
        let bottom = template == .cornell ? size.height - 3 * step : last
        let interval = template == .grid || template == .dotted ? step * 0.6 : step

        let rules = UIBezierPath()
        let dots = UIBezierPath()
        let marginPath = UIBezierPath()

        if template != .blank {
            for y in stride(from: first, through: bottom, by: interval) {
                if template == .dotted {
                    for x in stride(from: ruleInset, through: right, by: interval) {
                        dots.append(UIBezierPath(ovalIn: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4)))
                    }
                } else {
                    rules.move(to: CGPoint(x: left, y: y))
                    rules.addLine(to: CGPoint(x: right, y: y))
                }
            }

            if template == .grid {
                for x in stride(from: ruleInset, through: right, by: interval) {
                    rules.move(to: CGPoint(x: x, y: first))
                    rules.addLine(to: CGPoint(x: x, y: last))
                }
            }

            if template == .cornell {
                rules.move(to: CGPoint(x: left, y: bottom))
                rules.addLine(to: CGPoint(x: right, y: bottom))
                for y in stride(from: bottom + step, through: last, by: step) {
                    rules.move(to: CGPoint(x: left, y: y))
                    rules.addLine(to: CGPoint(x: right, y: y))
                }
                marginPath.move(to: CGPoint(x: divider, y: 0))
                marginPath.addLine(to: CGPoint(x: divider, y: bottom))
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ruleLayer.path = rules.cgPath
        dotLayer.path = dots.cgPath
        marginLayer.path = marginPath.cgPath
        CATransaction.commit()
    }

    /// Keep notebook rules visually crisp at every zoom level. The page itself is
    /// scaled by the surrounding PencilKit scroll view, so a fixed 1pt layer stroke
    /// becomes sub-pixel at fit-to-page zoom and looks alternately sharp/blurred.
    /// Counter-scale the rule width so it remains approximately one screen point.
    func updateForZoom(_ zoom: CGFloat) {
        let safeZoom = max(0.2, zoom)
        let logicalWidth = min(2.0, max(0.45, 1.0 / safeZoom))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ruleLayer.lineWidth = logicalWidth
        marginLayer.lineWidth = logicalWidth
        let screenScale = UIScreen.main.scale
        ruleLayer.contentsScale = screenScale * max(1, safeZoom)
        marginLayer.contentsScale = screenScale * max(1, safeZoom)
        dotLayer.contentsScale = screenScale * max(1, safeZoom)
        CATransaction.commit()
    }

    static func draw(_ template: PaperTemplate, size: CGSize, in context: CGContext) {
        let rect = CGRect(origin: .zero, size: size)
        context.setFillColor(UIColor(red: 1.0, green: 0.998, blue: 0.994, alpha: 1).cgColor)
        context.fill(rect)
        let step = NoviPaperMetrics.spacing(size)
        let margin = NoviPaperMetrics.margin(size)
        context.setStrokeColor(UIColor(white: 0.58, alpha: 0.52).cgColor)
        context.setFillColor(UIColor(white: 0.58, alpha: 0.52).cgColor)
        context.setLineWidth(1.0)
        guard template != .blank else { return }
        let first: CGFloat = template == .ruled ? 0 : step
        let last: CGFloat = template == .ruled ? size.height : size.height - margin
        let ruleInset: CGFloat = template == .ruled ? 0 : min(6, margin * 0.2)
        let left = ruleInset
        let divider = size.width * 0.25
        let right = size.width - ruleInset
        let bottom = template == .cornell ? size.height - 3 * step : last
        let interval = template == .grid || template == .dotted ? step * 0.6 : step
        for y in stride(from: first, through: bottom, by: interval) {
            if template == .dotted {
                for x in stride(from: ruleInset, through: right, by: interval) {
                    context.fillEllipse(in: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2))
                }
            } else {
                // Ruled lines intentionally bleed to the paper edges. The previous
                // 2.5% inset made the page look like a small card sitting inside paper.
                context.move(to: CGPoint(x: left, y: y))
                context.addLine(to: CGPoint(x: right, y: y))
            }
        }
        if template == .grid {
            for x in stride(from: ruleInset, through: right, by: interval) {
                context.move(to: CGPoint(x: x, y: first))
                context.addLine(to: CGPoint(x: x, y: last))
            }
        }
        if template == .cornell {
            context.move(to: CGPoint(x: left, y: bottom))
            context.addLine(to: CGPoint(x: right, y: bottom))
            for y in stride(from: bottom + step, through: last, by: step) {
                context.move(to: CGPoint(x: left, y: y))
                context.addLine(to: CGPoint(x: right, y: y))
            }
        }
        context.strokePath()
        if template == .cornell {
            context.setStrokeColor(UIColor(red: 0.85, green: 0.42, blue: 0.42, alpha: 0.34).cgColor)
            context.setLineWidth(1.0)
            context.move(to: CGPoint(x: divider, y: 0))
            context.addLine(to: CGPoint(x: divider, y: bottom))
            context.strokePath()
        }
    }
}

struct NoviPaperCanvas: UIViewRepresentable {
    let template: PaperTemplate
    let pageSize: CGSize
    let isWhiteboard: Bool
    let drawingData: Data
    let noviInkData: Data
    let aiNote: NoviAINotePage?
    let aiNoteImageData: Data?
    var importedPDFData: Data? = nil
    var importedPageCrop: NoviNormalizedCrop? = nil
    let pageVisuals: [NoviPageVisual]
    let isActive: Bool
    @ObservedObject var inkController: NoviInkController
    let onDrawingChanged: (Data) -> Void
    let onNoviInkChanged: (Data) -> Void
    let onPageVisualsChanged: ([NoviPageVisual]) -> Void
    let onImageEditRequested: (UUID) -> Void
    let onSmartVisualAction: (NoviSmartVisualRequest) -> Void
    let onPasteRequested: (CGPoint?) -> Void
    let onSwipeNext: () -> Void
    let onSwipePrevious: () -> Void
    func makeUIView(context: Context) -> NoviPaperHost {
        let host = NoviPaperHost()
        host.onDrawingChanged = onDrawingChanged
        host.canvas.onNoviInkDataChanged = onNoviInkChanged
        host.canvas.drawing = (try? PKDrawing(data: drawingData)) ?? PKDrawing()
        host.canvas.noviInkData = noviInkData

        // One-time bridge from the experimental custom renderer into native PencilKit.
        // New strokes never enter NoviInk again.
        if host.canvas.migrateLegacyNoviInkIntoPencilKitIfNeeded() {
            onDrawingChanged(host.canvas.drawing.dataRepresentation())
        }

        updateUIView(host, context: context)
        return host
    }
    func updateUIView(_ host: NoviPaperHost, context: Context) {
        host.onDrawingChanged = onDrawingChanged
        host.canvas.onNoviInkDataChanged = onNoviInkChanged
        if host.canvas.noviInkData != noviInkData {
            host.canvas.noviInkData = noviInkData
            if host.canvas.migrateLegacyNoviInkIntoPencilKitIfNeeded() {
                onDrawingChanged(host.canvas.drawing.dataRepresentation())
            }
        }
        host.onVisualsChanged = onPageVisualsChanged
        host.onImageEditRequested = onImageEditRequested
        host.onSmartVisualAction = onSmartVisualAction
        host.onPasteRequested = onPasteRequested
        host.configure(size: pageSize, template: template, note: aiNote, image: aiNoteImageData, visuals: pageVisuals, pdfData: importedPDFData, pdfCrop: importedPageCrop)
        host.inkController = inkController
        host.isActivePage = isActive
        if isActive {
            inkController.attach(host.canvas)
        } else {
            host.flush()
            inkController.detach(host.canvas)
            host.setWritingZoomVisible(false)
        }
    }
    static func dismantleUIView(_ host: NoviPaperHost, coordinator: ()) { host.flush() }
}

final class NoviBoundedPaperInk: NoviPipelineCanvas {
    var logicalPaperSize = CGSize(width: 1191, height: 1684)
    var fingerIsOverSelectedImage: ((CGPoint) -> Bool)?

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        let name = NSStringFromSelector(action).lowercased()
        if name.contains("selectall") || name.contains("insertspace") || name.contains("insert_space") {
            return false
        }
        return super.canPerformAction(action, withSender: sender)
    }
}

final class NoviPaperHost: UIView, PKCanvasViewDelegate, UIPencilInteractionDelegate, UIGestureRecognizerDelegate {
    let canvas = NoviBoundedPaperInk()
    private let paper = NoviPaperBackground()
    private let image = UIImageView()
    private let pdfPageView = NoviImportedPDFView()
    private let noteView = AIHandwrittenNotesUIView()
    private let objectImages = UIView()
    private let handles = NoviPageVisualContainerView()
    private let viewport = UIView()
    private let region = UIView()
    private let lane = NoviNativeWritingLane()
    private let edgeCueTop = UIView()
    private let edgeCueBottom = UIView()
    private let edgeCueLeft = UIView()
    private let edgeCueRight = UIView()
    private let drawHoldPreview = CAShapeLayer()
    private let drawHoldRecognizer = NoviDrawHoldGestureRecognizer(target: nil, action: nil)
    private let pasteBubble = UIButton(type: .system)
    private lazy var pasteLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handlePasteLongPress(_:)))
    private lazy var objectSelectionTap = UITapGestureRecognizer(target: self, action: #selector(handleObjectSelectionTap(_:)))
    private lazy var selectionDismissTap = UITapGestureRecognizer(target: self, action: #selector(handleSelectionDismissTap(_:)))
    private lazy var objectLayerPinch = UIPinchGestureRecognizer(target: self, action: #selector(handleObjectLayerPinch(_:)))
    private lazy var objectLayerPan = UIPanGestureRecognizer(target: self, action: #selector(handleObjectLayerPan(_:)))
    private var objectPinchStartScale: CGFloat = 1
    private var objectPinchAnchorLogical = CGPoint.zero
    private var objectPinchAnchorInCanvas = CGPoint.zero
    private var objectPinchPanBaseline = CGPoint.zero
    private var objectPanStartOffset = CGPoint.zero
    private var pasteHideWork: DispatchWorkItem?
    private var pendingPasteLogicalPoint: CGPoint?
    private var drawHoldDrawingBeforeStroke: PKDrawing?
    private var size = CGSize(width: 1191, height: 1684)
    private var lastViewport = CGSize.zero
    private var fitted = false
    private var arranging = false
    private var dirty = false
    private var pencilStrokeActive = false
    private var drawingBeforeStroke: PKDrawing?
    private let scribbleGesture = NoviScribbleGesture(target: nil, action: nil)
    private var pendingScribble: (area: CGRect, started: Date)?
    private var applyingScribble = false
    private var saveWork: DispatchWorkItem?
    private let drawingPersistenceQueue = DispatchQueue(label: "com.novi.paper-drawing-persistence", qos: .userInitiated)
    private var drawingPersistenceGeneration = 0
    private var lastDeliveredDrawingGeneration = 0
    private var models: [NoviPageVisual] = []
    private var objectViews: [UUID: NoviPageVisualView] = [:]
    private var bitmaps: [UUID: UIImageView] = [:]
    private var visualLowDetailMode = false
    private var noteData: Data?
    var onDrawingChanged: ((Data) -> Void)?
    var onVisualsChanged: (([NoviPageVisual]) -> Void)?
    var onImageEditRequested: ((UUID) -> Void)?
    var onSmartVisualAction: ((NoviSmartVisualRequest) -> Void)?
    var onPasteRequested: ((CGPoint?) -> Void)?
    private var selectedVisualID: UUID?
    weak var inkController: NoviInkController?
    var isActivePage = false {
        didSet { if oldValue != isActivePage { syncTool() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Normal notebook pages should sit on a visible dark desk/workspace when
        // the user zooms out, matching the page-preview behaviour and making the
        // page boundaries obvious without redesigning the notebook UI itself.
        backgroundColor = UIColor(white: 0.105, alpha: 1)
        viewport.backgroundColor = .clear
        viewport.clipsToBounds = true
        viewport.isUserInteractionEnabled = false
        addSubview(viewport)
        viewport.addSubview(paper)
        paper.clipsToBounds = true
        paper.layer.cornerRadius = 24
        if #available(iOS 13.0, *) {
            paper.layer.cornerCurve = .continuous
        }
        paper.layer.borderWidth = 0.75
        paper.layer.borderColor = UIColor(white: 0.90, alpha: 0.9).cgColor
        paper.addSubview(image)
        paper.addSubview(pdfPageView)
        paper.addSubview(noteView)
        paper.addSubview(objectImages)
        paper.addSubview(region)
        image.contentMode = .scaleAspectFit
        image.isUserInteractionEnabled = false
        objectImages.isUserInteractionEnabled = false
        region.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.08)
        region.layer.borderColor = UIColor.systemBlue.cgColor
        region.layer.borderWidth = 1
        region.isHidden = true
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.delegate = self
        canvas.drawingPolicy = .pencilOnly
        canvas.delaysContentTouches = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        // Do not let the scroll view temporarily overshoot its zoom limits.
        // The previous rubber-band state was one of the most visible sources
        // of the page jumping when zooming out quickly.
        canvas.bouncesZoom = false
        canvas.bounces = false
        canvas.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        canvas.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

        drawHoldPreview.fillColor = nil
        drawHoldPreview.strokeColor = UIColor.label.cgColor
        drawHoldPreview.lineCap = .round
        drawHoldPreview.lineJoin = .round
        drawHoldPreview.isHidden = true
        paper.layer.addSublayer(drawHoldPreview)

        drawHoldRecognizer.delegate = self
        drawHoldRecognizer.isEnabled = false
        drawHoldRecognizer.onPencilBegan = { [weak self] in
            guard let self, self.drawHoldRecognizer.isEnabled else { return }
            self.drawHoldDrawingBeforeStroke = self.canvas.drawing
        }
        drawHoldRecognizer.onPreview = { [weak self] start, end in
            self?.showDrawHoldPreview(start: start, end: end)
        }
        drawHoldRecognizer.onPreviewEnded = { [weak self] in
            self?.hideDrawHoldPreview()
        }
        drawHoldRecognizer.onCommit = { [weak self] start, end in
            self?.commitDrawHoldLine(start: start, end: end)
        }
        canvas.addGestureRecognizer(drawHoldRecognizer)
        scribbleGesture.enabledForTool = { [weak self] in
            self?.isActivePage == true && self?.inkController?.selectedTool == .pen
                && self?.inkController?.scribbleToEraseEnabled == true
        }
        scribbleGesture.began = { [weak self] in self?.pendingScribble = nil }
        scribbleGesture.candidate = { [weak self] area, started in
            guard let self else { return }
            self.pendingScribble = (area, started)
            // Native curve commitment may follow the tool-up delegate callback.
            DispatchQueue.main.async { [weak self] in self?.applyPendingScribble() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.applyPendingScribble() }
        }
        canvas.addGestureRecognizer(scribbleGesture)

        addSubview(canvas)
        handles.isHidden = true
        handles.isUserInteractionEnabled = false
        canvas.addSubview(handles)

        // Object controls are now descendants of PencilKit. Its native pan/pinch
        // sees these touches, so the former sibling-layer proxies must stay off.
        objectLayerPinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        objectLayerPinch.delegate = self
        objectLayerPinch.cancelsTouchesInView = false
        handles.addGestureRecognizer(objectLayerPinch)
        objectLayerPinch.isEnabled = false

        objectLayerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        objectLayerPan.minimumNumberOfTouches = 2
        objectLayerPan.maximumNumberOfTouches = 2
        objectLayerPan.delegate = self
        objectLayerPan.cancelsTouchesInView = false
        handles.addGestureRecognizer(objectLayerPan)
        objectLayerPan.isEnabled = false

        objectSelectionTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        objectSelectionTap.numberOfTapsRequired = 1
        objectSelectionTap.cancelsTouchesInView = false
        objectSelectionTap.delegate = self
        // Body taps hit PencilKit directly. This recognizer listens only to fingers.
        canvas.addGestureRecognizer(objectSelectionTap)
        canvas.fingerIsOverSelectedImage = { [weak self] point in
            guard let self, self.handles.isUserInteractionEnabled,
                  let id = self.selectedVisualID,
                  let model = self.models.first(where: { $0.id == id }) else { return false }
            return model.frame.contains(self.handles.convert(point, from: self.canvas))
        }

        // The Visual layer intentionally returns nil when a touch lands on empty
        // notebook space, allowing PencilKit and page navigation to keep working.
        // Consequently, its own tap recognizer can never see an outside tap. Listen
        // at the page-host level as well, but ignore touches that start inside any
        // Visual or control so selection, resize handles and toolbars remain intact.
        selectionDismissTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        selectionDismissTap.numberOfTapsRequired = 1
        selectionDismissTap.cancelsTouchesInView = false
        selectionDismissTap.delegate = self
        addGestureRecognizer(selectionDismissTap)

        addSubview(lane)

        // A native paste bubble replaces SwiftUI contextMenu so long-pressing the page
        // no longer performs the distracting preview zoom-out / zoom-back animation.
        var pasteConfig = UIButton.Configuration.filled()
        pasteConfig.title = "Paste"
        pasteConfig.image = UIImage(systemName: "doc.on.clipboard")
        pasteConfig.imagePadding = 7
        pasteConfig.cornerStyle = .capsule
        pasteConfig.baseBackgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.98)
        pasteConfig.baseForegroundColor = .label
        pasteBubble.configuration = pasteConfig
        pasteBubble.layer.shadowColor = UIColor.black.cgColor
        pasteBubble.layer.shadowOpacity = 0.18
        pasteBubble.layer.shadowRadius = 10
        pasteBubble.layer.shadowOffset = CGSize(width: 0, height: 4)
        pasteBubble.isHidden = true
        pasteBubble.addTarget(self, action: #selector(pasteBubbleTapped), for: .touchUpInside)
        addSubview(pasteBubble)

        pasteLongPress.minimumPressDuration = 0.32
        pasteLongPress.allowableMovement = 14
        pasteLongPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pasteLongPress.cancelsTouchesInView = true
        pasteLongPress.delaysTouchesBegan = true
        pasteLongPress.delegate = self
        addGestureRecognizer(pasteLongPress)
        for cue in [edgeCueTop, edgeCueBottom, edgeCueLeft, edgeCueRight] {
            cue.backgroundColor = UIColor.black.withAlphaComponent(0.88)
            cue.isUserInteractionEnabled = false
            cue.isHidden = true
            addSubview(cue)
        }
        lane.isHidden = true
        lane.onCommit = { [weak self] drawing in
            guard let self else { return }
            let before = self.canvas.drawing
            self.canvas.undoManager?.registerUndo(withTarget: self) { host in host.restore(before) }
            self.canvas.drawing = drawing
            self.dirty = true
            self.scheduleDrawingPersistence(after: 0.08)
        }
        lane.onRegion = { [weak self] rect in self?.region.frame = rect }
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func restore(_ drawing: PKDrawing) {
        let before = canvas.drawing
        canvas.undoManager?.registerUndo(withTarget: self) { host in host.restore(before) }
        canvas.drawing = drawing
        lane.load(drawing)
        dirty = true
        scheduleDrawingPersistence(after: 0.05)
    }
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) { inkController?.togglePenEraser() }
    func configure(size: CGSize, template: PaperTemplate, note: NoviAINotePage?, image data: Data?, visuals: [NoviPageVisual], pdfData: Data? = nil, pdfCrop: NoviNormalizedCrop? = nil) {
        canvas.logicalPaperSize = size
        if self.size != size { self.size = size; fitted = false; setNeedsLayout() }
        paper.template = template
        lane.template = template
        if noteData != data {
            noteData = data
            image.image = data.flatMap { UIImage(data: $0) }
        }
        pdfPageView.setSource(pdfData, crop: pdfCrop, preview: data)
        pdfPageView.isHidden = pdfData == nil
        image.isHidden = pdfData != nil
        noteView.note = note
        noteView.isHidden = data != nil || pdfData != nil
        if visuals != models {
            let existingIDs = Set(models.map(\.id))
            let newVisualID = visuals.last(where: { !existingIDs.contains($0.id) })?.id
            models = visuals
            if let newVisualID {
                selectedVisualID = newVisualID
            }
            rebuildObjects()
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1, !arranging else { return }
        arranging = true
        defer { arranging = false }
        // Reserve space for the single-row floating top controls so the rounded
        // top of the paper remains visible below them.
        let top = max(safeAreaInsets.top, 20) + 94
        // Reserve space for the floating bottom toolbar so the page ends above it,
        // matching the refined notebook reference.
        let bottom: CGFloat = max(safeAreaInsets.bottom, 16) + 92 + (lane.isHidden ? 0 : 180)
        let area = CGRect(x: 0, y: top, width: bounds.width, height: max(100, bounds.height - top - bottom))
        if fitted && lastViewport == area.size && canvas.frame == area {
            synchronizeLayers()
            return
        }
        let oldScale = max(canvas.zoomScale, 0.0001)
        let oldCenter = CGPoint(x: (canvas.contentOffset.x + canvas.bounds.width / 2) / oldScale,
                                y: (canvas.contentOffset.y + canvas.bounds.height / 2) / oldScale)
        canvas.frame = area
        viewport.frame = area
        let cueThickness: CGFloat = 7
        edgeCueTop.frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: cueThickness)
        edgeCueBottom.frame = CGRect(x: area.minX, y: area.maxY - cueThickness, width: area.width, height: cueThickness)
        edgeCueLeft.frame = CGRect(x: area.minX, y: area.minY, width: cueThickness, height: area.height)
        edgeCueRight.frame = CGRect(x: area.maxX - cueThickness, y: area.minY, width: cueThickness, height: area.height)
        lane.frame = CGRect(x: 16, y: bounds.height - bottom + 8, width: bounds.width - 32, height: 172)
        let fit = NoviPaperMetrics.fit(page: size, viewport: area.size)
        canvas.minimumZoomScale = fit * 0.84
        canvas.maximumZoomScale = max(fit * 8, 3)
        // UIScrollView/PencilKit owns the zoom transform. contentSize must stay
        // in fixed page coordinates. 7.6 multiplied it by zoomScale and then
        // PencilKit zoomed that result again, which caused the zoom-out jumps.
        if !fitted { canvas.contentSize = size }
        let changed = lastViewport != area.size
        if !fitted {
            canvas.zoomScale = fit
            fitted = true
        }
        centreInsets()
        if lastViewport == .zero {
            canvas.contentOffset = CGPoint(x: -canvas.contentInset.left, y: -canvas.contentInset.top)
        } else if changed {
            canvas.contentOffset = CGPoint(x: oldCenter.x * canvas.zoomScale - area.width / 2,
                                          y: oldCenter.y * canvas.zoomScale - area.height / 2)
        }
        lastViewport = area.size
        synchronizeLayers()
    }
    private func centreInsets() {
        // Centre a page only when it is smaller than the viewport. Do not force a
        // permanent dark margin around a zoomed notebook page.
        let horizontal = max(0, (canvas.bounds.width - size.width * canvas.zoomScale) / 2)
        let vertical = max(0, (canvas.bounds.height - size.height * canvas.zoomScale) / 2)
        let inset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        if canvas.contentInset != inset { canvas.contentInset = inset }
    }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !arranging else { return }
        centreInsets()
        synchronizeLayers()
        canvas.synchronizeNoviInkCamera()
    }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard !arranging else { return }
        centreInsets()
        settleCenteredAxes()
        synchronizeLayers()
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !arranging else { return }
        // Pinching owns its focal point. Finger panning must stay on the physical
        // page, even when PencilKit's internal scroll extent is larger than it.
        let pinching = canvas.isZooming || objectLayerPinch.state == .began || objectLayerPinch.state == .changed
        if !pinching && !canvas.isDragging && !canvas.isDecelerating && !pencilStrokeActive { settleCenteredAxes() }
        synchronizeLayers()
        canvas.synchronizeNoviInkCamera()
    }
    private func settleCenteredAxes() {
        var target = canvas.contentOffset
        let rendered = CGSize(width: size.width * canvas.zoomScale, height: size.height * canvas.zoomScale)
        let minX = -canvas.contentInset.left
        let minY = -canvas.contentInset.top
        let maxX = max(minX, rendered.width - canvas.bounds.width + canvas.contentInset.right)
        let maxY = max(minY, rendered.height - canvas.bounds.height + canvas.contentInset.bottom)
        target.x = min(maxX, max(minX, target.x))
        target.y = min(maxY, max(minY, target.y))
        if abs(target.x - canvas.contentOffset.x) > 0.25 || abs(target.y - canvas.contentOffset.y) > 0.25 {
            let wasArranging = arranging
            arranging = true
            canvas.setContentOffset(target, animated: false)
            arranging = wasArranging
        }
    }
    private func synchronizeLayers() {
        let zoom = canvas.zoomScale
        let offset = canvas.contentOffset
        paper.updateForZoom(zoom)
        paper.bounds = CGRect(origin: .zero, size: size)
        drawHoldPreview.frame = paper.bounds
        paper.transform = CGAffineTransform(scaleX: zoom, y: zoom)
        paper.center = CGPoint(x: size.width * zoom / 2 - offset.x, y: size.height * zoom / 2 - offset.y)
        image.frame = paper.bounds
        pdfPageView.frame = paper.bounds
        pdfPageView.updateZoom(zoom)
        noteView.frame = paper.bounds
        objectImages.frame = paper.bounds
        handles.bounds = paper.bounds
        handles.transform = paper.transform
        // UIScrollView child coordinates include contentOffset; don't apply it twice.
        handles.center = CGPoint(x: size.width * zoom / 2, y: size.height * zoom / 2)
        updateEdgeCues()
        updateVisualLevelOfDetailIfNeeded()
        // Never toggle a recognizer while a pinch is in flight. Doing that at
        // the fit threshold caused UIKit to cancel/re-negotiate gestures and
        // was another source of visible snapping.
    }
    private func updateVisualLevelOfDetailIfNeeded() {
        // Far-zoomed pages use cached thumbnails; normal/deep zoom restores full source images.
        // Only change the bitmap at the threshold, never on every scroll frame.
        let threshold = max(canvas.minimumZoomScale * 1.65, 0.70)
        let shouldUseLowDetail = canvas.zoomScale < threshold
        guard shouldUseLowDetail != visualLowDetailMode else { return }
        visualLowDetailMode = shouldUseLowDetail
        for model in models {
            bitmaps[model.id]?.image = renderedBitmap(for: model, crop: model.crop, lowDetail: shouldUseLowDetail)
        }
    }

    private func renderedBitmap(
        for model: NoviPageVisual,
        crop: NoviNormalizedCrop?,
        lowDetail: Bool? = nil
    ) -> UIImage? {
        let source = NoviImageLODCache.shared.image(
            data: model.imageData,
            lowDetail: lowDetail ?? visualLowDetailMode
        )
        return NoviPageVisualImageRenderer.displayedImage(source, crop: crop)
    }

    private func applyBitmapAppearance(_ bitmap: UIImageView, model: NoviPageVisual, crop: NoviNormalizedCrop?) {
        bitmap.image = renderedBitmap(for: model, crop: crop)
        bitmap.contentMode = .scaleAspectFit
        bitmap.layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        bitmap.clipsToBounds = true
    }

    private func updateEdgeCues() {
        let rendered = CGSize(width: size.width * canvas.zoomScale, height: size.height * canvas.zoomScale)
        let tolerance: CGFloat = 1.5

        let minX = -canvas.contentInset.left
        let minY = -canvas.contentInset.top
        let maxX = max(minX, rendered.width - canvas.bounds.width + canvas.contentInset.right)
        let maxY = max(minY, rendered.height - canvas.bounds.height + canvas.contentInset.bottom)

        let canScrollHorizontally = rendered.width > canvas.bounds.width + tolerance
        let canScrollVertically = rendered.height > canvas.bounds.height + tolerance

        edgeCueLeft.isHidden = !(canScrollHorizontally && canvas.contentOffset.x <= minX + tolerance)
        edgeCueRight.isHidden = !(canScrollHorizontally && canvas.contentOffset.x >= maxX - tolerance)
        edgeCueTop.isHidden = !(canScrollVertically && canvas.contentOffset.y <= minY + tolerance)
        edgeCueBottom.isHidden = !(canScrollVertically && canvas.contentOffset.y >= maxY - tolerance)
    }
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        dirty = true
        guard !pencilStrokeActive else { return }
        applyPendingScribble()
        scheduleDrawingPersistence(after: 0.72)
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        pencilStrokeActive = true
        saveWork?.cancel()
        // GoodNotes-style gesture ownership: Pencil draws; fingers navigate, but the
        // page itself cannot drift under the Pencil because of a resting palm.
        // PencilKit already separates Pencil input from finger navigation. Toggling
        // recognizers here cancelled native gestures and could move the viewport.
        drawingBeforeStroke = canvas.drawing
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        pencilStrokeActive = false
        if let before = drawingBeforeStroke, canvas.drawing.strokes.count == before.strokes.count + 1,
           inkController?.selectedTool == .pen,
           let smoothed = NoviStrokeSmoothing.smooth(canvas.drawing, strength: inkController?.stabilization ?? 0) {
            canvas.drawing = smoothed
            dirty = true
        }
        drawingBeforeStroke = nil
        applyPendingScribble()
        if !lane.isHidden { lane.load(canvas.drawing) }
        // Save soon after Pencil-up, but serialize the potentially large drawing away
        // from the main thread so the next stroke never waits on dataRepresentation().
        scheduleDrawingPersistence(after: 0.35)
    }

    private func applyPendingScribble() {
        guard !pencilStrokeActive, !applyingScribble, let pending = pendingScribble,
              let erased = NoviScribbleErase.eraseCommitted(canvas.drawing, area: pending.area, started: pending.started) else { return }
        pendingScribble = nil
        applyingScribble = true
        let original = PKDrawing(strokes: Array(canvas.drawing.strokes.dropLast()))
        canvas.undoManager?.registerUndo(withTarget: self) { host in host.restore(original) }
        canvas.drawing = erased
        dirty = true
        applyingScribble = false
        scheduleDrawingPersistence(after: 0.35)
    }

    private func scheduleDrawingPersistence(after delay: TimeInterval) {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.persistDrawingSnapshotAsynchronously() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func persistDrawingSnapshotAsynchronously() {
        saveWork?.cancel()
        saveWork = nil
        guard dirty, !pencilStrokeActive else { return }
        dirty = false

        drawingPersistenceGeneration += 1
        let generation = drawingPersistenceGeneration
        let snapshot = canvas.drawing
        drawingPersistenceQueue.async { [weak self] in
            let data = snapshot.dataRepresentation()
            DispatchQueue.main.async { [weak self] in
                guard let self, generation > self.lastDeliveredDrawingGeneration else { return }
                self.lastDeliveredDrawingGeneration = generation
                self.onDrawingChanged?(data)
            }
        }
    }

    func flush() {
        saveWork?.cancel()
        saveWork = nil
        guard dirty else { return }
        dirty = false

        // Explicit flushes happen only when a page is being detached/dismantled. Keep
        // them synchronous so navigation cannot lose the latest stroke; routine Pencil
        // input uses the asynchronous path above.
        drawingPersistenceGeneration += 1
        let generation = drawingPersistenceGeneration
        let data = canvas.drawing.dataRepresentation()
        lastDeliveredDrawingGeneration = generation
        onDrawingChanged?(data)
        if !lane.isHidden && !lane.isUsingTool { lane.load(canvas.drawing) }
    }
    func setWritingZoomVisible(_ visible: Bool) {
        let show = visible && isActivePage
        guard lane.isHidden == show else { syncTool(); return }
        lane.isHidden = !show
        region.isHidden = !show
        if show { lane.pageSize = size; lane.load(canvas.drawing); syncTool() }
        setNeedsLayout()
    }
    @objc private func handlePasteLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        let point = recognizer.location(in: self)
        guard canvas.frame.insetBy(dx: -8, dy: -8).contains(point) else { return }

        let canvasPoint = recognizer.location(in: canvas)
        let logical = logicalPoint(fromCanvasPoint: canvasPoint)

        // Long-press on an image is reserved for object interaction; the Paste bubble
        // belongs to empty notebook space only. This also prevents PencilKit's lasso
        // edit menu from fighting with Novi's own paste affordance.
        if models.reversed().contains(where: { $0.frame.insetBy(dx: -8, dy: -8).contains(logical) }) {
            hidePasteBubble()
            return
        }

        pendingPasteLogicalPoint = logical
        showPasteBubble(at: point)
    }

    @objc private func handleObjectSelectionTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended,
              handles.isUserInteractionEnabled else { return }

        let logicalPoint = recognizer.location(in: handles)
        if let hit = models.reversed().first(where: { model in
            model.frame.insetBy(dx: -10, dy: -10).contains(logicalPoint)
        }) {
            if selectedVisualID != hit.id {
                selectedVisualID = hit.id
                for (visualID, view) in objectViews {
                    view.setSelected(visualID == hit.id)
                }
            }
        } else {
            selectedVisualID = nil
            for view in objectViews.values { view.setSelected(false) }
            handles.showGuides(verticalX: nil, horizontalY: nil)
        }
    }

    @objc private func handleSelectionDismissTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended,
              selectedVisualID != nil else { return }

        selectedVisualID = nil
        for view in objectViews.values { view.setSelected(false) }
        handles.showGuides(verticalX: nil, horizontalY: nil)
    }

    private func showPasteBubble(at point: CGPoint) {
        pasteHideWork?.cancel()
        let size = CGSize(width: 112, height: 44)
        let margin: CGFloat = 12
        let x = min(max(margin, point.x - size.width / 2), max(margin, bounds.width - size.width - margin))
        let preferredY = point.y - size.height - 14
        let y = preferredY >= margin ? preferredY : min(bounds.height - size.height - margin, point.y + 14)
        pasteBubble.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        pasteBubble.alpha = 0
        pasteBubble.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
        pasteBubble.isHidden = false
        bringSubviewToFront(pasteBubble)
        UIView.animate(withDuration: 0.12) {
            self.pasteBubble.alpha = 1
            self.pasteBubble.transform = .identity
        }

        let work = DispatchWorkItem { [weak self] in self?.hidePasteBubble() }
        pasteHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    private func hidePasteBubble() {
        pasteHideWork?.cancel()
        pasteHideWork = nil
        guard !pasteBubble.isHidden else { return }
        UIView.animate(withDuration: 0.10, animations: {
            self.pasteBubble.alpha = 0
        }, completion: { _ in
            self.pasteBubble.isHidden = true
            self.pasteBubble.alpha = 1
        })
    }

    @objc private func pasteBubbleTapped() {
        let target = pendingPasteLogicalPoint
        pendingPasteLogicalPoint = nil
        hidePasteBubble()
        onPasteRequested?(target)
    }

    @objc private func handleObjectLayerPinch(_ recognizer: UIPinchGestureRecognizer) {
        guard handles.isUserInteractionEnabled else { return }
        if let selectedVisualID, objectViews[selectedVisualID]?.isCropping == true { return }

        if recognizer.state == .began {
            if let selectedVisualID { objectViews[selectedVisualID]?.cancelMoveForPageNavigation() }
            objectPinchStartScale = max(canvas.zoomScale, 0.0001)
            let contentPoint = recognizer.location(in: canvas)
            // UIScrollView touch locations already include its bounds origin.
            objectPinchAnchorLogical = CGPoint(x: contentPoint.x / objectPinchStartScale,
                                               y: contentPoint.y / objectPinchStartScale)
            objectPinchAnchorInCanvas = CGPoint(x: contentPoint.x - canvas.contentOffset.x,
                                                y: contentPoint.y - canvas.contentOffset.y)
            objectPinchPanBaseline = activeObjectPanTranslation()
        }

        if recognizer.state == .ended || recognizer.state == .cancelled || recognizer.state == .failed {
            if objectLayerPan.state == .began || objectLayerPan.state == .changed {
                objectPanStartOffset = canvas.contentOffset
                objectLayerPan.setTranslation(.zero, in: self)
            }
            return
        }

        guard recognizer.state == .began || recognizer.state == .changed else { return }
        applyObjectLayerPinchTransform(recognizer)
    }

    private func applyObjectLayerPinchTransform(_ recognizer: UIPinchGestureRecognizer) {
        let target = min(canvas.maximumZoomScale, max(canvas.minimumZoomScale, objectPinchStartScale * recognizer.scale))
        let pan = activeObjectPanTranslation()
        let panDelta = CGPoint(x: pan.x - objectPinchPanBaseline.x, y: pan.y - objectPinchPanBaseline.y)

        canvas.setZoomScale(target, animated: false)
        centreInsets()
        let nextOffset = CGPoint(
            x: objectPinchAnchorLogical.x * target - objectPinchAnchorInCanvas.x - panDelta.x,
            y: objectPinchAnchorLogical.y * target - objectPinchAnchorInCanvas.y - panDelta.y
        )
        canvas.setContentOffset(clampedContentOffset(nextOffset), animated: false)
        synchronizeLayers()
    }

    private func activeObjectPanTranslation() -> CGPoint {
        guard objectLayerPan.state == .began || objectLayerPan.state == .changed else { return .zero }
        return objectLayerPan.translation(in: self)
    }

    @objc private func handleObjectLayerPan(_ recognizer: UIPanGestureRecognizer) {
        guard handles.isUserInteractionEnabled else { return }
        if let selectedVisualID, objectViews[selectedVisualID]?.isCropping == true { return }

        if recognizer.state == .began {
            if let selectedVisualID { objectViews[selectedVisualID]?.cancelMoveForPageNavigation() }
            objectPanStartOffset = canvas.contentOffset
        }

        guard recognizer.state == .began || recognizer.state == .changed else { return }
        if objectLayerPinch.state == .began || objectLayerPinch.state == .changed {
            applyObjectLayerPinchTransform(objectLayerPinch)
            return
        }

        let translation = recognizer.translation(in: self)
        let proposed = CGPoint(
            x: objectPanStartOffset.x - translation.x,
            y: objectPanStartOffset.y - translation.y
        )
        canvas.setContentOffset(clampedContentOffset(proposed), animated: false)
        synchronizeLayers()
    }

    private func clampedContentOffset(_ proposed: CGPoint) -> CGPoint {
        let rendered = CGSize(width: size.width * canvas.zoomScale, height: size.height * canvas.zoomScale)
        let minX = -canvas.contentInset.left
        let minY = -canvas.contentInset.top
        let maxX = max(minX, rendered.width - canvas.bounds.width + canvas.contentInset.right)
        let maxY = max(minY, rendered.height - canvas.bounds.height + canvas.contentInset.bottom)
        return CGPoint(
            x: min(max(proposed.x, minX), maxX),
            y: min(max(proposed.y, minY), maxY)
        )
    }

    private func visibleLogicalPageRect() -> CGRect {
        guard canvas.zoomScale > 0.0001 else { return CGRect(origin: .zero, size: size) }
        let viewportInHost = canvas.frame.intersection(bounds)
        let logical = handles.convert(viewportInHost, from: self)
        let page = CGRect(origin: .zero, size: size)
        let intersection = logical.intersection(page)
        return intersection.isNull || intersection.isEmpty ? page : intersection
    }

    func syncTool() {
        lane.canvas.tool = canvas.tool

        // Finger selects and moves objects; Pencil continues annotating on the same
        // canvas. In Draw with Finger mode, preserve drawing and use Lasso for objects.
        let objectInteractionEnabled = isActivePage
            && (canvas.drawingPolicy != .anyInput || inkController?.selectedTool == .lasso)
        if !objectInteractionEnabled {
            selectedVisualID = nil
            for view in objectViews.values { view.setSelected(false) }
        }
        handles.isUserInteractionEnabled = objectInteractionEnabled
        handles.isHidden = !objectInteractionEnabled
        canvas.bringSubviewToFront(handles)
        if !lane.isHidden { bringSubviewToFront(lane) }

        let canSnap = inkController?.drawAndHoldEnabled == true
            && inkController?.selectedTool.isInking == true
            && isActivePage
        drawHoldRecognizer.isEnabled = canSnap
        if !canSnap {
            drawHoldDrawingBeforeStroke = nil
            hideDrawHoldPreview()
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Draw-and-Hold observes Pencil without stealing it. The object-layer pinch is
        // likewise allowed alongside child object recognizers so page zoom always wins
        // when two fingers are used over an image/Visual.
        gestureRecognizer === drawHoldRecognizer ||
        otherGestureRecognizer === drawHoldRecognizer ||
        gestureRecognizer === objectLayerPinch ||
        otherGestureRecognizer === objectLayerPinch ||
        gestureRecognizer === objectLayerPan ||
        otherGestureRecognizer === objectLayerPan ||
        gestureRecognizer === objectSelectionTap ||
        otherGestureRecognizer === objectSelectionTap
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === selectionDismissTap {
            guard selectedVisualID != nil else { return false }
            let logical = touch.location(in: handles)
            if models.contains(where: { $0.frame.contains(logical) }) { return false }
            var view = touch.view
            while let current = view {
                // A tap on an image, its resize chrome, or any button belongs to
                // that object/control. Only genuine outside taps clear selection.
                if current is NoviPageVisualView || current is UIControl { return false }
                if current === self { break }
                view = current.superview
            }
            return true
        }

        guard gestureRecognizer === objectSelectionTap else { return true }
        var view = touch.view
        while let current = view {
            if current is UIControl { return false }
            if current === handles { break }
            view = current.superview
        }
        return true
    }

    private func logicalPoint(fromCanvasPoint point: CGPoint) -> CGPoint {
        // Object/paste helper only. Live handwriting never uses this conversion;
        // PencilKit maps Apple Pencil coordinates itself.
        let zoom = max(canvas.zoomScale, 0.0001)
        return CGPoint(
            x: point.x / zoom,
            y: point.y / zoom
        )
    }

    private func showDrawHoldPreview(start: CGPoint, end: CGPoint) {
        guard drawHoldRecognizer.isEnabled else { return }
        let a = logicalPoint(fromCanvasPoint: start)
        let b = logicalPoint(fromCanvasPoint: end)
        let path = UIBezierPath()
        path.move(to: a)
        path.addLine(to: b)

        if let tool = canvas.tool as? PKInkingTool {
            drawHoldPreview.strokeColor = tool.color.cgColor
            drawHoldPreview.lineWidth = max(0.5, tool.width)
        } else {
            drawHoldPreview.strokeColor = UIColor.label.cgColor
            drawHoldPreview.lineWidth = 1
        }
        drawHoldPreview.path = path.cgPath
        drawHoldPreview.isHidden = false
    }

    private func hideDrawHoldPreview() {
        drawHoldPreview.path = nil
        drawHoldPreview.isHidden = true
    }

    private func commitDrawHoldLine(start: CGPoint, end: CGPoint) {
        guard drawHoldRecognizer.isEnabled else { return }

        // Let PencilKit finish its native stroke first, then derive the straight-line
        // endpoints from that committed PKStroke. This is intentionally NOT based on
        // a hand-written zoom/contentOffset transform: the point under the Pencil must
        // remain the point where the ink appears at every zoom level.
        let beforeGesture = drawHoldDrawingBeforeStroke
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in
            guard let self,
                  let last = self.canvas.drawing.strokes.last else { return }

            let sampled = Array(last.path.interpolatedPoints(by: .distance(0.5)))
            guard let firstPoint = sampled.first,
                  let lastPoint = sampled.last else {
                self.drawHoldDrawingBeforeStroke = nil
                self.hideDrawHoldPreview()
                return
            }

            let a = firstPoint.location
            let b = lastPoint.location
            var strokes = self.canvas.drawing.strokes
            strokes.removeLast()

            let fallbackWidth = max(0.5, self.inkController.map { CGFloat($0.width) } ?? 1)
            let startSize = firstPoint.size.width > 0 ? firstPoint.size : CGSize(width: fallbackWidth, height: fallbackWidth)
            let endSize = lastPoint.size.width > 0 ? lastPoint.size : CGSize(width: fallbackWidth, height: fallbackWidth)
            let midpoint = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let midSize = CGSize(
                width: (startSize.width + endSize.width) / 2,
                height: (startSize.height + endSize.height) / 2
            )
            let points = [
                PKStrokePoint(location: a, timeOffset: 0, size: startSize, opacity: 1, force: firstPoint.force, azimuth: firstPoint.azimuth, altitude: firstPoint.altitude),
                PKStrokePoint(location: midpoint, timeOffset: 0.06, size: midSize, opacity: 1, force: (firstPoint.force + lastPoint.force) / 2, azimuth: firstPoint.azimuth, altitude: firstPoint.altitude),
                PKStrokePoint(location: b, timeOffset: 0.12, size: endSize, opacity: 1, force: lastPoint.force, azimuth: lastPoint.azimuth, altitude: lastPoint.altitude)
            ]
            let path = PKStrokePath(controlPoints: points, creationDate: Date())
            let straight = PKStroke(ink: last.ink, path: path)
            strokes.append(straight)

            if let beforeGesture {
                self.canvas.undoManager?.registerUndo(withTarget: self) { host in
                    host.restore(beforeGesture)
                }
            }
            self.canvas.drawing = PKDrawing(strokes: strokes)
            self.drawHoldDrawingBeforeStroke = nil
            self.hideDrawHoldPreview()
            self.dirty = true
            self.scheduleDrawingPersistence(after: 0.08)
        }
    }

    private func rebuildObjects() {
        for id in Array(objectViews.keys) where !models.contains(where: { $0.id == id }) {
            if let removed = objectViews.removeValue(forKey: id) {
                removed.moveGesture.view?.removeGestureRecognizer(removed.moveGesture)
                removed.removeFromSuperview()
            }
            bitmaps.removeValue(forKey: id)?.removeFromSuperview()
        }
        for model in models {
            let view: NoviPageVisualView
            if let existing = objectViews[model.id] { view = existing }
            else {
                view = NoviPageVisualView(visual: model)
                view.bodyReceivesTouches = false
                view.selectionTapGesture.isEnabled = false
                objectViews[model.id] = view
                handles.addSubview(view)
                let bitmap = UIImageView(image: renderedBitmap(for: model, crop: model.crop))
                bitmap.contentMode = .scaleAspectFit
                bitmaps[model.id] = bitmap
                objectImages.addSubview(bitmap)
                // Images are below ink; only finger controls sit above it.
                view.imageView.isHidden = true
                view.backgroundColor = .clear
                view.layer.shadowOpacity = 0
                view.pageBoundsProvider = { [weak self] in CGRect(origin: .zero, size: self?.size ?? .zero) }
                view.visiblePageRectProvider = { [weak self] in self?.visibleLogicalPageRect() ?? .zero }
                view.onFrameCommitted = { [weak self] id, frame in self?.change(id) { $0.apply(frame) } }
                view.onFramePreview = { [weak self] id, rect in
                    guard let bitmap = self?.bitmaps[id] else { return }
                    bitmap.bounds.size = rect.size
                    bitmap.center = CGPoint(x: rect.midX, y: rect.midY)
                }
                view.onDelete = { [weak self] id in self?.deleteVisual(id) }
                view.onLockChanged = { [weak self] id, locked in self?.change(id) { $0.isLocked = locked } }
                view.onRotate = { [weak self] id in
                    guard let self,
                          let model = self.models.first(where: { $0.id == id }) else { return }
                    if let bitmap = self.bitmaps[id] {
                        bitmap.transform = CGAffineTransform(rotationAngle: CGFloat((model.rotationDegrees ?? 0) * .pi / 180))
                    }
                }
                view.onRotationPreview = { [weak self] id, degrees in
                    guard let bitmap = self?.bitmaps[id] else { return }
                    bitmap.transform = CGAffineTransform(rotationAngle: CGFloat(degrees * .pi / 180))
                }
                view.onRotationCommitted = { [weak self] id, degrees in
                    self?.change(id) { $0.rotationDegrees = degrees.truncatingRemainder(dividingBy: 360) }
                }
                view.onFront = { [weak self] id in self?.reorder(id, front: true) }
                view.onBack = { [weak self] id in self?.reorder(id, front: false) }
                view.onDuplicate = { [weak self] id in self?.duplicate(id) }
                view.onCropPreview = { [weak self] id, crop in
                    guard let self,
                          let bitmap = self.bitmaps[id],
                          let model = self.models.first(where: { $0.id == id }) else { return }
                    self.applyBitmapAppearance(bitmap, model: model, crop: crop)
                }
                view.onCropChanged = { [weak self] id, crop in self?.change(id) { $0.crop = crop } }
                view.onSelectionRequested = { [weak self] id in self?.selectVisual(id) }
                view.onImageEditRequested = { [weak self] id in self?.onImageEditRequested?(id) }
                view.onSmartAction = { [weak self] id, action in self?.performSmartAction(id: id, action: action) }
                view.onOpenSource = { url in
                    UIApplication.shared.open(url)
                }
                view.alignmentProvider = { [weak self] id, proposed in
                    self?.alignmentResult(for: id, proposed: proposed) ?? NoviVisualAlignmentResult(frame: proposed, verticalGuideX: nil, horizontalGuideY: nil)
                }
                view.onAlignmentChanged = { [weak self] vertical, horizontal in
                    self?.handles.showGuides(verticalX: vertical, horizontalY: horizontal)
                }
                canvas.panGestureRecognizer.require(toFail: view.moveGesture)
                // Real UITouch types are filtered by allowedTouchTypes and the
                // visual delegate, rather than guessed during early hit-testing.
                canvas.addGestureRecognizer(view.moveGesture)
            }
            view.synchronizeState(from: model)
            view.transform = .identity
            view.frame = model.frame
            view.transform = CGAffineTransform(rotationAngle: CGFloat((model.rotationDegrees ?? 0) * .pi / 180))
            view.setSelected(selectedVisualID == model.id)
            if let bitmap = bitmaps[model.id] {
                bitmap.transform = .identity
                bitmap.frame = model.frame
                applyBitmapAppearance(bitmap, model: model, crop: model.crop)
                bitmap.transform = view.transform
                objectImages.bringSubviewToFront(bitmap)
            }
            handles.bringSubviewToFront(view)
        }
    }
    private func selectVisual(_ id: UUID) {
        selectedVisualID = (selectedVisualID == id) ? nil : id
        for (visualID, view) in objectViews {
            view.setSelected(visualID == selectedVisualID)
        }
        if selectedVisualID == nil { handles.showGuides(verticalX: nil, horizontalY: nil) }
    }

    private func duplicate(_ id: UUID) {
        guard let original = models.first(where: { $0.id == id }) else { return }
        let beforeModels = models
        let beforeSelection = selectedVisualID
        var copy = original
        copy.id = UUID()
        copy.x = min(max(12, original.x + 28), max(12, size.width - original.width - 12))
        copy.y = min(max(12, original.y + 28), max(12, size.height - original.height - 12))
        models.append(copy)
        selectedVisualID = copy.id
        registerVisualUndo(models: beforeModels, selection: beforeSelection)
        commitObjects()
    }

    private func deleteVisual(_ id: UUID) {
        let beforeModels = models
        let beforeSelection = selectedVisualID
        models.removeAll { $0.id == id }
        guard models != beforeModels else { return }
        if selectedVisualID == id { selectedVisualID = nil }
        registerVisualUndo(models: beforeModels, selection: beforeSelection)
        commitObjects()
    }

    private func performSmartAction(id: UUID, action: NoviSmartVisualAction) {
        guard let visual = models.first(where: { $0.id == id }),
              let metadata = visual.smartMetadata else { return }
        onSmartVisualAction?(
            NoviSmartVisualRequest(
                visualID: id,
                topic: metadata.topicLock.requestedTopic,
                action: action,
                metadata: metadata
            )
        )
    }

    private func alignmentResult(for id: UUID, proposed: CGRect) -> NoviVisualAlignmentResult {
        NoviVisualAlignmentEngine.align(
            proposed: proposed,
            pageBounds: CGRect(origin: .zero, size: size),
            otherFrames: models.filter { $0.id != id }.map(\.frame)
        )
    }

    private func change(_ id: UUID, _ mutation: (inout NoviPageVisual) -> Void) {
        guard let index = models.firstIndex(where: { $0.id == id }) else { return }
        let beforeModels = models
        let beforeSelection = selectedVisualID
        mutation(&models[index])
        guard models != beforeModels else { return }
        registerVisualUndo(models: beforeModels, selection: beforeSelection)
        commitObjects()
    }

    private func reorder(_ id: UUID, front: Bool) {
        guard let index = models.firstIndex(where: { $0.id == id }) else { return }
        let beforeModels = models
        let beforeSelection = selectedVisualID
        let model = models.remove(at: index)
        if front { models.append(model) } else { models.insert(model, at: 0) }
        guard models != beforeModels else { return }
        registerVisualUndo(models: beforeModels, selection: beforeSelection)
        commitObjects()
    }

    private func registerVisualUndo(models snapshot: [NoviPageVisual], selection: UUID?) {
        canvas.undoManager?.registerUndo(withTarget: self) { host in
            host.restoreVisualState(models: snapshot, selection: selection)
        }
    }

    private func restoreVisualState(models snapshot: [NoviPageVisual], selection: UUID?) {
        let inverseModels = models
        let inverseSelection = selectedVisualID
        registerVisualUndo(models: inverseModels, selection: inverseSelection)
        models = snapshot
        selectedVisualID = selection.flatMap { id in snapshot.contains(where: { $0.id == id }) ? id : nil }
        commitObjects()
    }

    private func commitObjects() { rebuildObjects(); onVisualsChanged?(models) }
}

// A second native viewport onto the same page. No timer clears the lane and no
// bitmap or arbitrary stroke shrinking is involved. Commit only after Pencil-up.
final class NoviNativeWritingLane: UIView, PKCanvasViewDelegate {
    let canvas = PKCanvasView()
    var onCommit: ((PKDrawing) -> Void)?
    var onRegion: ((CGRect) -> Void)?
    var pageSize = CGSize(width: 1191, height: 1684)
    var template: PaperTemplate = .ruled { didSet { paper.template = template } }
    private let paper = NoviPaperBackground()
    private let paperViewport = UIView()
    private let label = UILabel()
    private let nextButton = UIButton(type: .system)
    private let lineButton = UIButton(type: .system)
    private var origin = CGPoint.zero
    private var loading = false
    private var startCount = 0
    private(set) var isUsingTool = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 12
        clipsToBounds = true
        label.text = "Writing Zoom · Next → when ready"
        label.font = .systemFont(ofSize: 12)
        addSubview(label)
        nextButton.setTitle("Next →", for: .normal)
        nextButton.addTarget(self, action: #selector(nextRegion), for: .touchUpInside)
        addSubview(nextButton)
        lineButton.setTitle("New line ↵", for: .normal)
        lineButton.addTarget(self, action: #selector(newLine), for: .touchUpInside)
        addSubview(lineButton)
        paperViewport.clipsToBounds = true
        paperViewport.isUserInteractionEnabled = false
        addSubview(paperViewport)
        paperViewport.addSubview(paper)
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.delegate = self
        canvas.drawingPolicy = .pencilOnly
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.panGestureRecognizer.isEnabled = false
        canvas.pinchGestureRecognizer?.isEnabled = false
        addSubview(canvas)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func load(_ drawing: PKDrawing) {
        loading = true
        canvas.drawing = drawing
        loading = false
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(x: 12, y: 4, width: max(0, bounds.width - 210), height: 28)
        nextButton.frame = CGRect(x: bounds.width - 195, y: 2, width: 85, height: 30)
        lineButton.frame = CGRect(x: bounds.width - 110, y: 2, width: 100, height: 30)
        canvas.frame = CGRect(x: 8, y: 36, width: bounds.width - 16, height: bounds.height - 44)
        paperViewport.frame = canvas.frame
        let zoom: CGFloat = 2.2
        canvas.minimumZoomScale = zoom
        canvas.maximumZoomScale = zoom
        canvas.zoomScale = zoom
        canvas.contentSize = CGSize(width: pageSize.width * zoom, height: pageSize.height * zoom)
        if origin == .zero { origin = CGPoint(x: NoviPaperMetrics.margin(pageSize), y: 0) }
        canvas.contentOffset = CGPoint(x: origin.x * zoom, y: origin.y * zoom)
        paper.bounds = CGRect(origin: .zero, size: pageSize)
        paper.transform = CGAffineTransform(scaleX: zoom, y: zoom)
        paper.center = CGPoint(x: pageSize.width * zoom / 2 - origin.x * zoom,
                               y: pageSize.height * zoom / 2 - origin.y * zoom)
        sendRegion()
    }
    private func sendRegion() {
        onRegion?(CGRect(origin: origin, size: CGSize(width: canvas.bounds.width / 2.2, height: canvas.bounds.height / 2.2)))
    }
    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        isUsingTool = true
        startCount = canvas.drawing.strokes.count
    }
    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard !loading else { return }
        isUsingTool = false
        onCommit?(canvas.drawing)
        if canvas.drawing.strokes.count > startCount,
           let last = canvas.drawing.strokes.last,
           last.renderBounds.maxX >= origin.x + canvas.bounds.width / 2.2 * 0.9 {
            nextRegion()
        }
    }
    @objc private func nextRegion() {
        let width = canvas.bounds.width / 2.2
        let right = pageSize.width - NoviPaperMetrics.margin(pageSize)
        if origin.x + width >= right - 1 { newLine(); return }
        origin.x = min(right - width, origin.x + width * 0.82)
        setNeedsLayout()
    }
    @objc private func newLine() {
        let next = origin.y + NoviPaperMetrics.spacing(pageSize)
        guard next + canvas.bounds.height / 2.2 <= pageSize.height else {
            label.text = "End of page · close zoom and add a page"
            return
        }
        origin = CGPoint(x: NoviPaperMetrics.margin(pageSize), y: next)
        setNeedsLayout()
    }
}

struct NoviNewPagePreview: UIViewRepresentable {
    let template: PaperTemplate
    let pageSize: CGSize
    func makeUIView(context: Context) -> NoviNewPagePreviewHost { NoviNewPagePreviewHost() }
    func updateUIView(_ view: NoviNewPagePreviewHost, context: Context) {
        view.paper.template = template
        view.pageSize = pageSize
        view.setNeedsLayout()
    }
}

final class NoviNewPagePreviewHost: UIView {
    let paper = NoviPaperBackground()
    var pageSize = CGSize(width: 1191, height: 1684)
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.105, alpha: 1)
        paper.clipsToBounds = true
        paper.layer.cornerRadius = 24
        paper.layer.cornerCurve = .continuous
        paper.layer.borderWidth = 0.75
        paper.layer.borderColor = UIColor(white: 0.90, alpha: 0.9).cgColor
        addSubview(paper)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
        super.layoutSubviews()
        // Keep the preview page aligned with the live notebook presentation.
        let top = max(safeAreaInsets.top, 20) + 94
        // Leave visible workspace for the floating bottom toolbar below the page.
        let bottom = max(safeAreaInsets.bottom, 16) + 92
        let area = CGSize(width: bounds.width, height: max(100, bounds.height - top - bottom))
        let scale = NoviPaperMetrics.fit(page: pageSize, viewport: area)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paper.bounds = CGRect(origin: .zero, size: pageSize)
        paper.transform = CGAffineTransform(scaleX: scale, y: scale)
        paper.center = CGPoint(x: bounds.midX, y: top + area.height / 2)
        // Match the live page's screen-space rule weight, and build the template
        // synchronously while this preview is still offscreen.
        paper.updateForZoom(scale)
        paper.setNeedsLayout()
        paper.layoutIfNeeded()
        CATransaction.commit()
    }
}
