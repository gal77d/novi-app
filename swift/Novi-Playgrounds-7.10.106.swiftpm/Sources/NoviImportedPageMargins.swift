import UIKit
@preconcurrency import PDFKit

/// Measure the visible page boundary and remove blank outer paper. Called once
/// during import, never per frame. Full PDF data remains available underneath.
enum NoviImportedPageMargins {
    struct Prepared: Sendable {
        let preview: Data
        let aspect: Double
        let crop: NoviNormalizedCrop?
    }

    static func prepare(pdf: Data, trim: Bool = true, override: NoviNormalizedCrop? = nil) -> Prepared? {
        guard let document = PDFDocument(data: pdf), let page = document.page(at: 0) else { return nil }
        let image = sourcePreview(page)
        let inferred = trim ? safeAutomaticCrop(excessBlankMargins(in: image)) : nil
        let crop = NoviImportPageGeometry.validCrop(override ?? protectPDFContent(inferred, page: page, size: image.size))
        let preview = sourcePreview(page, crop: crop)
        guard let data = preview.jpegData(compressionQuality: 0.98) else { return nil }
        let visible = NoviImportPageGeometry.visibleSize(source: image.size, crop: crop)
        return Prepared(preview: data, aspect: Double(visible.width / max(0.0001, visible.height)), crop: crop)
    }

    /// A designed page with content at an edge must retain its complete layout.
    /// Crop only an inset document surrounded by substantial blank paper on ALL sides.
    static func safeAutomaticCrop(_ candidate: NoviNormalizedCrop?) -> NoviNormalizedCrop? {
        guard let c = NoviImportPageGeometry.validCrop(candidate) else { return nil }
        let edges = [c.x, c.y, 1 - c.x - c.width, 1 - c.y - c.height]
        guard edges.allSatisfy({ $0 >= 0.06 }) else { return nil }
        let rect = c.cgRect.insetBy(dx: -0.02, dy: -0.02)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return NoviNormalizedCrop(x: Double(rect.minX), y: Double(rect.minY),
                                  width: Double(rect.width), height: Double(rect.height))
    }

