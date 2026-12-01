import SwiftUI
import UIKit
import PencilKit

struct NoviImageEditRequest: Identifiable {
    let id = UUID()
    let pageID: UUID
    let visualID: UUID
    let isWhiteboard: Bool
    let imageData: Data
}

@MainActor
final class NoviImageMarkupBridge: ObservableObject {
    weak var canvas: PKCanvasView?
    weak var scroll: UIScrollView?

    func usePen(_ color: UIColor) { canvas?.tool = PKInkingTool(.pen, color: color, width: 4) }
    func erase() { canvas?.tool = PKEraserTool(.vector) }
    func undo() { canvas?.undoManager?.undo() }
    func zoomToFit() { scroll?.setZoomScale(scroll?.minimumZoomScale ?? 1, animated: true) }

    func merged(with data: Data) -> Data? {
        guard let original = UIImage(data: data), let canvas else { return nil }
        if canvas.drawing.strokes.isEmpty { return data }
        let size = canvas.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, min(4, original.size.width * original.scale / size.width))
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let result = renderer.image { _ in
            original.draw(in: CGRect(origin: .zero, size: size))
            canvas.drawing.image(from: CGRect(origin: .zero, size: size), scale: format.scale)
                .draw(in: CGRect(origin: .zero, size: size))
        }
        return result.pngData()
    }
}

private struct NoviImageZoomCanvas: UIViewRepresentable {
    let imageData: Data
    let viewportSize: CGSize
    @ObservedObject var bridge: NoviImageMarkupBridge

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.backgroundColor = UIColor(white: 0.10, alpha: 1)
        scroll.minimumZoomScale = 0.25
        scroll.maximumZoomScale = 8
        scroll.bouncesZoom = true
        scroll.panGestureRecognizer.minimumNumberOfTouches = 2
        let image = UIImage(data: imageData) ?? UIImage()
        let factor = min(1, 2048 / max(max(image.size.width, image.size.height), 1))
        let logicalSize = CGSize(width: max(1, image.size.width * factor), height: max(1, image.size.height * factor))
        let container = UIView(frame: CGRect(origin: .zero, size: logicalSize))
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleToFill
        imageView.frame = container.bounds
        container.addSubview(imageView)
        let canvas = PKCanvasView(frame: container.bounds)
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .pencilOnly
        canvas.isScrollEnabled = false
        canvas.tool = PKInkingTool(.pen, color: .systemBlue, width: 4)
        container.addSubview(canvas)
        scroll.addSubview(container)
        scroll.contentSize = logicalSize
        context.coordinator.container = container
        bridge.canvas = canvas
        bridge.scroll = scroll
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        bridge.scroll = scroll
        if context.coordinator.size != viewportSize && viewportSize.width > 0 && viewportSize.height > 0,
           let container = context.coordinator.container {
            context.coordinator.size = viewportSize
            let fit = min(viewportSize.width / container.bounds.width, viewportSize.height / container.bounds.height)
            scroll.minimumZoomScale = min(fit, 1)
            if !context.coordinator.didFit {
                scroll.zoomScale = scroll.minimumZoomScale
                context.coordinator.didFit = true
            }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var container: UIView?
        var size: CGSize = .zero
        var didFit = false
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { container }
    }
}

struct NoviImageMarkupSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: NoviImageEditRequest
    let save: (Data) -> Void
    @StateObject private var bridge = NoviImageMarkupBridge()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    NoviImageZoomCanvas(imageData: request.imageData, viewportSize: proxy.size, bridge: bridge)
                }
                HStack(spacing: 18) {
                    Button("Blue") { bridge.usePen(.systemBlue) }
                    Button("Red") { bridge.usePen(.systemRed) }
                    Button("Black") { bridge.usePen(.black) }
                    Button("Eraser", systemImage: "eraser") { bridge.erase() }
                    Button("Undo", systemImage: "arrow.uturn.backward") { bridge.undo() }
                    Button("Fit", systemImage: "arrow.down.right.and.arrow.up.left") { bridge.zoomToFit() }
                }
                .buttonStyle(.bordered)
                .padding(12)
            }
            .navigationTitle("Zoom & Annotate Image")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let result = bridge.merged(with: request.imageData) { save(result) }
                        dismiss()
                    }
                }
            }
        }
    }
}
