import SwiftUI
@preconcurrency import UIKit
import PDFKit
import PencilKit
import CryptoKit

/// Shared disk and memory cache for every generated library cover preview.
/// Keys are content fingerprints so replaced/edited sources naturally get a new
/// preview while the old file can be reclaimed by iOS when storage is needed.
@MainActor
final class NoviCoverPreviewCache {
    static let shared = NoviCoverPreviewCache()
    private let memory = NSCache<NSString, UIImage>()
    private let directory: URL
    private var inFlightKeys: Set<String> = []
    private var waiters: [String: [CheckedContinuation<UIImage?, Never>]] = [:]

    private init() {
        memory.countLimit = 40
        memory.totalCostLimit = 24 * 1024 * 1024
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        directory = base.appendingPathComponent("NoviCoverPreviews", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func fingerprint(_ parts: [String]) -> String {
        fingerprint(Data(parts.joined(separator: "\u{1f}").utf8))
    }

    func image(for key: String) -> UIImage? {
        memory.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, for key: String) {
        memory.setObject(image, forKey: key as NSString, cost: imageCost(image))
        let directory = self.directory
        Task.detached(priority: .utility) {
            // Encode on the worker, not during library scrolling on MainActor.
            let alpha = image.cgImage.map { $0.alphaInfo != .none && $0.alphaInfo != .noneSkipFirst && $0.alphaInfo != .noneSkipLast } ?? false
            let data = alpha ? image.pngData() : image.jpegData(compressionQuality: 0.95)
            guard let data else { return }
            let destination = directory.appendingPathComponent(key + (alpha ? ".png" : ".jpg"))
            try? data.write(to: destination, options: .atomic)
        }
    }

    func loadOrCreate(_ key: String, make: @MainActor () async -> UIImage?) async -> UIImage? {
        if let cached = image(for: key) { return cached }
        let url = diskURL(for: key)
        let diskData = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
        if let diskData, let diskImage = UIImage(data: diskData, scale: 1) {
            memory.setObject(diskImage, forKey: key as NSString, cost: imageCost(diskImage))
            return diskImage
        }
        if inFlightKeys.contains(key) {
            return await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                waiters[key, default: []].append(continuation)
            }
        }

        // Await the renderer directly instead of wrapping it in Task. This keeps
        // the callback nonescaping and avoids Swift Playgrounds' "escaping closure
        // captures non-escaping parameter 'make'" compiler error.
        inFlightKeys.insert(key)
        let generated = await make()
        inFlightKeys.remove(key)
        if let generated { store(generated, for: key) }
        let pendingWaiters = waiters.removeValue(forKey: key) ?? []
        pendingWaiters.forEach { $0.resume(returning: generated) }
        return generated
    }

    func remove(_ key: String) {
        memory.removeObject(forKey: key as NSString)
        try? FileManager.default.removeItem(at: fileURL(for: key, extension: "jpg"))
        try? FileManager.default.removeItem(at: fileURL(for: key, extension: "png"))
    }

    private func diskURL(for key: String) -> URL {
        let png = fileURL(for: key, extension: "png")
        return FileManager.default.fileExists(atPath: png.path) ? png : fileURL(for: key, extension: "jpg")
    }

    private func fileURL(for key: String, extension fileExtension: String) -> URL {
        directory.appendingPathComponent(key + "." + fileExtension)
    }

    private func imageCost(_ image: UIImage) -> Int {
        if let cgImage = image.cgImage { return cgImage.bytesPerRow * cgImage.height }
        return Int(image.size.width * image.size.height * 4)
    }
}

@MainActor
enum NoviContentCoverRenderer {
    private static var notebookKeys: [UUID: (page: NoviPage, size: CGSize, key: String)] = [:]

    static func key(for lesson: SavedLesson) -> String {
        NoviCoverPreviewCache.fingerprint(["lesson-v4", lesson.id.uuidString, lesson.title, lesson.rawContent])
    }

