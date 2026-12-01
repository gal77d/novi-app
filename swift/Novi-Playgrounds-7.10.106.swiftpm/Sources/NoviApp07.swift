import SwiftUI
import PhotosUI
import PencilKit
@preconcurrency import UIKit
@preconcurrency import PDFKit
import UniformTypeIdentifiers
import ImageIO
@preconcurrency import AVFoundation
import Speech
import AuthenticationServices
@preconcurrency import Vision

final class ZoomablePencilHost: UIView, UIScrollViewDelegate, UIPencilInteractionDelegate {
    let scrollView = UIScrollView()
    let pageView = UIView()
    let templateView = TemplateBackgroundUIView()
    let aiNoteImageView = UIImageView()
    let aiNotesView = AIHandwrittenNotesUIView()
    let canvas = NoviPageInkCanvasView(frame: .zero)
    let pageVisualContainer = NoviPageVisualContainerView()
    let writingZoom = NoviWritingZoomView()
    weak var inkController: NoviInkController?
    private let pencilInteraction = UIPencilInteraction()
    private var pageSize = CGSize(width: 900, height: 1160)
    private var isWhiteboard = false
    private var userHasZoomed = false
    private var positionedWhiteboardCentre = false
    private var pageTurnLocked = false
    var onSwipeNext: (() -> Void)?
    var onSwipePrevious: (() -> Void)?
    var onPageVisualsChanged: (([NoviPageVisual]) -> Void)?
    private var pageVisuals: [NoviPageVisual] = []
    private var pageVisualViews: [UUID: NoviPageVisualView] = [:]
    private var selectedPageVisualID: UUID?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.07, alpha: 1)
        let renderScale = max(UIScreen.main.scale, 2.5)
        layer.contentsScale = renderScale
        layer.allowsEdgeAntialiasing = true
        scrollView.layer.contentsScale = renderScale
        pageView.layer.contentsScale = renderScale
        templateView.layer.contentsScale = renderScale
        aiNoteImageView.layer.contentsScale = renderScale
        aiNotesView.layer.contentsScale = renderScale
        canvas.layer.contentsScale = renderScale
        pageVisualContainer.layer.contentsScale = renderScale
        canvas.layer.allowsEdgeAntialiasing = true
        pageView.layer.allowsEdgeAntialiasing = true
        scrollView.backgroundColor = UIColor(white: 0.07, alpha: 1)
        scrollView.delegate = self
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceVertical = true
        scrollView.alwaysBounceHorizontal = true
        scrollView.decelerationRate = .fast
        scrollView.delaysContentTouches = false
        scrollView.contentInsetAdjustmentBehavior = .never

        // Respect the Apple Pencil double-tap gesture without changing Novi's toolbar.
        pencilInteraction.delegate = self
        addInteraction(pencilInteraction)

        // Fingers navigate/zoom. Apple Pencil remains dedicated to ink.
        scrollView.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addSubview(scrollView)

        pageView.backgroundColor = .white
        pageView.layer.shadowColor = UIColor.black.cgColor
        pageView.layer.shadowOpacity = 0.42
        pageView.layer.shadowRadius = 18
        pageView.layer.shadowOffset = CGSize(width: 0, height: 8)
        scrollView.addSubview(pageView)
        pageView.addSubview(templateView)

        aiNoteImageView.isUserInteractionEnabled = false
        aiNoteImageView.backgroundColor = .clear
        aiNoteImageView.contentMode = .scaleToFill
        aiNoteImageView.clipsToBounds = true
        pageView.addSubview(aiNoteImageView)

        aiNotesView.isUserInteractionEnabled = false
        pageView.addSubview(aiNotesView)

        // Images live below the ink surface. Their view still receives finger
        // selection/manipulation because NoviPageInkCanvasView passes non-Pencil
        // hits through, while Apple Pencil strokes remain on top and visible.
        pageVisualContainer.backgroundColor = .clear
        pageVisualContainer.isUserInteractionEnabled = true
        pageView.addSubview(pageVisualContainer)

        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .pencilOnly
        canvas.isScrollEnabled = false
        canvas.panGestureRecognizer.isEnabled = false
        canvas.pinchGestureRecognizer?.isEnabled = false
        canvas.tool = PKInkingTool(.pen, color: .black, width: 1.7)
        pageView.addSubview(canvas)
        writingZoom.isHidden = true
        writingZoom.targetCanvas = canvas
        writingZoom.pageSizeProvider = { [weak self] in self?.pageSize ?? .zero }
        addSubview(writingZoom)

        // At normal fitted size, fingers belong to the native book pager outside this view.
        // Pinch remains available. Once zoomed in, one-finger pan belongs to this page again.
        scrollView.panGestureRecognizer.isEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        inkController?.togglePenEraser()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let deviceScale = window?.windowScene?.screen.scale ?? traitCollection.displayScale
        let renderScale = isWhiteboard
            ? max(deviceScale, 1.5)
            : max(deviceScale, 2.5)
        layer.contentsScale = renderScale
        scrollView.layer.contentsScale = renderScale
        pageView.layer.contentsScale = renderScale
        templateView.layer.contentsScale = renderScale
        aiNoteImageView.layer.contentsScale = renderScale
        aiNotesView.layer.contentsScale = renderScale
        canvas.layer.contentsScale = renderScale
        pageVisualContainer.layer.contentsScale = renderScale
        scrollView.frame = bounds
        let zoomHeight = min(210, max(150, bounds.height * 0.24))
        writingZoom.frame = CGRect(x: 18, y: bounds.height - zoomHeight - 18, width: bounds.width - 36, height: zoomHeight)
        pageView.frame = CGRect(origin: .zero, size: pageSize)
        templateView.frame = pageView.bounds
        aiNoteImageView.frame = pageView.bounds
        aiNotesView.frame = pageView.bounds
        canvas.frame = pageView.bounds
        pageVisualContainer.frame = pageView.bounds
        scrollView.contentSize = pageSize

        guard bounds.width > 1, bounds.height > 1 else { return }
        let fit = min(bounds.width / pageSize.width, bounds.height / pageSize.height)

        if isWhiteboard {
            // The canvas is huge, but it opens around its centre at a normal working zoom.
            let workingReference = CGSize(width: 1700, height: 1200)
            let workingScale = min(
                bounds.width / workingReference.width,
                bounds.height / workingReference.height
            )
            // Do not allow a zoom level that exposes the entire board boundary;
            // the white workspace should continue to feel spatial/infinite.
            scrollView.minimumZoomScale = max(0.05, workingScale * 0.16)
            scrollView.maximumZoomScale = max(workingScale * 8, 5.0)

            if !userHasZoomed {
                scrollView.zoomScale = max(scrollView.minimumZoomScale, workingScale)
                if !positionedWhiteboardCentre {
                    let scaledWidth = pageSize.width * scrollView.zoomScale
                    let scaledHeight = pageSize.height * scrollView.zoomScale
                    scrollView.contentOffset = CGPoint(
                        x: max(0, (scaledWidth - bounds.width) / 2),
                        y: max(0, (scaledHeight - bounds.height) / 2)
                    )
                    positionedWhiteboardCentre = true
                }
            }
        } else {
            let zoomOutFactor: CGFloat = 0.58
            scrollView.minimumZoomScale = max(0.035, fit * zoomOutFactor)
            scrollView.maximumZoomScale = max(fit * 6, 4.0)
            let initialScale = fit * 0.88
            if !userHasZoomed {
                scrollView.zoomScale = max(scrollView.minimumZoomScale, initialScale)
            }
        }

        centerPage()
        updateFingerPanOwnership()
    }

    func setWritingZoomVisible(_ visible: Bool) {
        guard !isWhiteboard else { writingZoom.isHidden = true; return }
        writingZoom.isHidden = !visible
        if visible { bringSubviewToFront(writingZoom); writingZoom.activate() }
    }

    func setPageGeometry(size: CGSize, isWhiteboard: Bool) {
        let valid = size.width > 100 && size.height > 100 ? size : CGSize(width: 900, height: 1160)
        if pageSize != valid || self.isWhiteboard != isWhiteboard {
            pageSize = valid
            self.isWhiteboard = isWhiteboard
            templateView.isWhiteboard = isWhiteboard
            userHasZoomed = false
            positionedWhiteboardCentre = false

            let workspace = isWhiteboard
                ? UIColor.white
                : UIColor(white: 0.07, alpha: 1)
            backgroundColor = workspace
            scrollView.backgroundColor = workspace
            pageView.layer.shadowOpacity = isWhiteboard ? 0 : 0.42
            setNeedsLayout()
        }
    }

    func setPageVisuals(_ visuals: [NoviPageVisual]) {
        guard visuals != pageVisuals else { return }
        pageVisuals = visuals
        rebuildPageVisualViews()
    }

    private func rebuildPageVisualViews() {
        let incoming = Set(pageVisuals.map(\.id))

        let staleIDs = pageVisualViews.keys.filter {
            !incoming.contains($0)
        }
        for id in staleIDs {
            pageVisualViews[id]?.setSelected(false)
            pageVisualViews[id]?.removeFromSuperview()
            pageVisualViews.removeValue(forKey: id)
        }

        for visual in pageVisuals {
            let view: NoviPageVisualView
            if let existing = pageVisualViews[visual.id] {
                view = existing
                view.frame = visual.frame
                view.updateImage(visual.imageData)
            } else {
                let created = NoviPageVisualView(visual: visual)
                created.pageBoundsProvider = { [weak self] in
                    self?.pageVisualContainer.bounds ?? .zero
                }
                created.onFrameCommitted = { [weak self] id, frame in
                    self?.commitVisualFrame(id: id, frame: frame)
                }
                created.onDelete = { [weak self] id in
                    self?.deletePageVisual(id: id)
                }
                created.onLockChanged = { [weak self] id, locked in
                    self?.mutateVisual(id) { $0.isLocked = locked }
                }
                created.onRotate = { [weak self] id in
                    guard let self,
                          let model = self.pageVisuals.first(where: { $0.id == id }) else { return }
                    created.transform = CGAffineTransform(rotationAngle: CGFloat((model.rotationDegrees ?? 0) * .pi / 180))
                }
                created.onRotationPreview = { _, degrees in
                    created.transform = CGAffineTransform(rotationAngle: CGFloat(degrees * .pi / 180))
                }
                created.onRotationCommitted = { [weak self] id, degrees in
                    self?.mutateVisual(id) {
                        $0.rotationDegrees = degrees.truncatingRemainder(dividingBy: 360)
                    }
                }
                created.onFront = { [weak self] id in self?.moveVisual(id, toFront: true) }
                created.onBack = { [weak self] id in self?.moveVisual(id, toFront: false) }
                created.onSelectionRequested = { [weak self] id in
                    self?.selectPageVisual(id)
                }

                // A one-finger drag on a selected object belongs to the object.
                // Ordinary two-finger pinches always belong to page zoom; only the
                // explicit Crop & Zoom mode is allowed to take that pinch instead.
                scrollView.panGestureRecognizer.require(toFail: created.moveGesture)
                created.onCropModeChanged = { [weak self] isCropping in
                    guard let pagePinch = self?.scrollView.pinchGestureRecognizer else { return }
                    // In ordinary mode the notebook pinch is never held hostage by
                    // an image recognizer. Crop mode temporarily owns the pinch.
                    pagePinch.isEnabled = !isCropping
                }

                pageVisualContainer.addSubview(created)
                pageVisualViews[visual.id] = created
                view = created
            }

            view.setSelected(visual.id == selectedPageVisualID)
            pageVisualContainer.bringSubviewToFront(view)
        }
    }

    private func selectPageVisual(_ id: UUID) {
        guard pageVisualViews[id] != nil else { return }
        selectedPageVisualID = id
        for (visualID, visualView) in pageVisualViews {
            visualView.setSelected(visualID == id)
        }
        if let selectedView = pageVisualViews[id] {
            pageVisualContainer.bringSubviewToFront(selectedView)
        }
    }

    private func commitVisualFrame(
        id: UUID,
        frame: CGRect
    ) {
        guard let index = pageVisuals.firstIndex(where: { $0.id == id }) else {
            return
        }
        pageVisuals[index].apply(frame)
        onPageVisualsChanged?(pageVisuals)
    }

    private func deletePageVisual(id: UUID) {
        pageVisuals.removeAll { $0.id == id }
        pageVisualViews[id]?.removeFromSuperview()
        pageVisualViews.removeValue(forKey: id)
        if selectedPageVisualID == id {
            selectedPageVisualID = nil
        }
        onPageVisualsChanged?(pageVisuals)
    }

    private func mutateVisual(_ id: UUID, change: (inout NoviPageVisual) -> Void) {
        guard let index = pageVisuals.firstIndex(where: { $0.id == id }) else { return }
        change(&pageVisuals[index])
        onPageVisualsChanged?(pageVisuals)
    }

    private func moveVisual(_ id: UUID, toFront: Bool) {
        guard let index = pageVisuals.firstIndex(where: { $0.id == id }) else { return }
        let visual = pageVisuals.remove(at: index)
        if toFront { pageVisuals.append(visual) } else { pageVisuals.insert(visual, at: 0) }
        rebuildPageVisualViews()
        onPageVisualsChanged?(pageVisuals)
    }

    func setTemplate(_ template: PaperTemplate) {
        templateView.template = template
        templateView.setNeedsDisplay()
    }

    func setAINote(_ note: NoviAINotePage?, imageData: Data?) {
        if let imageData, let image = UIImage(data: imageData) {
            aiNoteImageView.image = image
            aiNoteImageView.isHidden = false
            // The stored PNG is the canonical visual. Do not draw the live fallback
            // underneath it or the letters would appear doubled/heavier.
            aiNotesView.note = nil
            aiNotesView.isHidden = true
        } else {
            aiNoteImageView.image = nil
            aiNoteImageView.isHidden = true
            aiNotesView.isHidden = false
            if aiNotesView.note != note { aiNotesView.note = note }
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { pageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        refreshVectorDisplayScale()
        centerPage()
        updateFingerPanOwnership()
    }


    /// PencilKit keeps PKDrawing as vector stroke data. Updating layer scale at
    /// zoom boundaries prevents Core Animation from stretching an older cached
    /// surface while the page is magnified.
    private func refreshVectorDisplayScale() {
        guard !isWhiteboard else { return }
        let device = window?.windowScene?.screen.scale ?? traitCollection.displayScale
        let effective = min(10, max(device, device * scrollView.zoomScale))
        canvas.layer.contentsScale = effective
        templateView.layer.contentsScale = effective
        pageVisualContainer.layer.contentsScale = effective
        for visualView in pageVisualViews.values {
            visualView.refreshDisplayScale(effective)
        }
        canvas.layer.setNeedsDisplay()
        templateView.layer.setNeedsDisplay()
    }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        userHasZoomed = true
    }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if isWhiteboard {
            userHasZoomed = true
        } else {
            let fit = min(
                scrollView.bounds.width / max(pageSize.width, 1),
                scrollView.bounds.height / max(pageSize.height, 1)
            )
            let initialScale = fit * 0.88
            userHasZoomed = abs(scale - initialScale) > 0.02
        }
        updateFingerPanOwnership()
    }

    private func updateFingerPanOwnership() {
        if isWhiteboard {
            scrollView.panGestureRecognizer.isEnabled = true
            return
        }

        let fit = min(
            scrollView.bounds.width / max(pageSize.width, 1),
            scrollView.bounds.height / max(pageSize.height, 1)
        )
        let initialScale = fit * 0.88
        let nearInitialFit = abs(scrollView.zoomScale - initialScale) <= 0.02
        scrollView.panGestureRecognizer.isEnabled =
            userHasZoomed || !nearInitialFit
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pageTurnLocked = false
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard !pageTurnLocked else { return }

        let leftLimit = -scrollView.adjustedContentInset.left
        let rightLimit = max(leftLimit, scrollView.contentSize.width - scrollView.bounds.width + scrollView.adjustedContentInset.right)
        let atLeft = scrollView.contentOffset.x <= leftLimit + 34
        let atRight = scrollView.contentOffset.x >= rightLimit - 34
        let pageFitsHorizontally = scrollView.contentSize.width <= scrollView.bounds.width + 12
        let horizontalIntent = abs(velocity.x) > max(0.45, abs(velocity.y) * 1.15)

        guard horizontalIntent else { return }

        // UIScrollView velocity.x is positive when the finger swipes right -> left.
        // That is the natural "turn the page forward" gesture.
        if velocity.x > 0.45 && (atRight || pageFitsHorizontally) {
            pageTurnLocked = true
            targetContentOffset.pointee = scrollView.contentOffset
            DispatchQueue.main.async { [weak self] in self?.onSwipeNext?() }
            return
        }

        // Swipe left -> right to go back one page.
        if velocity.x < -0.45 && (atLeft || pageFitsHorizontally) {
            pageTurnLocked = true
            targetContentOffset.pointee = scrollView.contentOffset
            DispatchQueue.main.async { [weak self] in self?.onSwipePrevious?() }
        }
    }

    private func centerPage() {
        let horizontal = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
        let vertical = max(0, (scrollView.bounds.height - scrollView.contentSize.height) / 2)
        // When a notebook is zoomed in, UIScrollView otherwise places the physical top
        // edge directly underneath the floating toolbar. That looks like the paper has
        // been cut off. Keep a small dark workspace gutter at the top while leaving the
        // already-correct bottom boundary untouched.
        let top = isWhiteboard ? vertical : max(vertical, 76)
        scrollView.contentInset = UIEdgeInsets(top: top, left: horizontal, bottom: vertical, right: horizontal)
    }
}

