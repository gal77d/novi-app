import SwiftUI
import PhotosUI
import PencilKit
@preconcurrency import UIKit
@preconcurrency import PDFKit
import UniformTypeIdentifiers
import ImageIO
@preconcurrency import AVFoundation
import FoundationModels
import Speech
import AuthenticationServices
@preconcurrency import Vision

enum NoviEraserMode: String, CaseIterable, Identifiable {
    case pixel = "Pixel"
    case stroke = "Stroke"

    var id: String { rawValue }
}

enum NoviInkTool: String, CaseIterable, Identifiable {
    case pen = "Pen"
    case pencil = "Pencil"
    case highlighter = "Highlighter"
    case eraser = "Eraser"
    case lasso = "Lasso"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .pencil: return "pencil"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        }
    }

    var isInking: Bool {
        self == .pen || self == .pencil || self == .highlighter
    }
}

enum NoviInkProfile: Equatable {
    case notebook
    case whiteboard

    var minimumWidth: Double {
        switch self {
        case .notebook: return 0.3
        case .whiteboard: return 1.0
        }
    }

    var maximumWidth: Double {
        switch self {
        case .notebook: return 1.5
        case .whiteboard: return 6.0
        }
    }

    var defaultWidth: Double {
        switch self {
        case .notebook: return 0.75
        case .whiteboard: return 3.8
        }
    }

    var presets: [Double] {
        switch self {
        case .notebook: return [0.3, 0.75, 1.0, 1.5]
        case .whiteboard: return [1.5, 3.0, 4.5, 6.0]
        }
    }
}

