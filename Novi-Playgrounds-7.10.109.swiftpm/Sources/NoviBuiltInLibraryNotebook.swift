import SwiftUI
import Foundation
@preconcurrency import PDFKit

/// One bundled Library notebook. Its pages are always read from the unchanged PDF.
/// Ordinary notebooks continue to use their existing editor.
@MainActor
enum NoviBuiltInLibraryNotebook {
    static let id = UUID(uuidString: "287A4759-931B-45B5-90C1-2D58AC3A4612")!
    static let title = "Your AI-Powered Digital Notebook for iPad"
    private static let installedKey = "novi.library.builtInPresentation.installed.v1"

    nonisolated static func resource(_ name: String, extension ext: String) -> URL? {
        // Playgrounds defines SWIFT_PACKAGE but may not generate Bundle.module.
        // Resolve app resources and packaged resource bundles at runtime instead.
        var bundles = [Foundation.Bundle.main] + Foundation.Bundle.allBundles
        if let root = Foundation.Bundle.main.resourceURL,
           let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for child in children where child.pathExtension == "bundle" {
                if let bundle = Foundation.Bundle(url: child) { bundles.append(bundle) }
            }
        }
        for bundle in bundles {
            if let url = bundle.url(forResource: name, withExtension: ext) { return url }
            if let url = bundle.url(forResource: name, withExtension: ext, subdirectory: "Resources") { return url }
        }
        return nil
    }

    static var pdfURL: URL? { resource("NoviBuiltInPresentation", extension: "pdf") }

    /// Library-only rendering: retain the PDF page's proportions and original detail.
    static func coverThumbnail(longEdge: CGFloat) -> UIImage? {
        guard let url = pdfURL, let document = PDFDocument(url: url),
              let page = document.page(at: 0) else { return nil }
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let scale = longEdge / max(bounds.width, bounds.height)
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        return page.thumbnail(of: size, for: .cropBox)
    }

    static func exportURL(for book: NoviNotebook) -> URL? {
        if book.id == id { return pdfURL }
        return try? NoviPDFExporter.export(notebook: book)
    }

    static func install(into store: NoviStore) -> Bool {
        // Respect an existing copy, a move to Trash, and a deliberate permanent deletion.
        if store.notebooks.contains(where: { $0.id == id }) || store.trashed.contains(where: { $0.id == id }) {
            UserDefaults.standard.set(true, forKey: installedKey)
            return false
        }
        guard !UserDefaults.standard.bool(forKey: installedKey),
              let url = pdfURL, let pdf = PDFDocument(url: url), pdf.pageCount == 12 else { return false }
        let cover = resource("NoviBuiltInPresentationCover", extension: "png")
            .flatMap { try? Data(contentsOf: $0) }
        // Page records supply the Library's normal page count; the reader uses the PDF itself.
        var book = NoviNotebook(name: title, pages: (0..<pdf.pageCount).map { _ in NoviPage(template: .blank) })
        book.id = id
        book.notebookKind = .notebook
        book.pageOrientation = .landscape
        book.coverStyle = NoviCoverStyle.none.rawValue
        book.pages[0].aiNoteImageData = cover
        store.notebooks.insert(book, at: 0)
        NoviLibraryPlacementStore.record(NoviLibraryDragPayload(kind: .notebook, id: id), parentID: nil, append: false)
        UserDefaults.standard.set(true, forKey: installedKey)
        return true
    }
}

struct NoviLibraryNotebookDestination: View {
    @EnvironmentObject private var store: NoviStore
    let notebookID: UUID

    var body: some View {
        if notebookID == NoviBuiltInLibraryNotebook.id, let url = NoviBuiltInLibraryNotebook.pdfURL {
            NoviOriginalPDFNotebookView(url: url)
                .navigationTitle(store.notebooks.first(where: { $0.id == notebookID })?.name ?? NoviBuiltInLibraryNotebook.title)
                .navigationBarTitleDisplayMode(.inline)
        } else {
            NotebookView(notebookID: notebookID)
        }
    }
}

/// PDFKit displays the original PDF text, vectors and images without conversion.
/// This reader adds no annotations and never writes to the bundled source.
private struct NoviOriginalPDFNotebookView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = PDFDocument(url: url)
        view.displayMode = .singlePage
        view.displayDirection = .horizontal
        view.displaysPageBreaks = false
        view.usePageViewController(true, withViewOptions: nil)
        view.autoScales = true
        view.backgroundColor = .systemBackground
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        // Retain the current page and zoom during unrelated Library state updates.
    }
}