    static func key(for document: NoviTypedDocument) -> String {
        NoviCoverPreviewCache.fingerprint([
            "typed-document-v4", document.id.uuidString, document.title,
            NoviCoverPreviewCache.fingerprint(document.content ?? Data()),
            NoviCoverPreviewCache.fingerprint(document.drawingData ?? Data())
        ])
    }

    static func key(for notebook: NoviNotebook) -> String? {
        guard let page = notebook.pages.first else { return nil }
        if let cached = notebookKeys[notebook.id], cached.size == notebook.canvasSize, cached.page == page {
            return cached.key
        }
        let visuals = (page.pageVisuals ?? []).map {
            "\($0.id.uuidString):\(NoviCoverPreviewCache.fingerprint($0.imageData)):\($0.x):\($0.y):\($0.width):\($0.height):\($0.rotationDegrees ?? 0):\(String(describing: $0.crop)):\($0.textContent ?? "")"
        }.joined(separator: "|")
        let whiteboardHasContent = !(page.whiteboardVisuals ?? []).isEmpty || !page.drawingData.isEmpty || !(page.noviInkData ?? Data()).isEmpty
        let whiteboardViewport = whiteboardHasContent ? "content" : "\(page.whiteboardZoomScale ?? 1):\(page.whiteboardOffsetX ?? -1):\(page.whiteboardOffsetY ?? -1)"
        let material = [
            "notebook-v5-crop", notebook.id.uuidString,
            "\(notebook.canvasSize.width)x\(notebook.canvasSize.height)", page.id.uuidString,
            page.template.rawValue, NoviCoverPreviewCache.fingerprint(page.drawingData),
            NoviCoverPreviewCache.fingerprint(page.noviInkData ?? Data()),
            NoviCoverPreviewCache.fingerprint(page.aiNoteImageData ?? Data()),
            NoviCoverPreviewCache.fingerprint(page.importedPDFData ?? Data()),
            String(describing: page.importedPageCrop),
            "\(page.importedAspectRatio ?? 0)",
            NoviCoverPreviewCache.fingerprint(Data([page.notes, "cover-render-v74", page.aiNote?.plainText ?? ""].joined(separator: "\n\u{1f}\n").utf8)),
            visuals,
            (page.whiteboardVisuals ?? []).map { "\($0.id.uuidString):\(NoviCoverPreviewCache.fingerprint($0.imageData)):\($0.x):\($0.y):\($0.width):\($0.height)" }.joined(separator: "|"),
            whiteboardViewport
        ]
        let result = NoviCoverPreviewCache.fingerprint(material)
        if notebookKeys.count >= 160 { notebookKeys.removeAll(keepingCapacity: true) }
        notebookKeys[notebook.id] = (page, notebook.canvasSize, result)
        return result
    }

