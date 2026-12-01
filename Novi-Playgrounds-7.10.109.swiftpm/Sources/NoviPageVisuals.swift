import Foundation
@preconcurrency import UIKit

/// Persistent, independently editable visual placed on a normal notebook page.
/// Coordinates are stored in the notebook page's own coordinate system so the
/// object naturally follows the page when the user pans or zooms.
struct NoviPageVisual: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var imageData: Data
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var rotationDegrees: Double? = nil
    var isLocked: Bool? = nil
    var stackingOrder: Int? = nil
    // Optional fields preserve backwards compatibility with notebooks saved before Visual 2.0.
    var objectKind: NoviVisualObjectKind? = nil
    var smartMetadata: NoviSmartVisualMetadata? = nil
    var crop: NoviNormalizedCrop? = nil
    // Optional original text for pasted text objects. Older notebooks decode without it.
    var textContent: String? = nil

    var effectiveObjectKind: NoviVisualObjectKind { objectKind ?? .ordinaryImage }
    var isSmartVisual: Bool { effectiveObjectKind == .smartVisual && smartMetadata != nil }

    var frame: CGRect {
        CGRect(
            x: x,
            y: y,
            width: width,
            height: height
        )
    }

    mutating func apply(_ frame: CGRect) {
        x = frame.origin.x
        y = frame.origin.y
        width = frame.size.width
        height = frame.size.height
    }
}

enum NoviPageVisualImageRenderer {
    static func displayedImage(_ image: UIImage?, crop: NoviNormalizedCrop?) -> UIImage? {
        guard let image, let crop else { return image }
        let normalized = crop.clamped()

        // Normalize orientation before converting normalized page crop coordinates to
        // source pixels. This avoids mirrored/rotated crops from Camera Roll images.
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = max(1, image.scale)
        format.opaque = false
        let upright = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        guard let cgImage = upright.cgImage else { return image }

        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        var pixelRect = CGRect(
            x: CGFloat(normalized.x) * width,
            y: CGFloat(normalized.y) * height,
            width: CGFloat(normalized.width) * width,
            height: CGFloat(normalized.height) * height
        ).integral
        pixelRect = pixelRect.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard pixelRect.width >= 1,
              pixelRect.height >= 1,
              let cropped = cgImage.cropping(to: pixelRect) else { return image }
        return UIImage(cgImage: cropped, scale: upright.scale, orientation: .up)
    }
}

/// Only interactive children consume touches. Pencil touches deliberately pass
/// through to PencilKit, so students can still write over/around an inserted visual.
final class NoviPageVisualContainerView: UIView {
    private let verticalGuide = UIView()
    private let horizontalGuide = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        [verticalGuide, horizontalGuide].forEach { guide in
            guide.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.72)
            guide.isUserInteractionEnabled = false
            guide.isHidden = true
            addSubview(guide)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showGuides(verticalX: CGFloat?, horizontalY: CGFloat?) {
        if let verticalX {
            verticalGuide.frame = CGRect(x: verticalX - 0.5, y: 0, width: 1, height: bounds.height)
            verticalGuide.isHidden = false
            bringSubviewToFront(verticalGuide)
        } else {
            verticalGuide.isHidden = true
        }

        if let horizontalY {
            horizontalGuide.frame = CGRect(x: 0, y: horizontalY - 0.5, width: bounds.width, height: 1)
            horizontalGuide.isHidden = false
            bringSubviewToFront(horizontalGuide)
        } else {
            horizontalGuide.isHidden = true
        }
    }

    override func hitTest(
        _ point: CGPoint,
        with event: UIEvent?
    ) -> UIView? {
        // The whole interaction layer is transparent to Apple Pencil, not just the
        // image child. This guarantees a selected image, its handles, and its floating
        // controls can never become a Pencil target instead of the PKCanvasView.
        if event?.allTouches?.contains(where: { $0.type == .pencil }) == true {
            return nil
        }

        for child in subviews.reversed() {
            let local = child.convert(point, from: self)
            if let hit = child.hitTest(local, with: event) {
                return hit
            }
        }
        return nil
    }
}

/// Keeps the visible resize control small while giving a finger a forgiving,
/// Goodnotes-style target. The parent Visual view already allows hit-testing
/// outside its bounds, so these expanded targets also work at corners/edges.
private final class NoviVisualResizeHandleView: UIView {
    private let minimumTouchSize = CGSize(width: 44, height: 44)

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let horizontalExpansion = max(0, (minimumTouchSize.width - bounds.width) / 2)
        let verticalExpansion = max(0, (minimumTouchSize.height - bounds.height) / 2)
        return bounds
            .insetBy(dx: -horizontalExpansion, dy: -verticalExpansion)
            .contains(point)
    }
}


