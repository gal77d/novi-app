import SwiftUI
import UIKit
import CoreText

struct NoviLessonExportButton: View {
    let lesson: SavedLesson
    @State private var share: ShareItem?
    @State private var error: String?
    var body: some View {
        Button {
            do { share = ShareItem(url: try NoviLessonPDF.export(lesson)) }
            catch { self.error = error.localizedDescription }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Export lesson")
        .sheet(item: $share) { item in ShareSheet(items: [item.url]) }
        .alert("Could not export lesson", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "Please try again.") }
    }
}

@MainActor
enum NoviLessonPDF {
    static func export(_ lesson: SavedLesson) throws -> URL {
        if lesson.kind == .presentation,
           let original = ImportedPresentationStore.url(from: lesson.rawContent) {
            guard FileManager.default.fileExists(atPath: original.path) else {
                throw NSError(domain: "NoviExport", code: 1, userInfo: [NSLocalizedDescriptionKey: "The original presentation file is unavailable. Import it again before exporting."])
            }
            return original
        }
        var sections: [(String, String)] = []
        if let package = NoviGeneratedLessonCodec.decode(lesson.rawContent) {
            sections.append(("Summary", package.summary))
            for (index, slide) in LessonContentParser.slides(from: package.slidesText).enumerated() {
                sections.append(("Slide \(index + 1): \(slide.title)", slide.bullets.map { "• " + $0 }.joined(separator: "\n") + (slide.notes.isEmpty ? "" : "\n\nSpeaker notes\n" + slide.notes)))
            }
            sections.append(("Teaching script", package.teachingScript))
            if let presentation = package.presentation {
                sections.append(("Presentation source", presentation.url))
            }
            if !package.videoQuery.isEmpty {
                var url = URLComponents(string: "https://www.youtube.com/results")!
                url.queryItems = [URLQueryItem(name: "search_query", value: package.videoQuery)]
                sections.append(("Video search (not a downloaded video)", url.url?.absoluteString ?? package.videoQuery))
            }
        } else if lesson.kind == .presentation {
            for (index, slide) in LessonContentParser.slides(from: lesson.rawContent).enumerated() {
                sections.append(("Slide \(index + 1): \(slide.title)", slide.bullets.map { "• " + $0 }.joined(separator: "\n") + "\n\n" + slide.notes))
            }
        } else {
            sections.append((lesson.kind == .video ? "Video lesson notes and links" : "Lesson", lesson.rawContent))
        }
        let text = NSMutableAttributedString(string: lesson.title + "\n", attributes: [.font: UIFont.boldSystemFont(ofSize: 24), .foregroundColor: UIColor.black])
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 10
        text.append(NSAttributedString(string: lesson.audience + "\n\n", attributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.darkGray]))
        for (heading, body) in sections where !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text.append(NSAttributedString(string: heading + "\n", attributes: [.font: UIFont.boldSystemFont(ofSize: 16), .foregroundColor: UIColor.black, .paragraphStyle: paragraph]))
            text.append(NSAttributedString(string: body + "\n\n", attributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black, .paragraphStyle: paragraph]))
        }
        let bounds = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let setter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        let data = renderer.pdfData { pdf in
            var position = 0
            var number = 1
            while position < text.length {
                pdf.beginPage()
                let context = pdf.cgContext
                context.saveGState()
                context.textMatrix = .identity
                context.translateBy(x: 0, y: bounds.height)
                context.scaleBy(x: 1, y: -1)
                let area = CGPath(rect: bounds.insetBy(dx: 42, dy: 48), transform: nil)
                let frame = CTFramesetterCreateFrame(setter, CFRange(location: position, length: 0), area, nil)
                CTFrameDraw(frame, context)
                let visible = CTFrameGetVisibleStringRange(frame)
                context.restoreGState()
                NSString(string: "Novi · \(number)").draw(at: CGPoint(x: 42, y: bounds.height - 28), withAttributes: [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor.gray])
                guard visible.length > 0 else { break }
                position += visible.length
                number += 1
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NoviExport-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = lesson.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent((safe.isEmpty ? "Lesson" : safe) + ".pdf")
        try data.write(to: url, options: .atomic)
        return url
    }
}