    /// Thumbnail-specific ruling: retain the saved spacing while guaranteeing
    /// each line survives reduction to a Retina library card. Editor/export
    /// paper rendering is deliberately independent of this optical adjustment.
    static func drawCoverPaper(_ template: PaperTemplate, size: CGSize, in context: CGContext) {
        context.setFillColor(UIColor(red: 1, green: 0.998, blue: 0.994, alpha: 1).cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        guard template != .blank else { return }
        let step = NoviPaperMetrics.spacing(size)
        let margin = NoviPaperMetrics.margin(size)
        let first: CGFloat = template == .ruled ? 0 : step
        let last: CGFloat = template == .ruled ? size.height : size.height - margin
        let inset: CGFloat = template == .ruled ? 0 : min(6, margin * 0.2)
        let bottom = template == .cornell ? size.height - 3 * step : last
        let interval = template == .grid || template == .dotted ? step * 0.6 : step
        let pixel = max(size.width, size.height) / 800
        let weight = pixel
        context.setStrokeColor(UIColor(white: 0.60, alpha: 0.82).cgColor)
        context.setFillColor(UIColor(white: 0.60, alpha: 0.82).cgColor)
        context.setLineWidth(weight)
        for y in stride(from: first, through: bottom, by: interval) {
            if template == .dotted {
                for x in stride(from: inset, through: size.width - inset, by: interval) {
                    context.fillEllipse(in: CGRect(x: x - weight, y: y - weight, width: weight * 2, height: weight * 2))
                }
            } else {
                let alignedY = (floor(y / pixel) + 0.5) * pixel
                context.move(to: CGPoint(x: inset, y: alignedY))
                context.addLine(to: CGPoint(x: size.width - inset, y: alignedY))
            }
        }
        if template == .grid {
            for x in stride(from: inset, through: size.width - inset, by: interval) {
                context.move(to: CGPoint(x: x, y: first))
                context.addLine(to: CGPoint(x: x, y: last))
            }
        }
        if template == .cornell {
            context.move(to: CGPoint(x: size.width * 0.25, y: 0))
            context.addLine(to: CGPoint(x: size.width * 0.25, y: bottom))
            for y in stride(from: bottom + step, through: last, by: step) {
                let alignedY = (floor(y / pixel) + 0.5) * pixel
                context.move(to: CGPoint(x: inset, y: alignedY))
                context.addLine(to: CGPoint(x: size.width - inset, y: alignedY))
            }
        }
        context.strokePath()
    }

    static func folderKey(for folder: NoviFileContainer, store: NoviStore, depth: Int = 0) -> String {
        let books = store.notebooks(in: folder.id).compactMap { key(for: $0) }.joined(separator: ",")
        let lessons = SavedLessonLibrary.lessons(in: folder.id).map { key(for: $0) }.sorted().joined(separator: ",")
        let documents = NoviTypedDocumentStore.shared.documents
            .filter { $0.folderID == folder.id }.map { key(for: $0) }.sorted().joined(separator: ",")
        let nested = store.folders(in: folder.id).map { child in
            depth < 12 ? "\(child.id.uuidString):\(folderKey(for: child, store: store, depth: depth + 1))" : child.id.uuidString
        }.sorted().joined(separator: ",")
        return NoviCoverPreviewCache.fingerprint(["folder-v5", folder.id.uuidString, books, lessons, documents, nested])
    }

    static func folderPreview(for folder: NoviFileContainer, store: NoviStore, cacheKey: String? = nil) async -> UIImage? {
        let key = cacheKey ?? folderKey(for: folder, store: store)
        return await NoviCoverPreviewCache.shared.loadOrCreate(key) {
            var candidates: [(Date, @MainActor () async -> UIImage?)] = []
            for book in store.notebooks(in: folder.id) {
                candidates.append((book.createdAt, { await notebookPreview(book) }))
            }
            for document in NoviTypedDocumentStore.shared.documents where document.folderID == folder.id {
                candidates.append((document.createdAt, { await documentPreview(document) }))
            }
            for lesson in SavedLessonLibrary.lessons(in: folder.id) {
                candidates.append((lesson.createdAt, { await lessonPreview(lesson) }))
            }
            for child in store.folders(in: folder.id) {
                candidates.append((child.createdAt, { await folderPreview(for: child, store: store) }))
            }
            candidates.sort { $0.0 > $1.0 }
            var previews: [UIImage] = []
            for (_, makePreview) in candidates.prefix(6) {
                if let image = await makePreview() { previews.append(image) }
                if previews.count == 3 { break }
            }
            return folderComposition(previews, title: folder.name)
        }
    }

    static func lessonPreview(_ lesson: SavedLesson, cacheKey: String? = nil) async -> UIImage? {
        let cache = NoviCoverPreviewCache.shared
        return await cache.loadOrCreate(cacheKey ?? key(for: lesson)) {
            if let url = ImportedPresentationStore.url(from: lesson.rawContent) {
                let slide = await Task.detached(priority: .utility) { renderPDF(url: url) }.value
                if let slide { return slide }
            }
            if lesson.kind == .video {
                return renderVideoPoster(title: lesson.title, topic: lesson.rawContent)
            }
            let content = NoviGeneratedLessonCodec.decode(lesson.rawContent)?.slidesText ?? lesson.rawContent
            let slides = LessonContentParser.slides(from: content)
            if let first = slides.first {
                var slideBody = first.bullets.joined(separator: "\n")
                if !first.visual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    slideBody += "\n\nVisual: \(first.visual)"
                }
                return renderLesson(title: first.title, body: slideBody, kind: lesson.kind.rawValue)
            }
            return renderLesson(title: lesson.title, body: String(content.prefix(1800)), kind: lesson.kind.rawValue)
        }
    }