/// A dedicated, large writing lane that commits native PKStrokes into a small
/// ruled region on the real page. The destination cursor advances horizontally
/// and wraps by the notebook's 30-point ruling.
final class NoviWritingZoomView: UIView, PKCanvasViewDelegate {
    let canvas = PKCanvasView()
    let titleLabel = UILabel()
    let nextLineButton = UIButton(type: .system)
    weak var targetCanvas: PKCanvasView?
    var pageSizeProvider: (() -> CGSize)?
    private var cursor = CGPoint(x: 44, y: 90)
    private var isCommitting = false
    private let destinationWidth: CGFloat = 500
    private let lineHeight: CGFloat = 30

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.98)
        layer.cornerRadius = 18
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 14
        titleLabel.text = "Writing Zoom · write large here"
        titleLabel.font = .preferredFont(forTextStyle: .caption1)
        titleLabel.textColor = .secondaryLabel
        addSubview(titleLabel)
        nextLineButton.setImage(UIImage(systemName: "return"), for: .normal)
        nextLineButton.addTarget(self, action: #selector(nextLine), for: .touchUpInside)
        addSubview(nextLineButton)
        canvas.backgroundColor = .white
        canvas.layer.cornerRadius = 12
        canvas.drawingPolicy = .pencilOnly
        canvas.tool = PKInkingTool(.pen, color: .black, width: 4.8)
        canvas.delegate = self
        addSubview(canvas)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        titleLabel.frame = CGRect(x: 16, y: 8, width: bounds.width - 80, height: 24)
        nextLineButton.frame = CGRect(x: bounds.width - 52, y: 4, width: 44, height: 32)
        canvas.frame = CGRect(x: 10, y: 38, width: bounds.width - 20, height: bounds.height - 48)
    }

    func activate() { canvas.becomeFirstResponder() }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isCommitting, let targetCanvas, !canvasView.drawing.strokes.isEmpty else { return }
        guard canvasView.drawing.bounds.width > 1 else { return }

        // Commit after the Pencil lifts; doing it synchronously while the stroke is
        // being predicted would duplicate PencilKit's coalesced samples.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(commitLane), object: nil)
        perform(#selector(commitLane), with: nil, afterDelay: 0.18)
    }

    @objc private func commitLane() {
        guard !isCommitting, let targetCanvas else { return }
        let source = canvas.drawing
        guard !source.strokes.isEmpty else { return }
        isCommitting = true
        let scale = destinationWidth / max(canvas.bounds.width, 1)
        var transform = CGAffineTransform(translationX: cursor.x, y: cursor.y)
        transform = transform.scaledBy(x: scale, y: scale)
        let placed = source.transformed(using: transform)
        targetCanvas.drawing.append(placed)

        let consumed = min(destinationWidth * 0.58, max(90, source.bounds.width * scale))
        cursor.x += consumed
        let pageWidth = pageSizeProvider?().width ?? 1180
        if cursor.x + destinationWidth > pageWidth - 44 { advanceLine() }
        canvas.drawing = PKDrawing()
        isCommitting = false
    }

    @objc private func nextLine() { commitLane(); advanceLine() }
    private func advanceLine() {
        cursor.x = 44
        cursor.y += lineHeight
        let pageHeight = pageSizeProvider?().height ?? 1527
        if cursor.y > pageHeight - 60 { cursor.y = 90 }
    }
}