@MainActor
final class NoviInkController: ObservableObject {
    let profile: NoviInkProfile
    @Published var selectedTool: NoviInkTool = .pen { didSet { applyTool() } }
    @Published var color: Color = .black { didSet { applyTool() } }
    @Published var width: Double { didSet { applyTool() } }
    @Published var penBehavior: NoviInkBehavior { didSet {
        UserDefaults.standard.set(penBehavior.rawValue, forKey: settingsKey("behavior"))
        applyTool()
    } }
    @Published var stabilization: Double { didSet {
        let clamped = min(100, max(0, stabilization))
        if clamped != stabilization { stabilization = clamped; return }
        UserDefaults.standard.set(clamped, forKey: settingsKey("stabilization"))
        applyTool()
    } }
    @Published var eraserMode: NoviEraserMode = .pixel { didSet { applyTool() } }
    @Published var eraserWidth: Double = 24 { didSet { applyTool() } }
    @Published var drawWithFinger = false { didSet { applyDrawingPolicy() } }
    @Published var drawAndHoldEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "novi.pen.drawAndHold.enabled") == nil { return true }
        return UserDefaults.standard.bool(forKey: "novi.pen.drawAndHold.enabled")
    }() {
        didSet {
            UserDefaults.standard.set(drawAndHoldEnabled, forKey: "novi.pen.drawAndHold.enabled")
            paperHost?.syncTool()
        }
    }
    @Published var scribbleToEraseEnabled = UserDefaults.standard.object(forKey: "novi.pen.scribbleErase") as? Bool ?? true {
        didSet { UserDefaults.standard.set(scribbleToEraseEnabled, forKey: "novi.pen.scribbleErase") }
    }
    @Published var writingZoomEnabled = false {
        didSet {
            activeHost?.setWritingZoomVisible(writingZoomEnabled)
            paperHost?.setWritingZoomVisible(writingZoomEnabled)
        }
    }

    @Published var selectedTeacherImage: UIImage?
    private weak var activeCanvas: PKCanvasView?
    private weak var activeHost: ZoomablePencilHost?
    private weak var paperHost: NoviPaperHost?

    init(profile: NoviInkProfile = .notebook) {
        self.profile = profile
        self.width = profile.defaultWidth
        let prefix = profile == .whiteboard ? "whiteboard" : "notebook"
        let defaults = UserDefaults.standard

        // Migrate only the old high-latency 58% default. Preserve any value the
        // user deliberately chose. Eight percent gives slight jitter cleanup while
        // keeping fast handwriting visually attached to the Pencil tip.
        if !defaults.bool(forKey: "novi.ink.lowLatencyDefault.v2") {
            for profileName in ["notebook", "whiteboard"] {
                let key = "novi.ink.\(profileName).stabilization"
                let existing = defaults.object(forKey: key).map { _ in defaults.double(forKey: key) }
                if existing == nil || abs((existing ?? 58) - 58) < 0.001 {
                    defaults.set(8.0, forKey: key)
                }
            }
            defaults.set(true, forKey: "novi.ink.lowLatencyDefault.v2")
        }

        let behaviorKey = "novi.ink.\(prefix).behavior"
        let stabilizationKey = "novi.ink.\(prefix).stabilization"
        self.penBehavior = defaults.string(forKey: behaviorKey).flatMap(NoviInkBehavior.init(rawValue:)) ?? .ballpoint
        self.stabilization = defaults.object(forKey: stabilizationKey) == nil
            ? 8
            : min(100, max(0, defaults.double(forKey: stabilizationKey)))
    }

    private func settingsKey(_ leaf: String) -> String {
        let prefix = profile == .whiteboard ? "whiteboard" : "notebook"
        return "novi.ink.\(prefix).\(leaf)"
    }

    func attach(_ canvas: PKCanvasView) {
        let changedCanvas = activeCanvas !== canvas
        if changedCanvas { activeCanvas = canvas }
        activeHost = canvas.superview?.superview?.superview as? ZoomablePencilHost
        paperHost = canvas.superview as? NoviPaperHost
        // SwiftUI calls updateUIView after saves and state changes. Reassigning
        // a PKTool on every update can interrupt a live Pencil sequence; only
        // install it when this controller actually changes canvases. Tool and
        // colour changes still apply immediately through their property hooks.
        if changedCanvas {
            selectedTeacherImage = nil
            (canvas as? NoviPipelineCanvas)?.installTeacherSelectionCapture { [weak self] image in
                self?.selectedTeacherImage = image
            }
            applyDrawingPolicy()
            applyTool()
            activeHost?.setWritingZoomVisible(writingZoomEnabled)
            paperHost?.setWritingZoomVisible(writingZoomEnabled)
        }
        if !canvas.isFirstResponder { canvas.becomeFirstResponder() }
    }

    func detach(_ canvas: PKCanvasView) {
        if activeCanvas === canvas { activeCanvas = nil }
        (canvas as? NoviPipelineCanvas)?.configureInkingPipeline(.disabled)
        if canvas.isFirstResponder { canvas.resignFirstResponder() }
    }

    func choose(_ tool: NoviInkTool) { selectedTeacherImage = nil; selectedTool = tool }
    func setColor(_ newColor: Color) { color = newColor }
    func setEraserWidth(_ newWidth: Double) { eraserWidth = newWidth }

    func togglePenEraser() {
        selectedTool = selectedTool == .eraser ? .pen : .eraser
    }

    func undo() { activeCanvas?.undoManager?.undo() }
    func redo() { activeCanvas?.undoManager?.redo() }

    private func applyDrawingPolicy() {
        activeCanvas?.drawingPolicy = drawWithFinger ? .anyInput : .pencilOnly
    }

    private func applyTool() {
        guard let canvas = activeCanvas else { return }
        defer { paperHost?.syncTool() }

        // The experimental NoviMetal writer is permanently out of the production
        // handwriting path. Re-enable PencilKit defensively in case this canvas was
        // restored from one of those builds.
        (canvas as? NoviPipelineCanvas)?.configureInkingPipeline(.disabled)
        canvas.isDrawingEnabled = true
        canvas.drawingGestureRecognizer.isEnabled = true

        let uiColor = UIColor(color)
        let clampedWidth = max(profile.minimumWidth, min(profile.maximumWidth, width))
        switch selectedTool {
        case .pen:
            canvas.tool = PKInkingTool(penBehavior.inkType, color: uiColor, width: clampedWidth)
        case .pencil:
            canvas.tool = PKInkingTool(.pencil, color: uiColor, width: clampedWidth)
        case .highlighter:
            canvas.tool = PKInkingTool(.marker, color: uiColor.withAlphaComponent(0.45), width: max(8.0, width * 3.2))
        case .eraser:
            switch eraserMode {
            case .pixel:
                canvas.tool = PKEraserTool(.bitmap, width: CGFloat(max(6, min(80, eraserWidth))))
            case .stroke:
                canvas.tool = PKEraserTool(.vector)
            }
        case .lasso:
            canvas.tool = PKLassoTool()
        }
    }
}

struct NoviInkToolbar: View {
    @ObservedObject var controller: NoviInkController
    var lightSurface = false
    var onAskSelection: ((UIImage) -> Void)? = nil
    @State private var showSettings = false

    private let favorites: [Color] = [.black, .blue, .red, .green, .purple]
    private var toolbarBackground: Color { lightSurface ? .white : Color(red: 0.07, green: 0.08, blue: 0.10) }
    private var toolbarForeground: Color { lightSurface ? .black : .white }
    private var toolbarStroke: Color { lightSurface ? Color.black.opacity(0.10) : Color.white.opacity(0.12) }