    static func notebookPreview(_ notebook: NoviNotebook, cacheKey: String? = nil) async -> UIImage? {
        guard let key = cacheKey ?? key(for: notebook) else { return nil }
        return await NoviCoverPreviewCache.shared.loadOrCreate(key) {
            NoviNotebookThumbnailCache.shared.thumbnail(for: notebook, cacheKey: key)
        }
    }

    static func documentPreview(_ document: NoviTypedDocument, cacheKey: String? = nil) async -> UIImage? {
        let key = cacheKey ?? key(for: document)
        return await NoviCoverPreviewCache.shared.loadOrCreate(key) {
            NoviDocumentPreviewCache.shared.image(for: document, cacheKey: key)
        }
    }

    nonisolated static func renderPDF(url: URL, maxPixel: CGFloat = 1600) -> UIImage? {
        guard FileManager.default.fileExists(atPath: url.path),
              let document = PDFDocument(url: url), document.pageCount > 0 else { return nil }
        // Skip genuinely empty opening pages when a later slide has visible text or
        // non-white pixels. Keep the first page when the PDF is image-only.
        var selected: PDFPage?
        for index in 0..<min(document.pageCount, 8) {
            guard let page = document.page(at: index) else { continue }
            if !(page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                selected = page
                break
            }
            let box = page.bounds(for: .mediaBox)
            let sample = page.thumbnail(of: CGSize(width: 240, height: 240 * box.height / max(1, box.width)), for: .mediaBox)
            if containsVisibleContent(sample) { selected = page; break }
        }
        // An all-blank deck has no truthful slide thumbnail; let its caller show
        // an informative title/type fallback instead of persisting a white bitmap.
        guard let selected else { return nil }
        let page = selected
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let factor = min(maxPixel / max(bounds.width, bounds.height), 3.0)
        let size = CGSize(width: max(1, bounds.width * factor), height: max(1, bounds.height * factor))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            context.cgContext.saveGState()
            context.cgContext.translateBy(x: 0, y: size.height)
            context.cgContext.scaleBy(x: factor, y: -factor)
            page.draw(with: .mediaBox, to: context.cgContext)
            context.cgContext.restoreGState()
        }
    }

