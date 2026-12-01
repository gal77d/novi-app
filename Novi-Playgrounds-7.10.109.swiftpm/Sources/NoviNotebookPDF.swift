import UIKit
import PencilKit

/// Normal notebooks only; the Whiteboard exporter is deliberately unchanged.
@MainActor
enum NoviNotebookPDF {
    static func export(name: String, notebooks: [NoviNotebook]) throws -> URL {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595.5, height: 842))
        let data = renderer.pdfData { pdf in
            for notebook in notebooks {
                for page in notebook.pages {
                    let size = page.effectiveCanvasSize(fallback: notebook.canvasSize)
                    let output = CGRect(x: 0, y: 0, width: size.width / 2, height: size.height / 2)
                    pdf.beginPage(withBounds: output, pageInfo: [:])
                    let context = pdf.cgContext
                    context.saveGState()
                    context.scaleBy(x: 0.5, y: 0.5)
                    context.clip(to: CGRect(origin: .zero, size: size))
                    NoviPaperBackground.draw(page.template, size: size, in: context)
                    if let data = page.importedPDFData {
                        NoviImportedPDFView.draw(data: data, in: CGRect(origin: .zero, size: size), context: context, crop: page.importedPageCrop)
                    } else if let data = page.aiNoteImageData, let image = UIImage(data: data) {
                        let rect = NoviImportGeometry.aspectFit(image.size, in: CGRect(origin: .zero, size: size))
                        image.draw(in: rect)
                    } else if let note = page.aiNote {
                        NoviAINoteRenderer.image(note: note).draw(in: CGRect(origin: .zero, size: size))
                    }
                    for object in page.pageVisuals ?? [] {
                        context.saveGState()
                        context.translateBy(x: object.frame.midX, y: object.frame.midY)
                        context.rotate(by: CGFloat((object.rotationDegrees ?? 0) * .pi / 180))
                        let rect = CGRect(x: -object.frame.width / 2, y: -object.frame.height / 2,
                                          width: object.frame.width, height: object.frame.height)

                        // Keep naturally-vector Smart Visuals as PDF paths and text.
                        // Physical/illustrated Visuals and ordinary pasted images retain
                        // their exact bitmap appearance as a deliberate fallback.
                        let vectorDrawn = (object.crop == nil ? object.smartMetadata : nil).map { metadata in
                            NoviPDFVectorVisualRenderer.draw(metadata: metadata, in: rect, context: context)
                        } ?? false

                        if !vectorDrawn, let image = NoviPageVisualImageRenderer.displayedImage(UIImage(data: object.imageData), crop: object.crop) {
                            let ratio = min(rect.width / image.size.width, rect.height / image.size.height)
                            let target = CGRect(x: -image.size.width * ratio / 2, y: -image.size.height * ratio / 2,
                                                width: image.size.width * ratio, height: image.size.height * ratio)
                            image.draw(in: target)
                        }
                        context.restoreGState()
                    }
                    if let drawing = try? PKDrawing(data: page.drawingData) {
                        drawInk(drawing, in: context)
                    }
                    context.restoreGState()
                    // Typed page notes get their own page, never cover handwriting.
                    if page.importedAspectRatio == nil && !page.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        appendNotes(page.notes, bounds: output, to: pdf)
                    }
                }
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NoviNotebookExport-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "-")
        let url = folder.appendingPathComponent((safe.isEmpty ? "Notebook" : safe) + ".pdf")
        try data.write(to: url, options: .atomic)
        return url
    }
    private static func drawInk(_ drawing: PKDrawing, in context: CGContext) {
        for stroke in drawing.strokes {
            // Native monoline remains vector in the PDF. Textured or erased ink
            // uses PencilKit's own rendering to preserve its appearance/mask.
            guard stroke.ink.inkType == .monoline, stroke.mask == nil else {
                let isolated = PKDrawing(strokes: [stroke])
                let rect = isolated.bounds.insetBy(dx: -2, dy: -2)
                if rect.width > 0 && rect.height > 0 {
                    isolated.image(from: rect, scale: 3).draw(in: rect)
                }
                continue
            }
            guard let first = stroke.path.first else { continue }
            context.saveGState()
            context.concatenate(stroke.transform)
            context.setStrokeColor(stroke.ink.color.cgColor)
            context.setFillColor(stroke.ink.color.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            let width = max(0.1, (first.size.width + first.size.height) / 2)
            context.setLineWidth(width)
            context.move(to: first.location)
            for point in stroke.path.interpolatedPoints(by: .distance(0.75)) {
                context.addLine(to: point.location)
            }
            context.strokePath()
            if stroke.path.count == 1 {
                context.fillEllipse(in: CGRect(x: first.location.x - width / 2, y: first.location.y - width / 2, width: width, height: width))
            }
            context.restoreGState()
        }
    }
    private static func appendNotes(_ notes: String, bounds: CGRect, to pdf: UIGraphicsPDFRendererContext) {
        let storage = NSTextStorage(string: notes, attributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black])
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var index = 0
        repeat {
            let container = NSTextContainer(size: CGSize(width: bounds.width - 64, height: bounds.height - 80))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            let range = layout.glyphRange(for: container)
            guard range.length > 0 else { break }
            pdf.beginPage(withBounds: bounds, pageInfo: [:])
            layout.drawGlyphs(forGlyphRange: range, at: CGPoint(x: 32, y: 40))
            index = NSMaxRange(range)
        } while index < layout.numberOfGlyphs
    }
}