final class NoviPageVisualView:
    UIView,
    UIGestureRecognizerDelegate
{
    // The normal notebook routes body gestures on the canvas, so the image's
    // transparent hit area cannot block PencilKit. Other hosts keep their behavior.
    var bodyReceivesTouches = true
    private enum ResizeAnchor: String, CaseIterable, Hashable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        var isCorner: Bool {
            switch self {
            case .topLeft, .topRight, .bottomRight, .bottomLeft: return true
            default: return false
            }
        }
    }

    let visualID: UUID
    let imageView = UIImageView()

    // Kept as properties because older canvas code references these names.
    let deleteButton = UIButton(type: .system)
    let resizeHandle = UIImageView()
    let controls = UIStackView()
    let duplicateButton = UIButton(type: .system)
    let cropButton = UIButton(type: .system)
    let smartButton = UIButton(type: .system)
    let sourceButton = UIButton(type: .system)

    private let imageOptionsButton = UIButton(type: .system)
    private let cutButton = UIButton(type: .system)
    private let moreButton = UIButton(type: .system)
    private let cropCancelButton = UIButton(type: .system)
    private let cropDoneButton = UIButton(type: .system)
    private let rotationHandle = UIView()
    private let rotationStem = UIView()
    private let cropHint = UILabel()
    private let cropBoundaryLayer = CAShapeLayer()
    private let cropShadeTop = UIView()
    private let cropShadeBottom = UIView()
    private let cropShadeLeft = UIView()
    private let cropShadeRight = UIView()
    private var selectionHandles: [ResizeAnchor: NoviVisualResizeHandleView] = [:]

    var onFrameCommitted: ((UUID, CGRect) -> Void)?
    var onFramePreview: ((UUID, CGRect) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onLockChanged: ((UUID, Bool) -> Void)?
    var onRotate: ((UUID) -> Void)?
    var onRotationPreview: ((UUID, Double) -> Void)?
    var onRotationCommitted: ((UUID, Double) -> Void)?
    var onFront: ((UUID) -> Void)?
    var onBack: ((UUID) -> Void)?
    var onDuplicate: ((UUID) -> Void)?
    var onCropChanged: ((UUID, NoviNormalizedCrop?) -> Void)?
    var onCropPreview: ((UUID, NoviNormalizedCrop?) -> Void)?
    var onCropModeChanged: ((Bool) -> Void)?
    var onSelectionRequested: ((UUID) -> Void)?
    var onImageEditRequested: ((UUID) -> Void)?
    var onSmartAction: ((UUID, NoviSmartVisualAction) -> Void)?
    var onOpenSource: ((URL) -> Void)?
    var pageBoundsProvider: (() -> CGRect)?
    var visiblePageRectProvider: (() -> CGRect)?
    var alignmentProvider: ((UUID, CGRect) -> NoviVisualAlignmentResult)?
    var onAlignmentChanged: ((CGFloat?, CGFloat?) -> Void)?

    private(set) lazy var moveGesture = UIPanGestureRecognizer(
        target: self,
        action: #selector(handleMove(_:))
    )

    // The object no longer owns two-finger pinch for ordinary selection.
    // Page zoom always wins. Crop mode has its own explicit pinch recognizer.
    private(set) lazy var pinchGesture = UIPinchGestureRecognizer(
        target: self,
        action: #selector(handlePinch(_:))
    )
    private(set) lazy var selectionTapGesture = UITapGestureRecognizer(
        target: self,
        action: #selector(selectTapped)
    )

    private lazy var cropPanGesture = UIPanGestureRecognizer(
        target: self,
        action: #selector(handleCropPan(_:))
    )
    // Exposed read-only so the page zoom recognizer can yield only while Crop &
    // Zoom is active. In ordinary mode the recognizer is disabled and a pinch
    // beginning on the image immediately belongs to the notebook page.
    private(set) lazy var cropPinchGesture = UIPinchGestureRecognizer(
        target: self,
        action: #selector(handleCropPinch(_:))
    )
    private lazy var rotationGesture = UIPanGestureRecognizer(
        target: self,
        action: #selector(handleRotation(_:))
    )

    private var startFrame: CGRect = .zero
    private var startPinchFrame: CGRect = .zero
    private var selected = false { didSet { updateSelectionUI() } }
    private var locked: Bool
    private let smartVisual: Bool
    private let smartMetadata: NoviSmartVisualMetadata?
    private let sourceURL: URL?
    private let textContent: String?
    private var crop: NoviNormalizedCrop?
    private var cropMode = false
    private var cropStart = NoviNormalizedCrop.full
    private var cropOriginal: NoviNormalizedCrop?
    private var cropResizeStartRect = CGRect.zero
    private var rotationDegrees: Double
    private var rotationStartDegrees: Double = 0
    private var rotationStartAngle: CGFloat = 0

    var isCropping: Bool { cropMode }

    init(visual: NoviPageVisual) {
        self.visualID = visual.id
        self.locked = visual.isLocked ?? false
        self.smartVisual = visual.isSmartVisual
        self.smartMetadata = visual.smartMetadata
        self.sourceURL = visual.smartMetadata.flatMap { NoviVisualSourcePresentation.sourceURL($0) }
        self.crop = visual.crop
        self.textContent = visual.textContent
        self.rotationDegrees = visual.rotationDegrees ?? 0
        super.init(frame: visual.frame)

        isAccessibilityElement = true
        accessibilityTraits = [.image]
        if let metadata = visual.smartMetadata {
            accessibilityLabel = metadata.accessibilitySummary
                ?? NoviSmartVisualAccessibility.summary(
                    topic: metadata.topicLock.requestedTopic,
                    representation: metadata.representation,
                    nodes: metadata.semanticNodes,
                    source: metadata.source
                )
            accessibilityHint = "Tap to select. Use the toolbar below to crop, duplicate, arrange, or open Smart Visual actions."
        } else if visual.effectiveObjectKind == .text {
            accessibilityLabel = visual.textContent ?? "Pasted text"
            accessibilityHint = "Tap with the object tool to select this text object."
        } else {
            accessibilityLabel = visual.title.isEmpty ? "Image" : visual.title
            accessibilityHint = "Tap with the object tool to select this image."
        }

        backgroundColor = .clear
        clipsToBounds = false
        layer.borderWidth = 0
        layer.borderColor = UIColor.systemBlue.cgColor
        layer.shadowOpacity = 0

        imageView.image = UIImage(data: visual.imageData)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.backgroundColor = .clear
        imageView.isUserInteractionEnabled = false
        addSubview(imageView)
        applyCropAppearance()

        [cropShadeTop, cropShadeBottom, cropShadeLeft, cropShadeRight].forEach { shade in
            shade.backgroundColor = UIColor.black.withAlphaComponent(0.48)
            shade.isUserInteractionEnabled = false
            shade.isHidden = true
            addSubview(shade)
        }
        cropBoundaryLayer.fillColor = UIColor.clear.cgColor
        cropBoundaryLayer.strokeColor = UIColor.white.cgColor
        cropBoundaryLayer.lineWidth = 2
        cropBoundaryLayer.lineDashPattern = [6, 4]
        cropBoundaryLayer.isHidden = true
        layer.addSublayer(cropBoundaryLayer)

        configureSelectionHandles()
        configureRotationHandle()
        configureToolbar()
        configureGestures()

        transform = CGAffineTransform(rotationAngle: CGFloat(rotationDegrees * .pi / 180))
        updateSelectionUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Selection chrome

    private func configureSelectionHandles() {
        for anchor in ResizeAnchor.allCases {
            let handle = NoviVisualResizeHandleView()
            handle.backgroundColor = .white
            handle.layer.borderColor = UIColor.systemBlue.cgColor
            handle.layer.borderWidth = 2
            handle.layer.cornerRadius = anchor.isCorner ? 2.5 : 9
            handle.layer.shadowColor = UIColor.black.cgColor
            handle.layer.shadowOpacity = 0.10
            handle.layer.shadowRadius = 2
            handle.layer.shadowOffset = .zero
            handle.isHidden = true
            handle.isUserInteractionEnabled = true
            handle.accessibilityLabel = "Resize image"

            let gesture = UIPanGestureRecognizer(target: self, action: #selector(handleAnchoredResize(_:)))
            gesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            gesture.maximumNumberOfTouches = 1
            gesture.name = anchor.rawValue
            gesture.delegate = self
            handle.addGestureRecognizer(gesture)

            selectionHandles[anchor] = handle
            addSubview(handle)
        }

        // Preserve the old public resizeHandle property without showing the former
        // blue corner button. Existing callers can keep compiling.
        resizeHandle.isHidden = true
        resizeHandle.isUserInteractionEnabled = false
        addSubview(resizeHandle)
    }

    private func configureRotationHandle() {
        rotationStem.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.85)
        rotationStem.isHidden = true
        addSubview(rotationStem)

        rotationHandle.backgroundColor = .white
        rotationHandle.layer.borderColor = UIColor.systemBlue.cgColor
        rotationHandle.layer.borderWidth = 2
        rotationHandle.layer.cornerRadius = 19
        rotationHandle.layer.shadowColor = UIColor.black.cgColor
        rotationHandle.layer.shadowOpacity = 0.12
        rotationHandle.layer.shadowRadius = 4
        rotationHandle.layer.shadowOffset = CGSize(width: 0, height: 2)
        rotationHandle.isHidden = true
        rotationHandle.isUserInteractionEnabled = true

        let symbol = UIImageView(image: UIImage(systemName: "arrow.triangle.2.circlepath"))
        symbol.tintColor = .systemBlue
        symbol.contentMode = .scaleAspectFit
        symbol.frame = CGRect(x: 8, y: 8, width: 22, height: 22)
        symbol.isUserInteractionEnabled = false
        rotationHandle.addSubview(symbol)

        rotationGesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        rotationGesture.maximumNumberOfTouches = 1
        rotationGesture.delegate = self
        rotationHandle.addGestureRecognizer(rotationGesture)
        addSubview(rotationHandle)
    }

    private func toolbarButton(
        systemName: String,
        accessibility: String,
        action: Selector
    ) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(
            UIImage(systemName: systemName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)),
            for: .normal
        )
        button.tintColor = .white
        button.accessibilityLabel = accessibility
        button.addTarget(self, action: action, for: .touchUpInside)
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        return button
    }

    private func configureObjectButton(
        _ button: UIButton,
        title: String,
        systemName: String,
        tint: UIColor = .white,
        action: Selector? = nil
    ) {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: systemName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)
        )
        config.baseForegroundColor = tint
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        button.configuration = config
        button.accessibilityLabel = title
        button.accessibilityHint = "Double-tap to \(title.lowercased()) this Visual"
        if let action {
            button.addTarget(self, action: action, for: .touchUpInside)
        }
        button.widthAnchor.constraint(equalToConstant: 56).isActive = true
    }

    private func configureToolbar() {
        controls.axis = .horizontal
        controls.spacing = 1
        controls.alignment = .center
        controls.distribution = .fill
        controls.backgroundColor = UIColor(white: 0.095, alpha: 0.97)
        controls.layer.cornerRadius = 28
        controls.layer.shadowColor = UIColor.black.cgColor
        controls.layer.shadowOpacity = 0.34
        controls.layer.shadowRadius = 14
        controls.layer.shadowOffset = CGSize(width: 0, height: 6)
        controls.isHidden = true
        controls.layoutMargins = UIEdgeInsets(top: 5, left: 9, bottom: 5, right: 9)
        controls.isLayoutMarginsRelativeArrangement = true

        // Keep the normal image bar focused on the actions students use constantly.
        // Direct Pencil annotation and page zoom are normal notebook interactions now,
        // so there is no separate "Zoom & Annotate" mode to enter.
        configureObjectButton(cropButton, title: "Crop", systemName: "crop", action: #selector(cropTapped))
        configureObjectButton(cutButton, title: "Copy", systemName: "doc.on.doc", action: #selector(copyTapped))
        configureObjectButton(duplicateButton, title: "Duplicate", systemName: "square.on.square", action: #selector(duplicateTapped))
        configureObjectButton(deleteButton, title: "Delete", systemName: "trash", tint: .systemRed, action: #selector(deleteTapped))
        configureObjectButton(moreButton, title: "More", systemName: "ellipsis.circle")
        moreButton.showsMenuAsPrimaryAction = true

        var cancelConfig = UIButton.Configuration.plain()
        cancelConfig.title = "Cancel"
        cancelConfig.baseForegroundColor = .white
        cancelConfig.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
        cropCancelButton.configuration = cancelConfig
        cropCancelButton.accessibilityLabel = "Cancel crop"
        cropCancelButton.addTarget(self, action: #selector(cancelCropTapped), for: .touchUpInside)

        var doneConfig = UIButton.Configuration.filled()
        doneConfig.title = "Done"
        doneConfig.baseBackgroundColor = .systemBlue
        doneConfig.baseForegroundColor = .white
        doneConfig.cornerStyle = .capsule
        doneConfig.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 18, bottom: 9, trailing: 18)
        cropDoneButton.configuration = doneConfig
        cropDoneButton.accessibilityLabel = "Apply crop"
        cropDoneButton.addTarget(self, action: #selector(doneCropTapped), for: .touchUpInside)

        [cropButton, cutButton, duplicateButton, deleteButton, moreButton, cropCancelButton, cropDoneButton].forEach {
            controls.addArrangedSubview($0)
        }
        addSubview(controls)
        rebuildMoreMenu()

        cropHint.text = "Drag handles · drag inside to reposition · pinch to zoom"
        cropHint.font = .systemFont(ofSize: 12, weight: .semibold)
        cropHint.textColor = .white
        cropHint.backgroundColor = UIColor(white: 0.10, alpha: 0.94)
        cropHint.textAlignment = .center
        cropHint.layer.cornerRadius = 12
        cropHint.clipsToBounds = true
        cropHint.isHidden = true
        addSubview(cropHint)
    }

    private func rebuildMoreMenu() {
        var actions: [UIMenuElement] = [
            UIAction(title: "Annotate image", image: UIImage(systemName: "pencil.tip.crop.circle")) { [weak self] _ in
                guard let self else { return }
                self.onImageEditRequested?(self.visualID)
            },
            UIAction(
                title: locked ? "Unlock" : "Lock",
                image: UIImage(systemName: locked ? "lock.open" : "lock")
            ) { [weak self] _ in
                guard let self else { return }
                self.locked.toggle()
                self.onLockChanged?(self.visualID, self.locked)
                self.rebuildMoreMenu()
                self.updateSelectionUI()
            },
            UIAction(title: "Bring to Front", image: UIImage(systemName: "square.3.layers.3d.top.filled")) { [weak self] _ in
                guard let self else { return }
                self.onFront?(self.visualID)
            },
            UIAction(title: "Send to Back", image: UIImage(systemName: "square.3.layers.3d.bottom.filled")) { [weak self] _ in
                guard let self else { return }
                self.onBack?(self.visualID)
            },
            UIAction(title: "Rotate 90°", image: UIImage(systemName: "rotate.right")) { [weak self] _ in
                guard let self, !self.locked else { return }
                self.rotationDegrees = (self.rotationDegrees + 90).truncatingRemainder(dividingBy: 360)
                self.transform = CGAffineTransform(rotationAngle: CGFloat(self.rotationDegrees * .pi / 180))
                self.onRotationPreview?(self.visualID, self.rotationDegrees)
                self.onRotationCommitted?(self.visualID, self.rotationDegrees)
            }
        ]

        if crop != nil {
            actions.append(
                UIAction(title: "Reset Crop", image: UIImage(systemName: "arrow.counterclockwise")) { [weak self] _ in
                    guard let self, !self.locked else { return }
                    self.crop = nil
                    self.cropMode = false
                    self.applyCropAppearance()
                    self.updateSelectionUI()
                    self.onCropPreview?(self.visualID, nil)
                    self.onCropChanged?(self.visualID, nil)
                }
            )
        }

        if smartVisual {
            let smartActions = NoviSmartVisualAction.allCases.map { action in
                UIAction(title: action.rawValue, image: UIImage(systemName: action.systemImage)) { [weak self] _ in
                    guard let self else { return }
                    self.onSmartAction?(self.visualID, action)
                }
            }
            actions.append(UIMenu(title: "Smart Visual", image: UIImage(systemName: "sparkles"), children: smartActions))
        }

        if sourceURL != nil {
            actions.append(
                UIAction(title: "Open Source", image: UIImage(systemName: "link")) { [weak self] _ in
                    guard let self, let sourceURL = self.sourceURL else { return }
                    self.onOpenSource?(sourceURL)
                }
            )
        }

        moreButton.menu = UIMenu(children: actions)
    }

    private func configureGestures() {
        let direct = NSNumber(value: UITouch.TouchType.direct.rawValue)

        moveGesture.allowedTouchTypes = [direct]
        moveGesture.maximumNumberOfTouches = 1
        moveGesture.delegate = self
        addGestureRecognizer(moveGesture)

        // Disabled in ordinary object mode so two-finger gestures always zoom the page.
        pinchGesture.allowedTouchTypes = [direct]
        pinchGesture.isEnabled = false
        pinchGesture.delegate = self
        addGestureRecognizer(pinchGesture)

        cropPanGesture.allowedTouchTypes = [direct]
        cropPanGesture.maximumNumberOfTouches = 1
        cropPanGesture.isEnabled = false
        cropPanGesture.delegate = self
        addGestureRecognizer(cropPanGesture)

        cropPinchGesture.allowedTouchTypes = [direct]
        cropPinchGesture.isEnabled = false
        cropPinchGesture.delegate = self
        addGestureRecognizer(cropPinchGesture)

        selectionTapGesture.allowedTouchTypes = [direct]
        selectionTapGesture.numberOfTouchesRequired = 1
        selectionTapGesture.delegate = self
        addGestureRecognizer(selectionTapGesture)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds

        let selectionRect = cropMode ? cropEditingRect() : bounds
        let corner: CGFloat = 22
        let mid: CGFloat = 18
        func frame(center point: CGPoint, size: CGFloat) -> CGRect {
            CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
        }

        selectionHandles[.topLeft]?.frame = frame(center: CGPoint(x: selectionRect.minX, y: selectionRect.minY), size: corner)
        selectionHandles[.top]?.frame = frame(center: CGPoint(x: selectionRect.midX, y: selectionRect.minY), size: mid)
        selectionHandles[.topRight]?.frame = frame(center: CGPoint(x: selectionRect.maxX, y: selectionRect.minY), size: corner)
        selectionHandles[.right]?.frame = frame(center: CGPoint(x: selectionRect.maxX, y: selectionRect.midY), size: mid)
        selectionHandles[.bottomRight]?.frame = frame(center: CGPoint(x: selectionRect.maxX, y: selectionRect.maxY), size: corner)
        selectionHandles[.bottom]?.frame = frame(center: CGPoint(x: selectionRect.midX, y: selectionRect.maxY), size: mid)
        selectionHandles[.bottomLeft]?.frame = frame(center: CGPoint(x: selectionRect.minX, y: selectionRect.maxY), size: corner)
        selectionHandles[.left]?.frame = frame(center: CGPoint(x: selectionRect.minX, y: selectionRect.midY), size: mid)

        rotationStem.frame = .zero
        rotationHandle.frame = .zero

        if cropMode {
            layoutCropOverlay(cropRect: selectionRect)
        } else {
            cropBoundaryLayer.isHidden = true
            [cropShadeTop, cropShadeBottom, cropShadeLeft, cropShadeRight].forEach { $0.isHidden = true }
        }

        let toolbarWidth: CGFloat = cropMode ? 210 : 300
        let toolbarHeight: CGFloat = cropMode ? 58 : 66
        let visiblePage = visiblePageRectProvider?() ?? (pageBoundsProvider?() ?? CGRect(origin: .zero, size: bounds.size))
        let logical = logicalFrame
        let visibleLocal = visiblePage.offsetBy(dx: -logical.minX, dy: -logical.minY)
        let minToolbarX = visibleLocal.minX + 8
        let maxToolbarX = max(minToolbarX, visibleLocal.maxX - toolbarWidth - 8)
        let proposedX = selectionRect.midX - toolbarWidth / 2
        let toolbarX = min(max(proposedX, minToolbarX), maxToolbarX)

        let belowY = selectionRect.maxY + 18
        let aboveY = selectionRect.minY - toolbarHeight - 18
        let toolbarY: CGFloat
        if belowY + toolbarHeight <= visibleLocal.maxY - 8 {
            toolbarY = belowY
        } else if aboveY >= visibleLocal.minY + 8 {
            toolbarY = aboveY
        } else {
            toolbarY = min(max(belowY, visibleLocal.minY + 8), max(visibleLocal.minY + 8, visibleLocal.maxY - toolbarHeight - 8))
        }
        controls.frame = CGRect(x: toolbarX, y: toolbarY, width: toolbarWidth, height: toolbarHeight)

        let hintWidth = min(max(220, selectionRect.width), 340)
        let hintX = min(max(selectionRect.midX - hintWidth / 2, visibleLocal.minX + 8), max(visibleLocal.minX + 8, visibleLocal.maxX - hintWidth - 8))
        var hintY = selectionRect.minY - 36
        if hintY < visibleLocal.minY + 8 { hintY = selectionRect.maxY + 8 }
        cropHint.frame = CGRect(x: hintX, y: hintY, width: hintWidth, height: 28)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        var interactive = bounds.insetBy(dx: -32, dy: -32)
        if !controls.isHidden { interactive = interactive.union(controls.frame.insetBy(dx: -12, dy: -12)) }
        if !cropHint.isHidden { interactive = interactive.union(cropHint.frame.insetBy(dx: -8, dy: -8)) }
        for handle in selectionHandles.values where !handle.isHidden {
            interactive = interactive.union(handle.frame.insetBy(dx: -16, dy: -16))
        }
        return interactive.contains(point)
    }

    /// Pencil touches always pass through to PencilKit so ink can be written directly
    /// over an image/Visual. Two-finger page zoom is handled by the ancestor object layer.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if event?.allTouches?.contains(where: { $0.type == .pencil }) == true {
            return nil
        }

        let interactive: [UIView] = Array(selectionHandles.values)
            + [controls, rotationHandle, cropHint]
        for child in interactive where !child.isHidden {
            let local = child.convert(point, from: self)
            if let hit = child.hitTest(local, with: event) { return hit }
        }

        guard (bodyReceivesTouches || cropMode), bounds.contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }

    func updateImage(_ data: Data) {
        imageView.image = UIImage(data: data)
    }

    /// Reconcile the interaction view with the persisted model after undo/redo or
    /// an external page-model refresh. Frame/z-order are owned by NoviPaperHost.
    func synchronizeState(from visual: NoviPageVisual) {
        locked = visual.isLocked ?? false
        crop = visual.crop
        rotationDegrees = visual.rotationDegrees ?? 0
        applyCropAppearance()
        updateSelectionUI()
    }

    /// Keep the original UIImage as the source while asking Core Animation to
    /// redraw it at the page's current magnification. This avoids stretching a
    /// stale, low-scale backing surface when a student pinches into a diagram.
    func refreshDisplayScale(_ scale: CGFloat) {
        let safeScale = min(12, max(UIScreen.main.scale, scale))
        layer.contentsScale = safeScale
        imageView.layer.contentsScale = safeScale
        layer.setNeedsDisplay()
        imageView.layer.setNeedsDisplay()
    }

    func setSelected(_ value: Bool) {
        if !value && cropMode {
            cancelCropSession()
        }
        selected = value
    }

    /// If a page-navigation gesture begins after a one-finger object move has already
    /// started, restore the object to its gesture-start frame before the page takes over.
    /// This prevents the first finger of a pinch/pan from nudging the selected image.
    func cancelMoveForPageNavigation() {
        guard moveGesture.state == .began || moveGesture.state == .changed else { return }
        applyLogicalFrame(startFrame)
        moveGesture.isEnabled = false
        moveGesture.isEnabled = selected && !locked && !cropMode
    }

    private func updateSelectionUI() {
        layer.borderWidth = selected && !cropMode ? 2 : 0
        layer.borderColor = UIColor.systemBlue.cgColor

        let showHandles = selected && !locked
        for (anchor, handle) in selectionHandles {
            // Ordinary resize keeps the image's proportions. Edge-only stretching
            // remains available only when explicitly editing the crop.
            handle.isHidden = !showHandles || (!cropMode && !anchor.isCorner)
            handle.layer.borderColor = (cropMode ? UIColor.white : UIColor.systemBlue).cgColor
            handle.backgroundColor = cropMode ? UIColor.systemBlue : UIColor.white
        }

        rotationStem.isHidden = true
        rotationHandle.isHidden = true
        controls.isHidden = !selected
        cropHint.isHidden = !(selected && cropMode)

        moveGesture.isEnabled = selected && !locked && !cropMode
        cropPanGesture.isEnabled = selected && !locked && cropMode
        cropPinchGesture.isEnabled = selected && !locked && cropMode

        [cropButton, cutButton, duplicateButton, deleteButton, moreButton].forEach { $0.isHidden = cropMode }
        cropCancelButton.isHidden = !cropMode
        cropDoneButton.isHidden = !cropMode

        cropButton.isEnabled = !locked
        cutButton.isEnabled = !locked
        duplicateButton.isEnabled = true
        deleteButton.isEnabled = !locked
        moreButton.isEnabled = true

        // The image itself normally stays in the lower bitmap layer so PencilKit ink
        // renders above it. Crop mode temporarily shows the full source in this upper
        // editor view; the saved page bitmap is not changed until Done.
        imageView.isHidden = !cropMode
        if cropMode {
            imageView.contentMode = .scaleAspectFit
            imageView.layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }

        rebuildMoreMenu()
        setNeedsLayout()
    }

    // MARK: - Toolbar actions

    @objc private func selectTapped() {
        onSelectionRequested?(visualID)
    }

    @objc private func duplicateTapped() {
        onDuplicate?(visualID)
    }

    @objc private func copyTapped() {
        if let textContent, !textContent.isEmpty {
            UIPasteboard.general.string = textContent
        } else if let image = NoviPageVisualImageRenderer.displayedImage(imageView.image, crop: crop) {
            UIPasteboard.general.image = image
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    @objc private func cropTapped() {
        guard !locked, !cropMode else { return }
        beginCropSession()
    }

    @objc private func cancelCropTapped() {
        cancelCropSession()
    }

    @objc private func doneCropTapped() {
        guard cropMode else { return }
        let committed = crop
        cropOriginal = nil
        cropMode = false
        onCropModeChanged?(false)
        applyCropAppearance()
        updateSelectionUI()
        onCropPreview?(visualID, committed)
        onCropChanged?(visualID, committed)
    }

    @objc private func deleteTapped() {
        guard !locked else { return }
        if cropMode { cancelCropSession() }
        onDelete?(visualID)
    }

    private func beginCropSession() {
        cropOriginal = crop
        crop = (crop ?? NoviNormalizedCrop.full).clamped()
        cropStart = crop ?? .full
        cropMode = true
        onCropModeChanged?(true)
        applyCropAppearance()
        updateSelectionUI()
    }

    private func cancelCropSession() {
        guard cropMode else { return }
        let original = cropOriginal
        crop = original
        cropOriginal = nil
        cropMode = false
        onCropModeChanged?(false)
        applyCropAppearance()
        updateSelectionUI()
        onCropPreview?(visualID, original)
    }

    // MARK: - Crop gestures

    @objc private func handleCropPan(_ recognizer: UIPanGestureRecognizer) {
        guard cropMode else { return }
        let imageRect = imageContentRect()
        guard imageRect.width > 1, imageRect.height > 1 else { return }
        if recognizer.state == .began { cropStart = crop ?? .full }

        let translation = recognizer.translation(in: self)
        var next = cropStart
        next.x += Double(translation.x / imageRect.width)
        next.y += Double(translation.y / imageRect.height)
        crop = next.clamped()
        setNeedsLayout()
    }

    @objc private func handleCropPinch(_ recognizer: UIPinchGestureRecognizer) {
        guard cropMode else { return }
        if recognizer.state == .began { cropStart = crop ?? .full }
        let scale = max(0.45, min(6.0, Double(recognizer.scale)))
        let newWidth = cropStart.width / scale
        let newHeight = cropStart.height / scale
        let centerX = cropStart.x + cropStart.width / 2
        let centerY = cropStart.y + cropStart.height / 2
        crop = NoviNormalizedCrop(
            x: centerX - newWidth / 2,
            y: centerY - newHeight / 2,
            width: newWidth,
            height: newHeight
        ).clamped()
        setNeedsLayout()
    }

    private func applyCropAppearance() {
        // The upper image view is only visible while cropping and always displays the
        // original source. The lower notebook bitmap applies the committed crop.
        imageView.contentMode = .scaleAspectFit
        imageView.layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        imageView.clipsToBounds = true
        layer.borderColor = UIColor.systemBlue.cgColor
        setNeedsLayout()
    }

    private func imageContentRect() -> CGRect {
        guard let image = imageView.image,
              image.size.width > 0,
              image.size.height > 0,
              bounds.width > 0,
              bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private func cropEditingRect() -> CGRect {
        let source = crop ?? .full
        let imageRect = imageContentRect()
        return CGRect(
            x: imageRect.minX + CGFloat(source.x) * imageRect.width,
            y: imageRect.minY + CGFloat(source.y) * imageRect.height,
            width: CGFloat(source.width) * imageRect.width,
            height: CGFloat(source.height) * imageRect.height
        )
    }

    private func normalizedCrop(from rect: CGRect) -> NoviNormalizedCrop {
        let imageRect = imageContentRect()
        guard imageRect.width > 1, imageRect.height > 1 else { return .full }
        return NoviNormalizedCrop(
            x: Double((rect.minX - imageRect.minX) / imageRect.width),
            y: Double((rect.minY - imageRect.minY) / imageRect.height),
            width: Double(rect.width / imageRect.width),
            height: Double(rect.height / imageRect.height)
        ).clamped()
    }

    private func layoutCropOverlay(cropRect: CGRect) {
        let imageRect = imageContentRect()
        let topHeight = max(0, cropRect.minY - imageRect.minY)
        let bottomHeight = max(0, imageRect.maxY - cropRect.maxY)
        let leftWidth = max(0, cropRect.minX - imageRect.minX)
        let rightWidth = max(0, imageRect.maxX - cropRect.maxX)

        cropShadeTop.frame = CGRect(x: imageRect.minX, y: imageRect.minY, width: imageRect.width, height: topHeight)
        cropShadeBottom.frame = CGRect(x: imageRect.minX, y: cropRect.maxY, width: imageRect.width, height: bottomHeight)
        cropShadeLeft.frame = CGRect(x: imageRect.minX, y: cropRect.minY, width: leftWidth, height: cropRect.height)
        cropShadeRight.frame = CGRect(x: cropRect.maxX, y: cropRect.minY, width: rightWidth, height: cropRect.height)
        [cropShadeTop, cropShadeBottom, cropShadeLeft, cropShadeRight].forEach { $0.isHidden = false }

        cropBoundaryLayer.frame = bounds
        cropBoundaryLayer.path = UIBezierPath(rect: cropRect).cgPath
        cropBoundaryLayer.isHidden = false
    }

    private func handleCropResize(_ recognizer: UIPanGestureRecognizer, anchor: ResizeAnchor) {
        let imageRect = imageContentRect()
        guard imageRect.width > 1, imageRect.height > 1 else { return }
        if recognizer.state == .began { cropResizeStartRect = cropEditingRect() }

        let translation = recognizer.translation(in: self)
        var rect = cropResizeStartRect
        let minimumWidth = max(44, imageRect.width * 0.18)
        let minimumHeight = max(44, imageRect.height * 0.18)

        switch anchor {
        case .topLeft:
            let x = min(rect.maxX - minimumWidth, max(imageRect.minX, rect.minX + translation.x))
            let y = min(rect.maxY - minimumHeight, max(imageRect.minY, rect.minY + translation.y))
            rect = CGRect(x: x, y: y, width: rect.maxX - x, height: rect.maxY - y)
        case .top:
            let y = min(rect.maxY - minimumHeight, max(imageRect.minY, rect.minY + translation.y))
            rect = CGRect(x: rect.minX, y: y, width: rect.width, height: rect.maxY - y)
        case .topRight:
            let maxX = max(rect.minX + minimumWidth, min(imageRect.maxX, rect.maxX + translation.x))
            let y = min(rect.maxY - minimumHeight, max(imageRect.minY, rect.minY + translation.y))
            rect = CGRect(x: rect.minX, y: y, width: maxX - rect.minX, height: rect.maxY - y)
        case .right:
            let maxX = max(rect.minX + minimumWidth, min(imageRect.maxX, rect.maxX + translation.x))
            rect.size.width = maxX - rect.minX
        case .bottomRight:
            let maxX = max(rect.minX + minimumWidth, min(imageRect.maxX, rect.maxX + translation.x))
            let maxY = max(rect.minY + minimumHeight, min(imageRect.maxY, rect.maxY + translation.y))
            rect.size = CGSize(width: maxX - rect.minX, height: maxY - rect.minY)
        case .bottom:
            let maxY = max(rect.minY + minimumHeight, min(imageRect.maxY, rect.maxY + translation.y))
            rect.size.height = maxY - rect.minY
        case .bottomLeft:
            let x = min(rect.maxX - minimumWidth, max(imageRect.minX, rect.minX + translation.x))
            let maxY = max(rect.minY + minimumHeight, min(imageRect.maxY, rect.maxY + translation.y))
            rect = CGRect(x: x, y: rect.minY, width: rect.maxX - x, height: maxY - rect.minY)
        case .left:
            let x = min(rect.maxX - minimumWidth, max(imageRect.minX, rect.minX + translation.x))
            rect = CGRect(x: x, y: rect.minY, width: rect.maxX - x, height: rect.height)
        }

        crop = normalizedCrop(from: rect)
        setNeedsLayout()
    }

    // MARK: - Move / resize / rotate

    @objc private func handleMove(_ recognizer: UIPanGestureRecognizer) {
        guard let superview else { return }

        if recognizer.state == .began {
            startFrame = logicalFrame
        }

        let translation = recognizer.translation(in: superview)
        var proposed = startFrame.offsetBy(dx: translation.x, dy: translation.y)
        proposed = clamped(proposed)

        if let aligned = alignmentProvider?(visualID, proposed) {
            proposed = aligned.frame
            onAlignmentChanged?(aligned.verticalGuideX, aligned.horizontalGuideY)
        }

        applyLogicalFrame(proposed)

        if recognizer.state == .ended || recognizer.state == .cancelled || recognizer.state == .failed {
            onAlignmentChanged?(nil, nil)
            onFrameCommitted?(visualID, logicalFrame)
        }
    }

    // Retained only for API compatibility. Ordinary pinch belongs to page zoom.
    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {}

    @objc private func handleAnchoredResize(_ recognizer: UIPanGestureRecognizer) {
        guard !locked,
              let name = recognizer.name,
              let anchor = ResizeAnchor(rawValue: name) else { return }

        if cropMode {
            handleCropResize(recognizer, anchor: anchor)
            return
        }

        guard let superview else { return }
        if recognizer.state == .began {
            startFrame = logicalFrame
        }

        let translation = recognizer.translation(in: superview)
        var proposed = startFrame
        let minimumWidth: CGFloat = 120
        let minimumHeight: CGFloat = 70

        if anchor.isCorner {
            // Project the total drag from gesture start onto the corner's diagonal.
            // This makes both horizontal and vertical movement resize the Visual,
            // preserves its aspect ratio, and avoids cumulative drift.
            let horizontalDirection: CGFloat = (anchor == .topLeft || anchor == .bottomLeft) ? -1 : 1
            let verticalDirection: CGFloat = (anchor == .topLeft || anchor == .topRight) ? -1 : 1
            let widthSquared = startFrame.width * startFrame.width
            let heightSquared = startFrame.height * startFrame.height
            let scaleDelta = (
                horizontalDirection * translation.x * startFrame.width
                + verticalDirection * translation.y * startFrame.height
            ) / max(1, widthSquared + heightSquared)
            let minimumScale = max(
                minimumWidth / max(1, startFrame.width),
                minimumHeight / max(1, startFrame.height)
            )
            let scale = max(minimumScale, 1 + scaleDelta)
            let width = startFrame.width * scale
            let height = startFrame.height * scale

            switch anchor {
            case .topLeft:
                proposed = CGRect(x: startFrame.maxX - width, y: startFrame.maxY - height, width: width, height: height)
            case .topRight:
                proposed = CGRect(x: startFrame.minX, y: startFrame.maxY - height, width: width, height: height)
            case .bottomRight:
                proposed = CGRect(x: startFrame.minX, y: startFrame.minY, width: width, height: height)
            case .bottomLeft:
                proposed = CGRect(x: startFrame.maxX - width, y: startFrame.minY, width: width, height: height)
            default:
                break
            }
        } else {
            switch anchor {
            case .left:
                let nextX = min(startFrame.maxX - minimumWidth, startFrame.minX + translation.x)
                proposed.origin.x = nextX
                proposed.size.width = startFrame.maxX - nextX
            case .right:
                proposed.size.width = max(minimumWidth, startFrame.width + translation.x)
            case .top:
                let nextY = min(startFrame.maxY - minimumHeight, startFrame.minY + translation.y)
                proposed.origin.y = nextY
                proposed.size.height = startFrame.maxY - nextY
            case .bottom:
                proposed.size.height = max(minimumHeight, startFrame.height + translation.y)
            default:
                break
            }
        }

        proposed = clamped(proposed)
        if let aligned = alignmentProvider?(visualID, proposed) {
            proposed = aligned.frame
            onAlignmentChanged?(aligned.verticalGuideX, aligned.horizontalGuideY)
        }
        applyLogicalFrame(proposed)

        if recognizer.state == .ended || recognizer.state == .cancelled || recognizer.state == .failed {
            onAlignmentChanged?(nil, nil)
            onFrameCommitted?(visualID, logicalFrame)
        }
    }

    @objc private func handleRotation(_ recognizer: UIPanGestureRecognizer) {
        guard !locked, let superview else { return }
        let point = recognizer.location(in: superview)
        let currentAngle = atan2(point.y - center.y, point.x - center.x)

        if recognizer.state == .began {
            rotationStartAngle = currentAngle
            rotationStartDegrees = rotationDegrees
            return
        }

        var degrees = rotationStartDegrees + Double((currentAngle - rotationStartAngle) * 180 / .pi)
        let snapped = (degrees / 15).rounded() * 15
        if abs(degrees - snapped) < 2.5 {
            degrees = snapped
        }
        rotationDegrees = degrees
        transform = CGAffineTransform(rotationAngle: CGFloat(degrees * .pi / 180))
        onRotationPreview?(visualID, degrees)

        if recognizer.state == .ended || recognizer.state == .cancelled || recognizer.state == .failed {
            onRotationCommitted?(visualID, degrees)
        }
    }

    private var logicalFrame: CGRect {
        CGRect(
            x: center.x - bounds.width / 2,
            y: center.y - bounds.height / 2,
            width: bounds.width,
            height: bounds.height
        )
    }

    private func applyLogicalFrame(_ rect: CGRect) {
        bounds.size = rect.size
        center = CGPoint(x: rect.midX, y: rect.midY)
        onFramePreview?(visualID, rect)
        setNeedsLayout()
    }

    private func clamped(_ requested: CGRect) -> CGRect {
        guard let pageBounds = pageBoundsProvider?(),
              pageBounds.width > 0,
              pageBounds.height > 0 else {
            return requested
        }

        let maxWidth = max(120, pageBounds.width - 24)
        let maxHeight = max(70, pageBounds.height - 24)
        let scale = min(1, maxWidth / max(1, requested.width), maxHeight / max(1, requested.height))
        let width = requested.width * scale
        let height = requested.height * scale

        let x = min(max(12, requested.minX), max(12, pageBounds.width - width - 12))
        let y = min(max(12, requested.minY), max(12, pageBounds.height - height - 12))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === cropPinchGesture || otherGestureRecognizer === cropPinchGesture {
            return cropMode
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === moveGesture, !bodyReceivesTouches {
            guard selected, !locked, !cropMode,
                  bounds.contains(touch.location(in: self)) else { return false }
        }
        guard gestureRecognizer === moveGesture
                || gestureRecognizer === cropPanGesture
                || gestureRecognizer === cropPinchGesture else {
            return true
        }

        // A pan beginning on selection chrome or an action button belongs to that
        // control. Without this filter the Visual's whole-image move recognizer can
        // win the gesture race, making resize and toolbar controls appear inert.
        var touchedView = touch.view
        while let current = touchedView, current !== self {
            if current is UIControl
                || current === controls
                || current === rotationHandle
                || selectionHandles.values.contains(where: { $0 === current }) {
                return false
            }
            touchedView = current.superview
        }
        return true
    }
}