    private static func protectPDFContent(_ crop: NoviNormalizedCrop?, page: PDFPage, size: CGSize) -> NoviNormalizedCrop? {
        guard let crop, let source = page.pageRef else { return crop }
        var rect = crop.cgRect
        let transform = source.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true)
        let protected = page.annotations.filter { $0.shouldDisplay && $0.type != "Link" && $0.type != "Widget" }.map(\.bounds)
        // Visible text is already included in the raster boundary scan. PDF text
        // selections can contain invisible OCR or page-sized text boxes; unioning
        // them here restores the very blank margins we have just removed.
        for bounds in protected where !bounds.isEmpty && !bounds.isNull {
            let drawn = bounds.applying(transform)
            let normalized = CGRect(x: drawn.minX / size.width, y: 1 - drawn.maxY / size.height,
                                    width: drawn.width / size.width, height: drawn.height / size.height)
            rect = rect.union(normalized.insetBy(dx: -0.003, dy: -0.003))
        }
        rect = rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        if rect.width > 0.98 && rect.height > 0.98 { return nil }
        return NoviNormalizedCrop(x: Double(rect.minX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    static func prepare(imageData: Data, trim: Bool = true, override: NoviNormalizedCrop? = nil) -> Prepared? {
        guard let decoded = UIImage(data: imageData) else { return nil }
        let image = upright(decoded)
        let crop = NoviImportPageGeometry.validCrop(override ?? (trim ? safeAutomaticCrop(excessBlankMargins(in: image)) : nil))
        let preview = croppedImage(image, crop: crop) ?? image
        guard let data = preview.jpegData(compressionQuality: 0.98) else { return nil }
        let visible = NoviImportPageGeometry.visibleSize(source: image.size, crop: crop)
        return Prepared(preview: data, aspect: Double(visible.width / max(0.0001, visible.height)), crop: crop)
    }

    private static func upright(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = image.scale; format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { renderer in
            UIColor.white.setFill(); renderer.fill(CGRect(origin: .zero, size: image.size))
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    private static func croppedImage(_ image: UIImage, crop: NoviNormalizedCrop?) -> UIImage? {
        guard let crop, let source = image.cgImage else { return image }
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let rect = CGRect(x: crop.x * Double(source.width), y: crop.y * Double(source.height),
                          width: crop.width * Double(source.width), height: crop.height * Double(source.height))
            .integral.intersection(bounds)
        guard rect.width >= 1, rect.height >= 1, let pixels = source.cropping(to: rect) else { return image }
        return UIImage(cgImage: pixels, scale: image.scale, orientation: .up)
    }

    static func sourcePreview(_ page: PDFPage, crop: NoviNormalizedCrop? = nil, longEdge: CGFloat = 2400) -> UIImage {
        let sourceSize = page.pageRef.map { NoviImportPageGeometry.sourceSize($0) }
            ?? page.bounds(for: .cropBox).size
        let visible = NoviImportPageGeometry.visibleSize(source: sourceSize, crop: crop)
        let scale = longEdge / max(1, max(visible.width, visible.height))
        let target = CGSize(width: max(1, visible.width * scale), height: max(1, visible.height * scale))
        guard let source = page.pageRef else { return page.thumbnail(of: target, for: .cropBox) }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { renderer in
            NoviImportedPDFView.draw(page: source, in: CGRect(origin: .zero, size: target),
                                     context: renderer.cgContext, crop: crop)
        }
    }

    static func excessBlankMargins(in image: UIImage) -> NoviNormalizedCrop? {
        guard let source = image.cgImage, source.width > 0, source.height > 0 else { return nil }
        let scale = min(1, 2400.0 / Double(max(source.width, source.height)))
        let width = max(1, Int(Double(source.width) * scale))
        let height = max(1, Int(Double(source.height) * scale))
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // Sample corner patches rather than four individual JPEG pixels. A single
        // antialiased pixel must not establish the colour of the whole page.
        let patch = max(1, min(8, min(width, height) / 8))
        var samples = [[Int]](repeating: [], count: 3)
        for origin in [(0, 0), (width - patch, 0), (0, height - patch), (width - patch, height - patch)] {
            for y in origin.1..<(origin.1 + patch) {
                for x in origin.0..<(origin.0 + patch) {
                    let i = (y * width + x) * 4
                    for c in 0..<3 { samples[c].append(Int(pixels[i + c])) }
                }
            }
        }
        let background = samples.map { channel -> Int in
            let sorted = channel.sorted(); return sorted[sorted.count / 2]
        }
        guard (background.min() ?? 0) > 220 else { return nil }
        var mask = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let difference = max(abs(Int(pixels[i]) - background[0]),
                    max(abs(Int(pixels[i + 1]) - background[1]), abs(Int(pixels[i + 2]) - background[2])))
                if difference >= 4 { mask[y * width + x] = 1 }
            }
        }
        if let candidate = NoviImportDocumentDetector.boundary(in: source) {
            var outside = 0
            let rect = CGRect(x: candidate.minX * CGFloat(width), y: candidate.minY * CGFloat(height),
                              width: candidate.width * CGFloat(width), height: candidate.height * CGFloat(height))
            for y in 0..<height {
                for x in 0..<width where mask[y * width + x] == 1 {
                    if !rect.contains(CGPoint(x: x, y: y)) { outside += 1 }
                }
            }
            // A Vision rectangle alone is insufficient: reject it if ink exists
            // outside it. A handful of compression specks is tolerated.
            if outside <= max(3, width * height / 100000) {
                return NoviNormalizedCrop(x: Double(candidate.minX), y: Double(candidate.minY),
                                          width: Double(candidate.width), height: Double(candidate.height))
            }
        }
        // Keep every connected mark of at least three pixels: text, faint ruling,
        // diagrams and disconnected labels. Ignore isolated compression specks
        // that otherwise pin an entire crop to a far corner of the paper.
        var left = width, right = -1, top = height, bottom = -1
        var stack: [Int] = []
        for seed in mask.indices where mask[seed] == 1 {
            stack.removeAll(keepingCapacity: true); stack.append(seed); mask[seed] = 0
            var count = 0, l = width, r = -1, t = height, b = -1
            while let point = stack.popLast() {
                let x = point % width, y = point / width
                count += 1; l = min(l, x); r = max(r, x); t = min(t, y); b = max(b, y)
                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(0, x - 1)...min(width - 1, x + 1) {
                        let next = ny * width + nx
                        if mask[next] == 1 { mask[next] = 0; stack.append(next) }
                    }
                }
            }
            if count >= 3 { left = min(left, l); right = max(right, r); top = min(top, t); bottom = max(bottom, b) }
        }
        guard right >= left, bottom >= top else { return nil }
        // Measure visible bounds directly. Sparse handwriting and narrow slides
        // are valid pages too; neither ink density nor percentage-of-paper gates
        // should decide whether their outer padding gets removed.
        let pad = 2
        left = max(0, left - pad); right = min(width - 1, right + pad)
        top = max(0, top - pad); bottom = min(height - 1, bottom + pad)
        let w = Double(right - left + 1) / Double(width)
        let h = Double(bottom - top + 1) / Double(height)
        guard left > 0 || top > 0 || right < width - 1 || bottom < height - 1 else { return nil }
        return NoviNormalizedCrop(x: Double(left) / Double(width), y: Double(top) / Double(height), width: w, height: h)
    }
}
