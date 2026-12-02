import SwiftUI
import UIKit
import PDFKit

/// A small per-view cache: pointer updates never rasterize the PDF again.
@MainActor
final class NoviPresentationImageCache: ObservableObject {
    private var images: [Int: UIImage] = [:]
    func image(page: PDFPage, index: Int) -> UIImage {
        if let image = images[index] { return image }
        let image = page.thumbnail(of: CGSize(width: 2880, height: 2160), for: .cropBox)
        images = images.filter { abs($0.key - index) <= 1 }
        images[index] = image
        return image
    }
}

struct NoviPresentationPageButtons: View {
    let atStart: Bool
    let atEnd: Bool
    let previous: () -> Void
    let next: () -> Void

    var body: some View {
        VStack {
            Spacer()
            HStack {
                pageButton("chevron.left", label: "Previous page", disabled: atStart, action: previous)
                Spacer()
                pageButton("chevron.right", label: "Next page", disabled: atEnd, action: next)
            }
            .padding(20)
        }
    }

    private func pageButton(_ icon: String, label: String, disabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.3 : 1)
        .accessibilityLabel(label)
    }
}

/// Touch samples stay in UIKit, avoiding SwiftUI/PDF redraws for every sample.
struct NoviPresentationLaserOverlay: UIViewRepresentable {
    let resetID: UUID
    let trailEnabled: Bool
    var onPoint: (CGPoint?) -> Void = { _ in }
    var onTap: () -> Void = {}

    func makeUIView(context: Context) -> NoviPresentationLaserView {
        let view = NoviPresentationLaserView()
        view.resetID = resetID
        view.trailEnabled = trailEnabled
        view.onPoint = onPoint
        view.onTap = onTap
        return view
    }

    func updateUIView(_ view: NoviPresentationLaserView, context: Context) {
        view.onPoint = onPoint
        view.onTap = onTap
        view.trailEnabled = trailEnabled
        if view.resetID != resetID {
            view.resetID = resetID
            view.clear(notify: false)
        }
    }

    static func dismantleUIView(_ view: NoviPresentationLaserView, coordinator: ()) {
        view.clear(notify: false)
        view.onPoint = { _ in }
        view.onTap = {}
    }
}

@MainActor
private final class NoviLaserDisplayTarget: NSObject {
    weak var owner: NoviPresentationLaserView?
    @objc func tick(_ link: CADisplayLink) { owner?.tick() }
}

@MainActor
final class NoviPresentationLaserView: UIView {
    var resetID = UUID()
    var trailEnabled = true {
        didSet { if !trailEnabled { samples.removeAll(); setNeedsDisplay() } }
    }
    var onPoint: (CGPoint?) -> Void = { _ in }
    var onTap: () -> Void = {}
    private struct Sample { let point: CGPoint; let time: CFTimeInterval; let stroke: Int }
    private var samples: [Sample] = []
    private var point: CGPoint?
    private var reportedPoint: CGPoint?
    private var startPoint: CGPoint?
    private var startTime: CFTimeInterval = 0
    private var maximumMovement: CGFloat = 0
    private var stroke = 0
    private var activeTouch: UITouch?
    private var displayLink: CADisplayLink?
    private let displayTarget = NoviLaserDisplayTarget()
    private let lifetime: CFTimeInterval = 0.45

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = false
        contentMode = .redraw
        displayTarget.owner = self
        isAccessibilityElement = true
        accessibilityLabel = "Presentation laser surface"
        accessibilityHint = "Drag to point. Tap to restore hidden controls."
        accessibilityTraits = .allowsDirectInteraction
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func accessibilityActivate() -> Bool { onTap(); return true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { clear(notify: true) }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: displayTarget, selector: #selector(NoviLaserDisplayTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func clear(notify: Bool) {
        activeTouch = nil
        point = nil
        samples.removeAll()
        displayLink?.invalidate()
        displayLink = nil
        if notify && reportedPoint != nil { onPoint(nil) }
        reportedPoint = nil
        setNeedsDisplay()
    }

    fileprivate func tick() {
        let cutoff = CACurrentMediaTime() - lifetime
        samples.removeAll { $0.time < cutoff }
        if reportedPoint != point {
            reportedPoint = point
            onPoint(point)
        }
        setNeedsDisplay()
        if point == nil && samples.isEmpty {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        stroke += 1
        startPoint = touch.location(in: self)
        startTime = CACurrentMediaTime()
        maximumMovement = 0
        collect(touch, event: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        collect(touch, event: event)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        collect(touch, event: event)
        let isTap = maximumMovement < 8 && CACurrentMediaTime() - startTime < 0.35
        activeTouch = nil
        point = nil
        tick()
        if isTap { onTap() }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { clear(notify: true) }

    private func collect(_ touch: UITouch, event: UIEvent?) {
        // Coalesced actual samples preserve Pencil precision without prediction overshoot.
        let batch = event?.coalescedTouches(for: touch) ?? [touch]
        let now = CACurrentMediaTime()
        for sample in batch {
            let location = sample.location(in: self)
            if let startPoint {
                maximumMovement = max(maximumMovement, hypot(location.x - startPoint.x, location.y - startPoint.y))
            }
            if trailEnabled {
                samples.append(Sample(point: location, time: now - max(0, touch.timestamp - sample.timestamp), stroke: stroke))
            }
        }
        point = touch.location(in: self)
        startDisplayLink()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let now = CACurrentMediaTime()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if trailEnabled && samples.count > 1 {
            for index in 1..<samples.count {
                let previous = samples[index - 1], sample = samples[index]
                guard previous.stroke == sample.stroke else { continue }
                let fade = CGFloat(max(0, 1 - (now - sample.time) / lifetime))
                context.setStrokeColor(UIColor.systemRed.withAlphaComponent(fade * 0.8).cgColor)
                context.setLineWidth(3.5)
                context.setShadow(offset: .zero, blur: 5, color: UIColor.systemRed.withAlphaComponent(fade * 0.45).cgColor)
                context.move(to: previous.point)
                context.addLine(to: sample.point)
                context.strokePath()
            }
        }
        if let point {
            context.setShadow(offset: .zero, blur: 10, color: UIColor.systemRed.withAlphaComponent(0.8).cgColor)
            context.setFillColor(UIColor.systemRed.cgColor)
            context.fillEllipse(in: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setFillColor(UIColor.white.withAlphaComponent(0.9).cgColor)
            context.fillEllipse(in: CGRect(x: point.x - 1.8, y: point.y - 1.8, width: 3.6, height: 3.6))
        }
    }
}