    static func folderComposition(_ images: [UIImage], title: String, size: CGSize = CGSize(width: 900, height: 600)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let bounds = CGRect(origin: .zero, size: size)
            UIColor.clear.setFill()
            context.fill(bounds)
            let count = min(images.count, 3)
            if count == 0 {
                let path = UIBezierPath(roundedRect: CGRect(x: 28, y: 38, width: size.width - 56, height: size.height - 70), cornerRadius: 32)
                UIColor(red: 0.68, green: 0.81, blue: 0.94, alpha: 0.26).setFill()
                path.fill()
            } else {
                for index in (0..<count).reversed() {
                    let rect: CGRect
                    if count == 1 {
                        rect = CGRect(x: size.width * 0.19, y: size.height * 0.12, width: size.width * 0.62, height: size.height * 0.72)
                    } else if count == 2 {
                        rect = CGRect(x: size.width * (index == 0 ? 0.17 : 0.34), y: size.height * (index == 0 ? 0.13 : 0.21), width: size.width * 0.50, height: size.height * 0.65)
                    } else {
                        rect = CGRect(x: size.width * (0.12 + CGFloat(index) * 0.16), y: size.height * (0.15 + CGFloat(index) * 0.045), width: size.width * 0.49, height: size.height * 0.62)
                    }
                    context.cgContext.saveGState()
                    let path = UIBezierPath(roundedRect: rect, cornerRadius: 14)
                    path.addClip()
                    UIColor.white.setFill()
                    context.fill(rect)
                    drawAspectFit(images[index], in: rect.insetBy(dx: 4, dy: 4))
                    context.cgContext.restoreGState()
                    UIColor.black.withAlphaComponent(0.10).setStroke()
                    path.lineWidth = 1.5
                    path.stroke()
                }
                // Translucent glass front panel: content remains crisp and visible.
                let panel = CGRect(x: 22, y: 54, width: size.width - 44, height: size.height - 80)
                UIColor(red: 0.83, green: 0.91, blue: 0.98, alpha: 0.035).setFill()
                UIBezierPath(roundedRect: panel, cornerRadius: 28).fill()
                UIColor.white.withAlphaComponent(0.56).setStroke()
                let edge = UIBezierPath(roundedRect: panel, cornerRadius: 28)
                edge.lineWidth = 2
                edge.stroke()
            }
            // Small folder tab adds a clear container silhouette without hiding content.
            let tab = UIBezierPath(roundedRect: CGRect(x: 42, y: 28, width: 166, height: 54), cornerRadius: 18)
            UIColor(red: 0.76, green: 0.86, blue: 0.94, alpha: 0.38).setFill()
            tab.fill()
        }
    }

    static func renderWhiteboard(_ book: NoviNotebook, page: NoviPage, maxLongEdge: CGFloat) -> UIImage? {
        let drawing = (try? PKDrawing(data: page.drawingData)) ?? PKDrawing()
        let world = CGRect(origin: .zero, size: CGSize(width: 12_000, height: 12_000))
        var content = drawing.bounds.isNull || drawing.bounds.isEmpty ? nil : drawing.bounds
        for visual in page.whiteboardVisuals ?? [] {
            content = content.map { $0.union(visual.frame) } ?? visual.frame
        }
        if content == nil {
            let zoom = max(0.075, min(8, page.whiteboardZoomScale ?? 1))
            let origin = CGPoint(x: (page.whiteboardOffsetX ?? 5_400) / zoom, y: (page.whiteboardOffsetY ?? 5_200) / zoom)
            content = CGRect(origin: origin, size: CGSize(width: 1_200 / zoom, height: 1_600 / zoom))
        }
        guard var crop = content else { return nil }
        crop = crop.insetBy(dx: -180, dy: -180).intersection(world)
        if crop.width < 10 { crop.size.width = 1_200 }
        if crop.height < 10 { crop.size.height = 1_600 }
        let aspect = crop.width / max(1, crop.height)
        let target = crop.width >= crop.height
            ? CGSize(width: maxLongEdge, height: maxLongEdge / aspect)
            : CGSize(width: maxLongEdge * aspect, height: maxLongEdge)
        let scale = min(target.width / crop.width, target.height / crop.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            context.cgContext.saveGState()
            context.cgContext.translateBy(x: -crop.minX * scale, y: -crop.minY * scale)
            context.cgContext.scaleBy(x: scale, y: scale)
            NoviPaperBackground.draw(page.template, size: world.size, in: context.cgContext)
            if !drawing.strokes.isEmpty {
                drawing.image(from: crop, scale: scale).draw(in: crop)
            }
            for visual in page.whiteboardVisuals ?? [] {
                guard let image = UIImage(data: visual.imageData) else { continue }
                drawAspectFit(image, in: visual.frame)
            }
            drawNoviInk(page.noviInkData, in: context.cgContext)
            context.cgContext.restoreGState()
        }
    }

    static func drawNoviInk(_ data: Data?, in context: CGContext) {
        guard let data, !data.isEmpty else { return }
        for stroke in NoviInkPersistence.decode(data).strokes {
            guard let first = stroke.actualSamples.first else { continue }
            context.beginPath()
            context.move(to: CGPoint(x: CGFloat(first.position.x), y: CGFloat(first.position.y)))
            for sample in stroke.actualSamples.dropFirst() {
                context.addLine(to: CGPoint(x: CGFloat(sample.position.x), y: CGFloat(sample.position.y)))
            }
            let color = stroke.configuration.colorRGBA
            context.setStrokeColor(UIColor(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1).cgColor)
            context.setLineWidth(max(1, CGFloat(stroke.configuration.baseWidth)))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
        }
    }

    private static func drawAspectFit(_ image: UIImage, in rect: CGRect) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let factor = min(rect.width / image.size.width, rect.height / image.size.height)
        let target = CGSize(width: image.size.width * factor, height: image.size.height * factor)
        image.draw(in: CGRect(x: rect.midX - target.width / 2, y: rect.midY - target.height / 2, width: target.width, height: target.height))
    }

    nonisolated private static func containsVisibleContent(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage, let data = cg.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return false }
        let rowStride = cg.bytesPerRow
        for y in stride(from: 0, to: cg.height, by: max(1, cg.height / 16)) {
            for x in stride(from: 0, to: cg.width, by: max(1, cg.width / 16)) {
                let offset = y * rowStride + x * 4
                if offset + 2 < CFDataGetLength(data),
                   min(bytes[offset], min(bytes[offset + 1], bytes[offset + 2])) < 224 { return true }
            }
        }
        return false
    }

    private static func renderLesson(title: String, body: String, kind: String) -> UIImage {
        let size = CGSize(width: 1400, height: 1000)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.975, green: 0.984, blue: 0.998, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 22, height: size.height))
            let badge = NSAttributedString(string: kind.uppercased(), attributes: [
                .font: UIFont.systemFont(ofSize: 24, weight: .bold),
                .foregroundColor: UIColor.systemBlue
            ])
            badge.draw(at: CGPoint(x: 82, y: 74))
            let heading = NSAttributedString(string: title, attributes: [
                .font: UIFont.systemFont(ofSize: 66, weight: .bold),
                .foregroundColor: UIColor.label
            ])
            heading.draw(in: CGRect(x: 82, y: 150, width: size.width - 164, height: 180))
            let bodyText = body.trimmingCharacters(in: .whitespacesAndNewlines)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 12
            let content = NSAttributedString(string: String(bodyText.prefix(1000)), attributes: [
                .font: UIFont.systemFont(ofSize: 34, weight: .regular),
                .foregroundColor: UIColor.darkGray,
                .paragraphStyle: paragraph
            ])
            content.draw(in: CGRect(x: 88, y: 360, width: size.width - 176, height: 570))
        }
    }

    private static func renderVideoPoster(title: String, topic: String) -> UIImage {
        let size = CGSize(width: 1400, height: 1000)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.10, green: 0.14, blue: 0.22, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let glow = UIBezierPath(ovalIn: CGRect(x: 760, y: -180, width: 760, height: 760))
            UIColor.systemRed.withAlphaComponent(0.18).setFill()
            glow.fill()
            let playCircle = CGRect(x: 565, y: 235, width: 270, height: 270)
            UIColor.white.withAlphaComponent(0.94).setFill()
            UIBezierPath(ovalIn: playCircle).fill()
            let triangle = UIBezierPath()
            triangle.move(to: CGPoint(x: 675, y: 300))
            triangle.addLine(to: CGPoint(x: 675, y: 440))
            triangle.addLine(to: CGPoint(x: 780, y: 370))
            triangle.close()
            UIColor.systemRed.setFill()
            triangle.fill()
            let headline = NSAttributedString(string: title, attributes: [
                .font: UIFont.systemFont(ofSize: 52, weight: .bold),
                .foregroundColor: UIColor.white
            ])
            headline.draw(in: CGRect(x: 100, y: 585, width: size.width - 200, height: 120))
            let contextLine = NSAttributedString(string: String(topic.prefix(180)), attributes: [
                .font: UIFont.systemFont(ofSize: 27, weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(0.76)
            ])
            contextLine.draw(in: CGRect(x: 100, y: 735, width: size.width - 200, height: 130))
            let label = NSAttributedString(string: "VIDEO LESSON", attributes: [
                .font: UIFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.74)
            ])
            label.draw(at: CGPoint(x: 100, y: 105))
        }
    }
}

