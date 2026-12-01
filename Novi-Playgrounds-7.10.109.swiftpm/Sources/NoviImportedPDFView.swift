import UIKit
import PDFKit
import QuartzCore

/// Page geometry is shared by display and export. The source is never stretched.
enum NoviImportGeometry {
    static func aspectFit(_ source: CGSize, in bounds: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return bounds }
        let factor = min(bounds.width / source.width, bounds.height / source.height)
        let size = CGSize(width: source.width * factor, height: source.height * factor)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }
}

/// Display the exact prepared preview used by the library, never a second independently
/// fitted tiled PDF layer. Zoom requests a larger transient render of the same viewport.
/// The original PDF remains stored and is used by vector export.
final class NoviImportedPDFView: UIView {
    private let content = UIImageView()
    private var source: Data?
    private var preview: Data?
    private var crop: NoviNormalizedCrop?
    private var generation = UUID()
    private var renderedEdge: CGFloat = 0
    private var requestedEdge: CGFloat = 0
    private var renderTask: Task<Void, Never>?
    private static let renderQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .white
        content.contentMode = .scaleAspectFit
        content.isUserInteractionEnabled = false
        addSubview(content)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func setSource(_ data: Data?, crop: NoviNormalizedCrop? = nil, preview: Data? = nil) {
        guard source != data || self.crop != crop || self.preview != preview else { return }
        renderTask?.cancel()
        generation = UUID()
        source = data; self.crop = crop; self.preview = preview
        content.image = preview.flatMap { UIImage(data: $0) }
        renderedEdge = content.image.map { max($0.size.width, $0.size.height) * $0.scale } ?? 0
        requestedEdge = renderedEdge
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
    }
    func updateZoom(_ zoom: CGFloat) {
        guard let data = source, bounds.width > 0, bounds.height > 0 else { return }
        // One transient render, <=4096px on the long edge; never stored in the notebook.
        let edge = min(4096, max(2400, max(bounds.width, bounds.height) * zoom * traitCollection.displayScale))
        guard edge > max(renderedEdge, requestedEdge) * 1.15 || content.image == nil else { return }
        requestedEdge = edge
        renderTask?.cancel()
        let token = generation, crop = self.crop
        renderTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)); try Task.checkCancellation() }
            catch { return }
            let pixels: Data? = await withCheckedContinuation { continuation in
                Self.renderQueue.addOperation {
                    let result: Data? = autoreleasepool {
                        guard let document = PDFDocument(data: data), let page = document.page(at: 0) else { return nil }
                        return NoviImportedPageMargins.sourcePreview(page, crop: crop, longEdge: edge)
                            .jpegData(compressionQuality: 0.98)
                    }
                    continuation.resume(returning: result)
                }
            }
            guard !Task.isCancelled, let self, self.generation == token else { return }
            if let pixels, let image = UIImage(data: pixels) {
                self.content.image = image
                self.renderedEdge = edge
            }
            self.requestedEdge = self.renderedEdge
        }
    }
    nonisolated static func draw(data: Data, in bounds: CGRect, context: CGContext, crop: NoviNormalizedCrop? = nil) {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: 1), bounds.width > 0, bounds.height > 0 else { return }
        draw(page: page, in: bounds, context: context, crop: crop)
    }

    /// All three clients (preview, tiled editor and export) use this exact transform.
    /// Establish the FULL rotated PDF coordinate space first; then select a viewport
    /// within it. Never ask getDrawingTransform to fit into a negative enlarged rect.
    nonisolated static func draw(page: CGPDFPage, in bounds: CGRect, context: CGContext,
                                 crop: NoviNormalizedCrop? = nil) {
        let source = NoviImportPageGeometry.sourceSize(page)
        guard source.width > 0, source.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let c = NoviImportPageGeometry.validCrop(crop) ?? .full
        let visible = CGSize(width: source.width * CGFloat(c.width), height: source.height * CGFloat(c.height))
        let destination = NoviImportGeometry.aspectFit(visible, in: bounds)
        let scale = destination.width / visible.width
        context.saveGState()
        context.clip(to: bounds)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.clip(to: destination)
        context.translateBy(x: destination.minX, y: destination.minY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -CGFloat(c.x) * source.width, y: -CGFloat(c.y) * source.height)
        // Above this line coordinates are top-left, as in the stored crop and UIImage.
        context.translateBy(x: 0, y: source.height)
        context.scaleBy(x: 1, y: -1)
        context.concatenate(page.getDrawingTransform(.cropBox,
            rect: CGRect(origin: .zero, size: source), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        context.restoreGState()
    }
}
