import SwiftUI
@preconcurrency import UIKit
@preconcurrency import PDFKit
import UniformTypeIdentifiers
@preconcurrency import Vision

enum NoviLibraryImporter {
    struct PreparedImport {
        let name: String
        let pages: [NoviPage]
        let orientation: NoviPageOrientation
    }

    enum ImportError: LocalizedError {
        case unsupported(String)
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let name):
                return "Novi could not turn \(name) into a notebook. Try PDF, an image, or a text-based document."
            case .unreadable(let name):
                return "Novi could not read \(name)."
            }
        }
    }

    /// Pure preparation layer. It never touches NoviStore or SwiftUI state.
    /// Keeping file decoding separate from the @MainActor store removes the Swift 6
    /// cross-actor errors produced by the original 7.0 import implementation.
    static func prepareFilesAsync(_ urls: [URL]) async -> Result<[PreparedImport], Error> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = autoreleasepool { prepareFiles(urls) }
                continuation.resume(returning: result)
            }
        }
    }

    static func recognizeImportedText(_ data: Data) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let text: String = autoreleasepool {
                    guard let image = UIImage(data: data) else { return "" }
                    return (try? recognizeText(in: image)) ?? ""
                }
                continuation.resume(returning: text)
            }
        }
    }

    static func prepareFiles(
        _ urls: [URL]
    ) -> Result<[PreparedImport], Error> {
        do {
            var prepared: [PreparedImport] = []
            prepared.reserveCapacity(urls.count)

            for url in urls {
                prepared.append(
                    try prepareFile(url)
                )
            }

            return .success(prepared)
        } catch {
            return .failure(error)
        }
    }

    static func prepareFile(_ url: URL) throws -> PreparedImport {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let fileName = url.deletingPathExtension().lastPathComponent
        let title = fileName.isEmpty ? "Imported Notebook" : fileName

        let values = try? url.resourceValues(forKeys: [.contentTypeKey])
        let type = values?.contentType
        let ext = url.pathExtension.lowercased()

        if ext == "pdf" || type?.conforms(to: .pdf) == true {
            return try preparePDF(
                url: url,
                title: title
            )
        }

        let imageExtensions = Set(["png", "jpg", "jpeg", "heic", "webp"])
        if type?.conforms(to: .image) == true || imageExtensions.contains(ext) {
            return try prepareImage(
                url: url,
                title: title
            )
        }

        if let text = readTextDocument(url) {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                return prepareText(
                    clean,
                    title: title
                )
            }
        }

        throw ImportError.unsupported(url.lastPathComponent)
    }

    private static func preparePDF(url: URL, title: String,
        onPage: ((NoviPage, Int, Int) -> Void)? = nil,
        cancelled: () -> Bool = { false }) throws -> PreparedImport {
        guard let document = PDFDocument(url: url), document.pageCount > 0 else {
            throw ImportError.unreadable(url.lastPathComponent)
        }
        var pages: [NoviPage] = []
        var firstAspect = 612.0 / 792.0
        for index in 0..<document.pageCount {
            if cancelled() { throw CancellationError() }
            let page: NoviPage = try autoreleasepool {
                guard let pdfPage = document.page(at: index),
                      let source = pdfPage.dataRepresentation,
                      let prepared = NoviImportedPageMargins.prepare(pdf: source) else {
                    throw ImportError.unreadable("\(url.lastPathComponent), page \(index + 1)")
                }
                var page = NoviPage(template: .blank)
                page.notes = (pdfPage.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                page.importedPDFData = source
                page.importedPageCrop = prepared.crop
                page.importedLayoutVersion = 84
                page.importedAspectRatio = prepared.aspect
                page.aiNoteImageData = prepared.preview
                return page
            }
            if cancelled() { throw CancellationError() }
            if index == 0 { firstAspect = page.importedAspectRatio ?? firstAspect }
            if let onPage { onPage(page, index + 1, document.pageCount) }
            else { pages.append(page) }
        }
        return PreparedImport(name: title, pages: pages,
                              orientation: firstAspect > 1 ? .landscape : .portrait)
    }

    enum Event {
        case page(file: Int, name: String, page: NoviPage, number: Int, total: Int)
        case failed(String)
    }
    private final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func cancel() { lock.lock(); value = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// One producer, one page in preparation, independent failures per selected file.
    static func streamFiles(_ urls: [URL]) -> AsyncStream<Event> {
        AsyncStream { continuation in
            let flag = CancellationFlag()
            continuation.onTermination = { _ in flag.cancel() }
            DispatchQueue.global(qos: .userInitiated).async {
                defer { continuation.finish() }
                for (file, url) in urls.enumerated() {
                    if flag.isCancelled { return }
                    do {
                        try autoreleasepool {
                            let scoped = url.startAccessingSecurityScopedResource()
                            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                            let name = url.deletingPathExtension().lastPathComponent
                            let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
                            if url.pathExtension.lowercased() == "pdf" || type?.conforms(to: .pdf) == true {
                                _ = try preparePDF(url: url, title: name, onPage: { page, number, total in
                                    continuation.yield(.page(file: file, name: name, page: page, number: number, total: total))
                                }, cancelled: { flag.isCancelled })
                            } else {
                                let prepared = try prepareFile(url)
                                for (index, page) in prepared.pages.enumerated() {
                                    if flag.isCancelled { throw CancellationError() }
                                    continuation.yield(.page(file: file, name: prepared.name, page: page,
                                                             number: index + 1, total: prepared.pages.count))
                                }
                            }
                        }
                    } catch is CancellationError { return }
                    catch { continuation.yield(.failed(error.localizedDescription)) }
                }
            }
        }
    }

    private static func prepareImage(
        url: URL,
        title: String
    ) throws -> PreparedImport {
        let data = try Data(contentsOf: url)

        guard let image = UIImage(data: data) else {
            throw ImportError.unreadable(url.lastPathComponent)
        }

        var page = NoviPage(template: .blank)
        page.importedOriginalImageData = data
        if let prepared = NoviImportedPageMargins.prepare(imageData: data) {
            page.importedAspectRatio = prepared.aspect
            page.aiNoteImageData = prepared.preview
            page.importedPageCrop = prepared.crop
            page.importedLayoutVersion = 84
        } else {
            page.importedAspectRatio = Double(image.size.width / max(1, image.size.height))
            page.aiNoteImageData = resizedImage(image, maxDimension: 4096).pngData()
        }

        // OCR runs after the imported notebook is visible.

        let orientation: NoviPageOrientation =
            (page.importedAspectRatio ?? Double(image.size.width / max(1, image.size.height))) > 1
            ? .landscape
            : .portrait

        return PreparedImport(
            name: title,
            pages: [page],
            orientation: orientation
        )
    }

    private static func prepareText(
        _ text: String,
        title: String
    ) -> PreparedImport {
        let chunks = chunkText(
            text,
            target: 5_500
        )

        var pages: [NoviPage] = []
        pages.reserveCapacity(chunks.count)

        for chunk in chunks {
            var page = NoviPage(template: .blank)
            page.notes = chunk
            pages.append(page)
        }

        return PreparedImport(
            name: title,
            pages: pages.isEmpty
                ? [NoviPage(template: .blank)]
                : pages,
            orientation: .portrait
        )
    }

    private static func readTextDocument(_ url: URL) -> String? {
        if let value = try? String(
            contentsOf: url,
            encoding: .utf8
        ) {
            return value
        }

        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [:]

        do {
            let attributed = try NSAttributedString(
                url: url,
                options: options,
                documentAttributes: nil
            )
            return attributed.string
        } catch {
            return nil
        }
    }

    private static func recognizeText(
        in image: UIImage
    ) throws -> String {
        guard let cgImage = image.cgImage else {
            return ""
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(
            cgImage: cgImage,
            options: [:]
        )

        try handler.perform([request])

        var lines: [String] = []
        if let results = request.results {
            for observation in results {
                if let candidate = observation.topCandidates(1).first {
                    lines.append(candidate.string)
                }
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func chunkText(
        _ text: String,
        target: Int
    ) -> [String] {
        let clean = text.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard clean.count > target else {
            return [clean]
        }

        var result: [String] = []
        var cursor = clean.startIndex

        while cursor < clean.endIndex {
            let limit = clean.index(
                cursor,
                offsetBy: target,
                limitedBy: clean.endIndex
            ) ?? clean.endIndex

            var sliceEnd = limit

            if limit < clean.endIndex {
                let slice = clean[cursor..<limit]
                if let breakIndex = slice.lastIndex(of: "\n") {
                    sliceEnd = breakIndex
                }
            }

            let part = String(clean[cursor..<sliceEnd])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if !part.isEmpty {
                result.append(part)
            }

            if sliceEnd < clean.endIndex {
                cursor = sliceEnd
                if clean[cursor].isNewline { cursor = clean.index(after: cursor) }
            } else {
                cursor = clean.endIndex
            }
        }

        return result
    }

    private static func fittedSize(
        for size: CGSize,
        maxDimension: CGFloat
    ) -> CGSize {
        guard size.width > 0,
              size.height > 0 else {
            return CGSize(width: 1000, height: 1300)
        }

        let largest = max(size.width, size.height)
        let scale = min(1, maxDimension / largest)

        return CGSize(
            width: size.width * scale,
            height: size.height * scale
        )
    }

    private static func resizedImage(
        _ image: UIImage,
        maxDimension: CGFloat
    ) -> UIImage {
        let target = fittedSize(
            for: image.size,
            maxDimension: maxDimension
        )

        guard target != image.size else {
            return image
        }

        let renderer = UIGraphicsImageRenderer(
            size: target
        )

        return renderer.image { _ in
            image.draw(
                in: CGRect(
                    origin: .zero,
                    size: target
                )
            )
        }
    }
}




struct NoviImportPresentationModifier: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var errorMessage: String?
    let multiple: Bool
    let onPick: ([URL]) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                NoviDocumentPicker(
                    allowsMultipleSelection: multiple,
                    onPick: onPick
                )
            }
            .alert(
                "Import Failed",
                isPresented: errorPresented
            ) {
                Button("OK", role: .cancel) {
                    errorMessage = nil
                }
            } message: {
                Text(
                    errorMessage
                        ?? "Novi could not import that file."
                )
            }
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: {
                errorMessage != nil
            },
            set: { newValue in
                if !newValue {
                    errorMessage = nil
                }
            }
        )
    }
}

extension View {
    func noviImportPresentation(
        isPresented: Binding<Bool>,
        errorMessage: Binding<String?>,
        multiple: Bool = true,
        onPick: @escaping ([URL]) -> Void
    ) -> some View {
        modifier(
            NoviImportPresentationModifier(
                isPresented: isPresented,
                errorMessage: errorMessage,
                multiple: multiple,
                onPick: onPick
            )
        )
    }
}

struct NoviDocumentPicker: UIViewControllerRepresentable {
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(
        context: Context
    ) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.item],
            asCopy: false
        )
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(
        _ uiViewController: UIDocumentPickerViewController,
        context: Context
    ) {
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: ([URL]) -> Void

        init(onPick: @escaping ([URL]) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            onPick(urls)
        }
    }
}
