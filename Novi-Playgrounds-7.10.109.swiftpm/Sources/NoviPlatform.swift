import SwiftUI
import PencilKit
import UIKit

/// Central boundary for platform-specific behavior.
///
/// Novi remains an iPad Swift Playgrounds app in this build. The purpose of this
/// layer is to stop general app views from reaching directly into UIKit where the
/// same behavior will eventually need a Mac implementation.
enum NoviPlatform {
    static let deviceName = "iPad"
    static let localPresentationStatus = "iPad Only"

    @MainActor
    static func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// The rest of Novi uses this view instead of depending directly on PencilCanvas.
/// The current iPad implementation remains exactly the existing PencilKit canvas.
/// A future Mac target can provide another implementation without rewriting NotebookView.
struct NoviWritingCanvas: View {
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

    var body: some View {
        NoviPaperCanvas(
            template: template,
            pageSize: pageSize,
            isWhiteboard: isWhiteboard,
            drawingData: drawingData,
            noviInkData: noviInkData,
            aiNote: aiNote,
            aiNoteImageData: aiNoteImageData,
            importedPDFData: importedPDFData,
            importedPageCrop: importedPageCrop,
            pageVisuals: pageVisuals,
            isActive: isActive,
            inkController: inkController,
            onDrawingChanged: onDrawingChanged,
            onNoviInkChanged: onNoviInkChanged,
            onPageVisualsChanged: onPageVisualsChanged,
            onImageEditRequested: onImageEditRequested,
            onSmartVisualAction: onSmartVisualAction,
            onPasteRequested: onPasteRequested,
            onSwipeNext: onSwipeNext,
            onSwipePrevious: onSwipePrevious
        )
    }
}

/// iPad share implementation isolated behind a single type.
/// A Mac version can later swap this for NSSharingServicePicker / ShareLink.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

@MainActor
final class NoviExternalPresentationCoordinator: ObservableObject {
    @Published private(set) var isConnected = false

    private var externalWindow: UIWindow?
    private var screenConnectObserver: NSObjectProtocol?
    private var screenDisconnectObserver: NSObjectProtocol?
    private var currentImage: UIImage?
    private var currentLaserPoint: CGPoint?
    private var blankScreen = false

    init() {
        screenConnectObserver = NotificationCenter.default.addObserver(
            forName: UIScreen.didConnectNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.attachIfPossible() }
        }
        screenDisconnectObserver = NotificationCenter.default.addObserver(
            forName: UIScreen.didDisconnectNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.attachIfPossible() }
        }
        attachIfPossible()
    }

    deinit {
        if let screenConnectObserver { NotificationCenter.default.removeObserver(screenConnectObserver) }
        if let screenDisconnectObserver { NotificationCenter.default.removeObserver(screenDisconnectObserver) }
    }

    func attachIfPossible() {
        let candidate = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { scene in
                scene.activationState != .unattached &&
                scene.screen != UIScreen.main
            }

        guard let scene = candidate else {
            externalWindow?.isHidden = true
            externalWindow = nil
            isConnected = false
            return
        }

        if externalWindow?.windowScene !== scene {
            let window = UIWindow(windowScene: scene)
            window.backgroundColor = .black
            externalWindow = window
        }
        isConnected = true
        render()
    }

    func update(image: UIImage?, laserPoint: CGPoint?, blank: Bool) {
        currentImage = image
        currentLaserPoint = laserPoint
        blankScreen = blank
        render()
    }

    func stop() {
        externalWindow?.isHidden = true
        externalWindow = nil
        isConnected = false
    }

    private func render() {
        guard let window = externalWindow else { return }
        let root = NoviAudiencePresentationView(
            image: currentImage,
            laserPoint: currentLaserPoint,
            blankScreen: blankScreen
        )
        if let controller = window.rootViewController as? UIHostingController<NoviAudiencePresentationView> {
            controller.rootView = root
        } else {
            window.rootViewController = UIHostingController(rootView: root)
        }
        window.isHidden = false
    }
}

private struct NoviAudiencePresentationView: View {
    let image: UIImage?
    let laserPoint: CGPoint?
    let blankScreen: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.ignoresSafeArea()
                if !blankScreen, let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if let laserPoint {
                        let imageAspect = image.size.width / max(image.size.height, 1)
                        let screenAspect = proxy.size.width / max(proxy.size.height, 1)
                        let fittedWidth = screenAspect > imageAspect
                            ? proxy.size.height * imageAspect
                            : proxy.size.width
                        let fittedHeight = screenAspect > imageAspect
                            ? proxy.size.height
                            : proxy.size.width / imageAspect
                        let originX = (proxy.size.width - fittedWidth) / 2
                        let originY = (proxy.size.height - fittedHeight) / 2

                        Circle()
                            .fill(.red)
                            .frame(width: 16, height: 16)
                            .shadow(radius: 4)
                            .position(
                                x: originX + max(0, min(1, laserPoint.x)) * fittedWidth,
                                y: originY + max(0, min(1, laserPoint.y)) * fittedHeight
                            )
                    }
                }
            }
        }
    }
}
