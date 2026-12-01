import SwiftUI

/// Owned by the presenting view; cancellation keeps pages already committed to the store.
@MainActor
final class NoviImportJob: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var message = "Preparing import…"
    private var task: Task<Void, Never>?
    func cancel() { task?.cancel() }
    func start(_ urls: [URL], store: NoviStore, folderID: UUID? = nil, notebookID: UUID? = nil,
               completion: @escaping ([UUID], String?) -> Void) {
        guard !running else { return }
        running = true
        message = "Preparing first page…"
        task = Task { @MainActor in
            var books: [Int: UUID] = [:]
            var order: [UUID] = []
            var failures: [String] = []
            var pages = 0
            for await event in NoviLibraryImporter.streamFiles(urls) {
                if Task.isCancelled { break }
                switch event {
                case let .page(file, name, page, number, total):
                    let id: UUID
                    if let target = notebookID {
                        // The notebook may have been deleted while the file was preparing.
                        guard store.notebook(target) != nil else { continue }
                        id = target
                        store.appendImportedPages(bookID: id, pages: [page])
                    } else if let existing = books[file] {
                        guard store.notebook(existing) != nil else { continue }
                        id = existing
                        store.appendImportedPages(bookID: id, pages: [page])
                    } else {
                        id = store.addImportedNotebook(name: name, pages: [page], fileID: folderID,
                            orientation: (page.importedAspectRatio ?? 1) > 1 ? .landscape : .portrait)
                        books[file] = id
                    }
                    if !order.contains(id) { order.append(id) }
                    pages += 1
                    message = "\(name) · page \(number) of \(total)"
                case .failed(let reason): failures.append(reason)
                }
            }
            let cancelled = Task.isCancelled
            // A single OCR pass per book, after all pages are present. No duplicate per-page scans.
            for id in order { Task { await store.completeImportedText(bookID: id) } }
            if cancelled { failures.append("Import stopped. \(pages) imported pages were kept.") }
            running = false
            task = nil
            completion(order, failures.isEmpty ? nil : failures.joined(separator: "\n\n"))
        }
    }
}
