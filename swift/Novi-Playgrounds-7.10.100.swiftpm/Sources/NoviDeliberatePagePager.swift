import SwiftUI
import UIKit
import PencilKit

/// Finger-only notebook paging. A new page is committed only after a full pull and release.
struct NoviDeliberatePagePager: UIViewControllerRepresentable {
    let pageIDs: [UUID]
    @Binding var selection: UUID?
    let newPageID: UUID
    let pageSize: CGSize
    let content: (UUID) -> AnyView

    func makeUIViewController(context: Context) -> NoviPagePagerController {
        NoviPagePagerController()
    }

    func updateUIViewController(_ controller: NoviPagePagerController, context: Context) {
        controller.configure(ids: pageIDs, selected: selection, sentinel: newPageID, pageSize: pageSize,
                             content: content, select: { selection = $0 })
    }
}

@MainActor
final class NoviPagePagerController: UIViewController, UIGestureRecognizerDelegate {
    private var ids: [UUID] = []
    private var sentinel = UUID()
    private var index = 0
    private var hosts: [UUID: UIHostingController<AnyView>] = [:]
    private var content: ((UUID) -> AnyView)?
    private var select: ((UUID) -> Void)?
    private var offset: CGFloat = 0
    private var settling = false
    private var awaitingNewPage = false
    private var previousSize: CGSize = .zero
    private var ready = false
    private var pageSize = CGSize(width: 1191, height: 1684)
    private let registeredCanvases = NSHashTable<PKCanvasView>.weakObjects()
    private weak var heldCanvas: PKCanvasView?
    private var heldScrollEnabled = true
    private var animation: UIViewPropertyAnimator?
    private let cue = UIView()
    private let ring = CAShapeLayer()
    private let ringTrack = CAShapeLayer()
    private let label = UILabel()
    private let icon = UIImageView(image: UIImage(systemName: "doc.badge.plus"))
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
    private var allIDs: [UUID] { ids + [sentinel] }
    private var adding: Bool { index == ids.count - 1 && offset < 0 }
    private var addDistance: CGFloat { min(240, max(150, view.bounds.width * 0.24)) }
    private var turnDistance: CGFloat { min(170, max(100, view.bounds.width * 0.18)) }
    private var paperTop: CGFloat { max(view.safeAreaInsets.top, 20) + 94 }
    private var fittedPaperWidth: CGFloat {
        let bottom = max(view.safeAreaInsets.bottom, 16) + 92
        let viewport = CGSize(width: view.bounds.width, height: max(100, view.bounds.height - paperTop - bottom))
        return pageSize.width * NoviPaperMetrics.fit(page: pageSize, viewport: viewport)
    }
    private var stride: CGFloat {
        let renderedWidth = activePaperCanvas.map { $0.logicalPaperSize.width * $0.zoomScale } ?? fittedPaperWidth
        return min(view.bounds.width, max(max(fittedPaperWidth, renderedWidth) + 104, view.bounds.width * 0.70))
    }

    private var activePaperCanvas: NoviBoundedPaperInk? {
        guard ids.indices.contains(index), let host = hosts[ids[index]] else { return nil }
        func find(_ node: UIView) -> NoviBoundedPaperInk? {
            if let paper = node as? NoviBoundedPaperInk { return paper }
            for child in node.subviews { if let found = find(child) { return found } }
            return nil
        }
        return find(host.view)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = true
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pan.delegate = self
        pan.cancelsTouchesInView = false
        view.addGestureRecognizer(pan)
        cue.isUserInteractionEnabled = false
        cue.alpha = 0
        icon.tintColor = .systemBlue
        label.textColor = .systemBlue
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textAlignment = .center
        label.numberOfLines = 2
        cue.addSubview(icon)
        cue.addSubview(label)
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor.systemBlue.cgColor
        ring.lineWidth = 3
        ring.lineCap = .round
        ringTrack.fillColor = UIColor.clear.cgColor
        ringTrack.strokeColor = UIColor.systemBlue.withAlphaComponent(0.22).cgColor
        ringTrack.lineWidth = 3
        cue.layer.addSublayer(ringTrack)
        cue.layer.addSublayer(ring)
        view.addSubview(cue)
    }

    func configure(ids: [UUID], selected: UUID?, sentinel: UUID, pageSize: CGSize,
                   content: @escaping (UUID) -> AnyView, select: @escaping (UUID) -> Void) {
        loadViewIfNeeded()
        self.ids = ids
        self.sentinel = sentinel
        self.pageSize = pageSize
        self.content = content
        self.select = select
        if !settling && pan.state != .began && pan.state != .changed {
            if let selected, let selectedIndex = ids.firstIndex(of: selected) {
                index = selectedIndex
                awaitingNewPage = false
            } else if !awaitingNewPage {
                index = min(index, max(0, ids.count - 1))
            }
        }
        refreshHosts()
        layoutPages()
    }