struct TemplateOnlyPage: UIViewRepresentable {
    let template: PaperTemplate
    let isWhiteboard: Bool

    func makeUIView(context: Context) -> TemplateBackgroundUIView {
        let view = TemplateBackgroundUIView()
        view.template = template
        view.isWhiteboard = isWhiteboard
        view.setNeedsDisplay()
        return view
    }

    func updateUIView(_ view: TemplateBackgroundUIView, context: Context) {
        if view.template != template || view.isWhiteboard != isWhiteboard {
            view.template = template
            view.isWhiteboard = isWhiteboard
            view.setNeedsDisplay()
        }
    }
}

final class TemplateBackgroundUIView: UIView {
    override class var layerClass: AnyClass { CATiledLayer.self }

    var template: PaperTemplate = .blank { didSet { setNeedsDisplay() } }
    var isWhiteboard = false { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        contentMode = .redraw
        if let tiled = layer as? CATiledLayer {
            tiled.tileSize = CGSize(width: 512, height: 512)
            tiled.levelsOfDetail = 4
            tiled.levelsOfDetailBias = 4
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        let paper = isWhiteboard
            ? UIColor.white
            : UIColor(red: 1.0, green: 0.997, blue: 0.985, alpha: 1)
        paper.setFill()
        ctx.fill(rect)

        let line = UIColor.systemGray.withAlphaComponent(0.34)
        let subtle = UIColor.systemGray.withAlphaComponent(0.32)
        ctx.setLineWidth(1)

        switch template {
        case .blank:
            break

        case .ruled:
            // College-like ruling across nearly the full logical sheet.
            line.setStroke()
            let spacing: CGFloat = 30
            let left = isWhiteboard ? rect.minX : max(34, rect.minX)
            let right = isWhiteboard ? rect.maxX : min(bounds.width - 34, rect.maxX)
            var y = floor(rect.minY / spacing) * spacing
            if y < 0 { y = 0 }
            while y <= min(bounds.height, rect.maxY + spacing) {
                ctx.move(to: CGPoint(x: left, y: y))
                ctx.addLine(to: CGPoint(x: right, y: y))
                y += spacing
            }
            ctx.strokePath()

        case .grid:
            line.setStroke()
            let spacing: CGFloat = 30
            let horizontalLeft: CGFloat = isWhiteboard ? rect.minX : max(54, rect.minX)
            let horizontalRight: CGFloat = isWhiteboard ? rect.maxX : min(bounds.width - 54, rect.maxX)
            let verticalTop: CGFloat = isWhiteboard ? rect.minY : max(72, rect.minY)
            let verticalBottom: CGFloat = isWhiteboard ? rect.maxY : min(bounds.height - 54, rect.maxY)

            if horizontalRight > horizontalLeft && verticalBottom > verticalTop {
                var y = floor(verticalTop / spacing) * spacing
                while y <= verticalBottom + spacing {
                    if y >= verticalTop - spacing {
                        ctx.move(to: CGPoint(x: horizontalLeft, y: y))
                        ctx.addLine(to: CGPoint(x: horizontalRight, y: y))
                    }
                    y += spacing
                }
                var x = floor(horizontalLeft / spacing) * spacing
                while x <= horizontalRight + spacing {
                    if x >= horizontalLeft - spacing {
                        ctx.move(to: CGPoint(x: x, y: verticalTop))
                        ctx.addLine(to: CGPoint(x: x, y: verticalBottom))
                    }
                    x += spacing
                }
                ctx.strokePath()
            }

        case .dotted:
            subtle.setFill()
            let spacing: CGFloat = 30
            let left: CGFloat = isWhiteboard ? rect.minX : max(54, rect.minX)
            let right: CGFloat = isWhiteboard ? rect.maxX : min(bounds.width - 54, rect.maxX)
            let top: CGFloat = isWhiteboard ? rect.minY : max(72, rect.minY)
            let bottom: CGFloat = isWhiteboard ? rect.maxY : min(bounds.height - 54, rect.maxY)
            guard right > left, bottom > top else { return }

            var y = floor(top / spacing) * spacing
            while y <= bottom + spacing {
                var x = floor(left / spacing) * spacing
                while x <= right + spacing {
                    if x >= left - 1 && y >= top - 1 {
                        ctx.fillEllipse(
                            in: CGRect(x: x - 1.35, y: y - 1.35, width: 2.7, height: 2.7)
                        )
                    }
                    x += spacing
                }
                y += spacing
            }

        case .cornell:
            line.setStroke()
            let left: CGFloat = 54
            let right: CGFloat = bounds.width - 54
            let headerY: CGFloat = 126
            let cueX: CGFloat = 240
            let footerY: CGFloat = bounds.height - 150

            if rect.minY <= headerY && rect.maxY >= headerY {
                ctx.move(to: CGPoint(x: left, y: headerY))
                ctx.addLine(to: CGPoint(x: right, y: headerY))
            }
            if rect.minX <= cueX && rect.maxX >= cueX {
                ctx.move(to: CGPoint(x: cueX, y: headerY))
                ctx.addLine(to: CGPoint(x: cueX, y: footerY))
            }
            if rect.minY <= footerY && rect.maxY >= footerY {
                ctx.move(to: CGPoint(x: left, y: footerY))
                ctx.addLine(to: CGPoint(x: right, y: footerY))
            }

            let spacing: CGFloat = 38
            var y = headerY + spacing
            while y < footerY {
                if y >= rect.minY - spacing && y <= rect.maxY + spacing {
                    ctx.move(to: CGPoint(x: max(cueX + 20, rect.minX), y: y))
                    ctx.addLine(to: CGPoint(x: min(right, rect.maxX), y: y))
                }
                y += spacing
            }
            ctx.strokePath()
        }
    }
}

struct PaperBackground: View {
    let template: PaperTemplate
    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 1, green: 0.995, blue: 0.975)))
                let line = Color.gray.opacity(0.22)
                switch template {
                case .blank: break
                case .ruled:
                    var path = Path(); stride(from: 32.0, through: size.height, by: 32.0).forEach { y in path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)) }; context.stroke(path, with: .color(line), lineWidth: 1)
                case .grid:
                    var path = Path(); stride(from: 28.0, through: size.height, by: 28.0).forEach { y in path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)) }; stride(from: 28.0, through: size.width, by: 28.0).forEach { x in path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)) }; context.stroke(path, with: .color(line), lineWidth: 1)
                case .dotted:
                    for y in stride(from: 28.0, through: size.height, by: 28.0) { for x in stride(from: 28.0, through: size.width, by: 28.0) { context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(Color.gray.opacity(0.35))) } }
                case .cornell:
                    var path = Path(); stride(from: 32.0, through: size.height, by: 32.0).forEach { y in path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)) }; path.move(to: CGPoint(x: size.width * 0.24, y: 0)); path.addLine(to: CGPoint(x: size.width * 0.24, y: size.height)); context.stroke(path, with: .color(line), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

struct PagesSheet: View {
    @EnvironmentObject var store: NoviStore
    let bookID: UUID
    @Binding var currentPageID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var pagePendingDeletion: UUID?
    @State private var pendingPageNumber = 0

    var body: some View {
        NavigationStack {
            List {
                if let book = store.notebook(bookID) {
                    ForEach(Array(book.pages.enumerated()), id: \.element.id) { index, page in
                        HStack(spacing: 12) {
                            Button {
                                currentPageID = page.id
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Text("Page \(index + 1)")
                                    Spacer()
                                    Text(page.template.rawValue)
                                        .foregroundStyle(.secondary)
                                    if currentPageID == page.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                pagePendingDeletion = page.id
                                pendingPageNumber = index + 1
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14, weight: .semibold))
                                    .frame(width: 34, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(book.pages.count <= 1)
                            .opacity(book.pages.count <= 1 ? 0.28 : 1)
                            .accessibilityLabel("Delete Page \(index + 1)")
                        }
                    }
                }
            }
            .navigationTitle("Pages")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert(
                "Delete Page \(pendingPageNumber)?",
                isPresented: Binding(
                    get: { pagePendingDeletion != nil },
                    set: { if !$0 { pagePendingDeletion = nil } }
                )
            ) {
                Button("Cancel", role: .cancel) {
                    pagePendingDeletion = nil
                }
                Button("Delete", role: .destructive) {
                    guard let pageID = pagePendingDeletion else { return }
                    let deletingCurrentPage = currentPageID == pageID
                    let nextPageID = store.deletePage(bookID: bookID, pageID: pageID)
                    let currentStillExists = currentPageID.flatMap { selected in
                        store.notebook(bookID)?.pages.contains(where: { $0.id == selected })
                    } ?? false

                    if deletingCurrentPage || !currentStillExists {
                        currentPageID = nextPageID
                    }
                    pagePendingDeletion = nil
                }
            } message: {
                Text("This permanently removes the page, including its handwriting, notes and inserted visuals.")
            }
        }
    }
}


// MARK: - Novi intelligence: Apple on-device stack
// No API key and no paid cloud account are required.
// - Foundation Models powers Teacher, Study, and lecturer-question generation.
// - Vision reads handwriting from PencilKit pages on-device.
// - SpeechAnalyzer transcribes long lecture recordings on-device.

struct NoviChatMessage: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: String
    var content: String
}