    private func eraserSizeLabel(_ value: Double) -> String {
        switch value {
        case ..<16: return "S"
        case ..<30: return "M"
        case ..<52: return "L"
        default: return "XL"
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            ForEach(NoviInkTool.allCases) { tool in
                Button {
                    if controller.selectedTool == tool &&
                        (tool.isInking || tool == .eraser) {
                        showSettings = true
                    } else {
                        controller.choose(tool)
                    }
                } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .background(
                            controller.selectedTool == tool ? Color.accentColor.opacity(0.13) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .foregroundStyle(
                    controller.selectedTool == tool
                        ? Color.accentColor
                        : toolbarForeground
                )
                .accessibilityLabel(tool.rawValue)
            }

            if controller.selectedTool == .lasso, let image = controller.selectedTeacherImage {
                Button("Ask Novi", systemImage: "sparkles") { onAskSelection?(image) }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .foregroundStyle(.white)
                    .background(Color.accentColor, in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityHint("Ask about the selected notebook area")
            }
            Divider().frame(height: 22)

            Button { controller.undo() } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .foregroundStyle(toolbarForeground)
            .accessibilityLabel("Undo")

            Button { controller.redo() } label: {
                Image(systemName: "arrow.uturn.forward").frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .foregroundStyle(toolbarForeground)
            .accessibilityLabel("Redo")

            if controller.selectedTool.isInking || controller.selectedTool == .eraser {
                Divider().frame(height: 22)
                Button { showSettings = true } label: {
                    Group {
                        if controller.selectedTool == .eraser {
                            Image(systemName: "eraser")
                                .font(.system(size: 15, weight: .semibold))
                        } else {
                            Circle()
                                .fill(controller.color)
                                .frame(width: 18, height: 18)
                                .overlay(Circle().stroke(Color.primary.opacity(0.18), lineWidth: 1))
                        }
                    }
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .foregroundStyle(toolbarForeground)
                .accessibilityLabel(controller.selectedTool == .eraser ? "Eraser settings" : "Ink settings")
                .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(controller.selectedTool.rawValue).font(.headline)

                        if controller.selectedTool == .eraser {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Eraser type")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                Picker("Eraser type", selection: $controller.eraserMode) {
                                    ForEach(NoviEraserMode.allCases) { mode in
                                        Text(mode.rawValue).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 240)
                            }

                            if controller.eraserMode == .pixel {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text("Size")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("\(Int(controller.eraserWidth))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }

                                    HStack(spacing: 8) {
                                        ForEach([10.0, 22.0, 40.0, 64.0], id: \.self) { value in
                                            Button(eraserSizeLabel(value)) {
                                                controller.setEraserWidth(value)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .tint(
                                                abs(controller.eraserWidth - value) < 0.5
                                                    ? Color.accentColor
                                                    : Color.secondary
                                            )
                                        }
                                    }

                                    Slider(value: $controller.eraserWidth, in: 6...80, step: 1)
                                        .frame(width: 240)
                                }

                                Text("Pixel eraser removes only the part of a stroke you touch.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Stroke eraser removes a whole stroke when you touch it.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            if controller.selectedTool == .pen {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Pen behavior")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Picker("Pen behavior", selection: $controller.penBehavior) {
                                        ForEach(NoviInkBehavior.allCases) { behavior in
                                            Text(behavior.rawValue).tag(behavior)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .frame(width: 300)
                                    HStack {
                                        Text("Smoothing").font(.caption)
                                        Slider(value: $controller.stabilization, in: 0...100)
                                            .accessibilityLabel("Pen smoothing")
                                    }
                                    Text("Ballpoint is stable and even. Pressure Pen responds to Pencil pressure. Fountain Pen has a calligraphy edge.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Thickness")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 8) {
                                    ForEach(controller.profile.presets, id: \.self) { value in
                                        Button(widthLabel(value)) { controller.width = value }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                    }
                                }
                                Slider(
                                    value: $controller.width,
                                    in: controller.profile.minimumWidth...controller.profile.maximumWidth,
                                    step: controller.profile == .notebook ? 0.05 : 0.1
                                )
                                    .frame(width: 240)
                            }

                            VStack(alignment: .leading, spacing: 9) {
                                Text("Color")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 12) {
                                    ForEach(Array(favorites.enumerated()), id: \.offset) { _, color in
                                        Button { controller.setColor(color) } label: {
                                            Circle()
                                                .fill(color)
                                                .frame(width: 25, height: 25)
                                                .overlay(Circle().stroke(Color.primary.opacity(0.16), lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    ColorPicker("More", selection: $controller.color, supportsOpacity: false)
                                        .labelsHidden()
                                }
                            }
                        }

                        Toggle("Scribble to erase", isOn: $controller.scribbleToEraseEnabled)
                        Toggle("Draw & Hold shapes", isOn: $controller.drawAndHoldEnabled)
                            .font(.subheadline)

                        Text("Draw a line, circle, ellipse, rectangle or upright triangle, then hold still until you feel a tap. Lift the Pencil to keep the clean shape. Undo restores the previous drawing.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Toggle("Draw with finger", isOn: $controller.drawWithFinger)
                            .font(.subheadline)

                        Text("Apple Pencil pen strokes use native PencilKit; finger drawing remains optional so page navigation stays predictable.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(18)
                    .presentationCompactAdaptation(.popover)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            Capsule().fill(toolbarBackground)
        }
        .overlay(
            Capsule().stroke(
                toolbarStroke,
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        .fixedSize()
    }

    private func widthLabel(_ value: Double) -> String {
        if abs(value - 0.75) < 0.001 { return "0.75" }
        return String(format: "%.1f", value)
    }
}

struct PencilCanvas: UIViewRepresentable {
    let template: PaperTemplate
    let pageSize: CGSize
    let isWhiteboard: Bool
    let drawingData: Data
    let aiNote: NoviAINotePage?
    let aiNoteImageData: Data?
    let pageVisuals: [NoviPageVisual]
    let isActive: Bool
    @ObservedObject var inkController: NoviInkController
    let onDrawingChanged: (Data) -> Void
    let onPageVisualsChanged: ([NoviPageVisual]) -> Void
    let onSwipeNext: () -> Void
    let onSwipePrevious: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onDrawingChanged: onDrawingChanged
        )
    }

    func makeUIView(context: Context) -> ZoomablePencilHost {
        let host = ZoomablePencilHost()
        host.inkController = inkController
        host.canvas.delegate = context.coordinator
        host.onSwipeNext = onSwipeNext
        host.onSwipePrevious = onSwipePrevious
        host.setPageGeometry(size: pageSize, isWhiteboard: isWhiteboard)
        host.setTemplate(template)
        host.setAINote(aiNote, imageData: aiNoteImageData)
        host.onPageVisualsChanged = onPageVisualsChanged
        host.setPageVisuals(pageVisuals)
        if let drawing = try? PKDrawing(data: drawingData) { host.canvas.drawing = drawing }
        if isActive {
            DispatchQueue.main.async { inkController.attach(host.canvas) }
        }
        return host
    }

    func updateUIView(_ host: ZoomablePencilHost, context: Context) {
        context.coordinator.onDrawingChanged = onDrawingChanged
        host.inkController = inkController
        host.onSwipeNext = onSwipeNext
        host.onSwipePrevious = onSwipePrevious
        host.setPageGeometry(size: pageSize, isWhiteboard: isWhiteboard)
        host.setTemplate(template)
        host.setAINote(aiNote, imageData: aiNoteImageData)
        host.onPageVisualsChanged = onPageVisualsChanged
        host.setPageVisuals(pageVisuals)
        if isActive && host.window != nil {
            inkController.attach(host.canvas)
        } else {
            inkController.detach(host.canvas)
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var onDrawingChanged: (Data) -> Void
        private var saveWork: DispatchWorkItem?

        init(
            onDrawingChanged: @escaping (Data) -> Void
        ) {
            self.onDrawingChanged = onDrawingChanged
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            // Serialize only after ink has paused. Serializing the full PKDrawing on every
            // Pencil event was the main avoidable source of latency on longer notes.
            saveWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak canvasView] in
                guard let self, let canvasView else { return }
                self.onDrawingChanged(canvasView.drawing.dataRepresentation())
            }
            saveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }

        func flush(_ canvasView: PKCanvasView) {
            saveWork?.cancel()
            saveWork = nil
            onDrawingChanged(canvasView.drawing.dataRepresentation())
        }
    }

    static func dismantleUIView(_ host: ZoomablePencilHost, coordinator: Coordinator) {
        coordinator.flush(host.canvas)
    }
}

final class NoviPageInkCanvasView: PKCanvasView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let touches = event?.allTouches, !touches.isEmpty else {
            return super.hitTest(point, with: event)
        }

        if touches.contains(where: { $0.type == .pencil }) {
            return super.hitTest(point, with: event)
        }

        // "Draw with finger" must keep its literal meaning, including over an
        // inserted image. When it is off, one finger belongs to object controls.
        if drawingPolicy == .anyInput,
           touches.count == 1,
           touches.contains(where: { $0.type == .direct }) {
            return super.hitTest(point, with: event)
        }

        // Direct fingers and pointer/trackpad input belong to the object layer
        // beneath us. UIScrollView's ancestor recognizers still receive the
        // same touches for normal page pan and pinch-to-zoom.
        return nil
    }
}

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