    private func refreshHosts() {
        guard !ids.isEmpty, let content else { return }
        let visible = Set(allIDs.enumerated().filter { abs($0.offset - index) <= 1 }.map(\.element))
        for id in Array(hosts.keys) where !visible.contains(id) {
            guard let host = hosts.removeValue(forKey: id) else { continue }
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        for id in visible {
            if let host = hosts[id] {
                host.rootView = content(id)
            } else {
                let host = UIHostingController(rootView: content(id))
                addChild(host)
                host.view.backgroundColor = .clear
                view.insertSubview(host.view, belowSubview: cue)
                host.didMove(toParent: self)
                hosts[id] = host
            }
        }
        wireCanvasGestures()
    }

    private func wireCanvasGestures() {
        func visit(_ node: UIView) {
            if let canvas = node as? NoviBoundedPaperInk,
               !registeredCanvases.contains(canvas) {
                // Establish ownership on the actual paper, not only the outer black desk.
                // A rejected vertical/zoomed gesture remains available to the canvas.
                canvas.panGestureRecognizer.require(toFail: pan)
                registeredCanvases.add(canvas)
            }
            node.subviews.forEach(visit)
        }
        hosts.values.forEach { visit($0.view) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if previousSize != view.bounds.size {
            previousSize = view.bounds.size
            if settling {
                animation?.stopAnimation(false)
                animation?.finishAnimation(at: .end)
            }
            if pan.state == .changed || pan.state == .began {
                pan.isEnabled = false
                pan.isEnabled = true
            }
            offset = 0
        }
        wireCanvasGestures()
        layoutPages()
    }

    private func layoutPages() {
        for (id, host) in hosts {
            guard let slot = allIDs.firstIndex(of: id) else { continue }
            // Offscreen neighbours have opaque desks. Hide them while idle so
            // their fitted lanes cannot occlude the zoomed current page.
            host.view.isHidden = slot != index && abs(offset) < 0.1 && !settling
            let x = CGFloat(slot - index) * stride + offset
            host.view.frame = CGRect(x: x,
                                     y: 0, width: view.bounds.width, height: view.bounds.height)
            // Prepare the incoming page's paper layers before the slide exposes it.
            host.view.layoutIfNeeded()
            // Each moving page owns one lane. Its full-width opaque desk must not
            // cover the neighbouring sheet when the lanes are closer together.
            if slot != index || abs(offset) > 0.1 || settling {
                let mask = (host.view.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                mask.path = UIBezierPath(rect: CGRect(x: (view.bounds.width - stride) / 2,
                                                     y: 0, width: stride, height: view.bounds.height)).cgPath
                host.view.layer.mask = mask
                CATransaction.commit()
            } else {
                host.view.layer.mask = nil
            }
            host.view.isUserInteractionEnabled = slot == index && !settling && !awaitingNewPage
        }
        let cueCenter = view.bounds.midX + stride / 2 + offset
        cue.frame = CGRect(x: min(view.bounds.width - 114, max(4, cueCenter - 55)),
                           y: paperTop + 10, width: 110, height: 110)
        icon.frame = CGRect(x: 43, y: 16, width: 24, height: 26)
        label.frame = CGRect(x: 0, y: 66, width: 110, height: 42)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.path = UIBezierPath(arcCenter: CGPoint(x: 55, y: 30), radius: 26,
                                 startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        ringTrack.path = ring.path
        ring.strokeEnd = min(1, max(0, -offset / addDistance))
        CATransaction.commit()
        cue.alpha = adding ? min(1, -offset / 36) : 0
        let nowReady = adding && -offset >= addDistance
        label.text = nowReady ? "Release to\nadd page" : "Pull to\nadd page"
        if nowReady && !ready { UISelectionFeedbackGenerator().selectionChanged() }
        ready = nowReady
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var target = touch.view
        while let current = target, current !== view {
            if current is UIControl { return false }
            if current is NoviPageVisualView || current is NoviNativeWritingLane { return false }
            // PencilKit's internal views contain pan recognizers too. They are
            // valid paper swipe targets, so never reject them by recognizer type.
            if let paper = current as? NoviBoundedPaperInk {
                return paper.fingerIsOverSelectedImage?(touch.location(in: paper)) != true
            }
            target = current.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !settling, !awaitingNewPage, !ids.isEmpty else { return false }
        let movement = pan.translation(in: view)
        guard abs(movement.x) > abs(movement.y) * 1.7 else { return false }
        guard let host = hosts[ids[min(index, ids.count - 1)]] else { return false }
        // A zoomed page pans until its horizontal edge. An outward drag that
        // starts at that edge can turn the page; vertical pan and pinch stay native.
        func canTurn(in node: UIView) -> Bool {
            if node.isHidden || node.alpha < 0.01 { return true }
            if let canvas = node as? PKCanvasView {
                if !canvas.panGestureRecognizer.isEnabled { return false }
                if let paper = canvas as? NoviBoundedPaperInk {
                    if canvas.isZooming || canvas.pinchGestureRecognizer?.state == .began || canvas.pinchGestureRecognizer?.state == .changed { return false }
                    let width = paper.logicalPaperSize.width * canvas.zoomScale
                    if width > canvas.bounds.width + 0.5 {
                        let left = -canvas.contentInset.left
                        let right = max(left, width - canvas.bounds.width + canvas.contentInset.right)
                        let outward = movement.x < 0
                            ? canvas.contentOffset.x >= right - 2
                            : canvas.contentOffset.x <= left + 2
                        if !outward { return false }
                    }
                } else {
                    return false
                }
                return true
            }
            return node.subviews.allSatisfy { canTurn(in: $0) }
        }
        return canTurn(in: host.view)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        // At fit scale, decide page intent before the canvas starts panning.
        other is UIPanGestureRecognizer && other.view is UIScrollView
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Internal PencilKit recognizers must not veto this one-finger navigator.
        // Pinches retain exclusive control and cancel an in-progress page drag.
        if other is UIPinchGestureRecognizer { return false }
        var node = other.view
        while let current = node, current !== view {
            if current is NoviBoundedPaperInk { return true }
            node = current.superview
        }
        return false
    }

    private func holdCanvasPan() {
        guard heldCanvas == nil, ids.indices.contains(index), let host = hosts[ids[index]] else { return }
        func find(_ node: UIView) -> NoviBoundedPaperInk? {
            if let canvas = node as? NoviBoundedPaperInk { return canvas }
            for child in node.subviews { if let result = find(child) { return result } }
            return nil
        }
        if let canvas = find(host.view) {
            heldCanvas = canvas
            heldScrollEnabled = canvas.isScrollEnabled
            canvas.isScrollEnabled = false
        }
    }

    private func releaseCanvasPan() {
        heldCanvas?.isScrollEnabled = heldScrollEnabled
        heldCanvas = nil
    }

    @objc private func drag(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            if recognizer.state == .began { holdCanvasPan() }
            let raw = recognizer.translation(in: view).x
            let limit = stride * 0.92
            if index == 0 && raw > 0 {
                offset = 60 * (1 - 1 / (raw / 180 + 1))
            } else if index == ids.count - 1 && raw < -addDistance {
                // A gentle resistance after the ready point makes the final-page
                // action distinct without delaying normal finger tracking.
                offset = -min(limit, addDistance + (-raw - addDistance) * 0.35)
            } else {
                offset = max(-limit, min(limit, raw))
            }
            layoutPages()
        case .ended:
            let raw = recognizer.translation(in: view).x
            let isAdd = index == ids.count - 1 && raw < 0
            let threshold = isAdd ? addDistance : turnDistance
            // Distance is mandatory: a high velocity alone cannot turn or create a page.
            let direction = raw < 0 ? 1 : -1
            let target = index + direction
            let commit = abs(raw) >= threshold && target >= 0 && target <= ids.count
            settle(to: commit ? target : index)
        case .cancelled, .failed:
            settle(to: index)
        default: break
        }
    }

    private func settle(to target: Int) {
        guard !settling else { return }
        settling = true
        let changed = target != index
        let targetOffset = CGFloat(index - target) * stride
        let animator = UIViewPropertyAnimator(duration: UIAccessibility.isReduceMotionEnabled ? 0.12 : 0.30,
                                              curve: .easeOut) {
            self.offset = targetOffset
            self.layoutPages()
        }
        animation = animator
        animator.addCompletion { [weak self] _ in
            guard let self else { return }
            self.releaseCanvasPan()
            self.index = target
            self.offset = 0
            self.settling = false
            self.awaitingNewPage = target == self.ids.count
            self.refreshHosts()
            self.layoutPages()
            if changed, self.allIDs.indices.contains(target) {
                self.select?(self.allIDs[target])
            }
            self.animation = nil
        }
        animator.startAnimation()
    }
}