/// Compact internal transport for AI Pen.
/// The transport is NEVER shown verbatim in Teacher. It carries only the user's
/// selected text, the chosen action, and a small amount of local page context.
struct NoviAIPenRequest: Codable, Equatable {
    static let prefix = "NOVI_AI_PEN_V2:"

    var action: String
    var selection: String
    var pageContext: String

    var transport: String {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else {
            return Self.prefix
        }
        return Self.prefix + json
    }

    static func decodeTransport(_ raw: String) -> NoviAIPenRequest? {
        guard raw.hasPrefix(prefix) else { return nil }
        let json = String(raw.dropFirst(prefix.count))
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(NoviAIPenRequest.self, from: data)
    }

    var displayText: String {
        let cleanSelection = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanSelection.isEmpty
            ? "AI Pen · \(action)"
            : "AI Pen · \(action)\n\(cleanSelection)"
    }
}


enum NoviAcademicWebResearch {
    /// Lightweight academic web context for Teacher and AI Pen.
    /// Study/Practice/Flashcards never call this path.
    static func research(question: String, contextHint: String = "") async -> String {
        let clean = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let hint = contextHint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 3 else { return "" }

        let searchText = [clean, hint]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let boundedSearch = String(searchText.prefix(320))

        var components = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrsearch", value: boundedSearch),
            URLQueryItem(name: "gsrlimit", value: "3"),
            URLQueryItem(name: "prop", value: "extracts"),
            URLQueryItem(name: "exintro", value: "1"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "exchars", value: "750"),
            URLQueryItem(name: "format", value: "json")
        ]

        guard let url = components.url else { return "" }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.cachePolicy = .reloadRevalidatingCacheData
        request.setValue(
            "Novi/1.0 (educational tutor; iPad Swift Playgrounds)",
            forHTTPHeaderField: "User-Agent"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let query = root["query"] as? [String: Any],
                  let pages = query["pages"] as? [String: Any] else {
                return ""
            }

            var rows: [(index: Int, text: String)] = []
            for value in pages.values {
                guard let page = value as? [String: Any] else { continue }
                let title = (page["title"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let extract = (page["extract"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, !extract.isEmpty else { continue }
                let index = page["index"] as? Int ?? Int.max
                rows.append((index, "\(title): \(extract)"))
            }

            return rows
                .sorted { $0.index < $1.index }
                .prefix(2)
                .map { $0.text }
                .joined(separator: "\n\n")
        } catch {
            // Teacher still has the model's broader academic knowledge if the network
            // is unavailable. Never make an internet failure break Teacher.
            return ""
        }
    }
}
