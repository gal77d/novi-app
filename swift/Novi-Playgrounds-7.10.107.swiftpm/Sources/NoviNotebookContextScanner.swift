import Foundation

/// One bounded context pass used by notebook-aware AI features.
/// It intentionally never invents a subject from a blank notebook title.
@MainActor
enum NoviNotebookContextScanner {
    struct Result {
        let context: String
        let meaningfulCharacterCount: Int
        let didReachDeadline: Bool

        var hasMeaningfulContent: Bool { meaningfulCharacterCount >= 12 }
    }

    static let emptyMessage = "There’s nothing in this notebook yet. Add some notes or describe what you want help with."

    static func scan(
        store: NoviStore,
        bookID: UUID,
        currentPageID: UUID? = nil,
        maximumDuration: TimeInterval = 10,
        progress: @escaping (String) -> Void
    ) async -> Result {
        guard let initialBook = store.notebook(bookID) else {
            return Result(context: "", meaningfulCharacterCount: 0, didReachDeadline: false)
        }

        let deadline = Date().addingTimeInterval(max(1, maximumDuration))
        progress("Scanning this notebook…")

        // Current page first, then the rest. That makes a ten-second budget useful even
        // for a large notebook and prevents a distant old page from determining the topic.
        var pageIDs: [UUID] = []
        if let currentPageID, initialBook.pages.contains(where: { $0.id == currentPageID }) {
            pageIDs.append(currentPageID)
        }
        pageIDs.append(contentsOf: initialBook.pages.map(\.id).filter { !pageIDs.contains($0) })

        // Only OCR pages that actually contain ink and do not already have recognition.
        // Existing typed text, transcript text and visual metadata are read immediately.
        for pageID in pageIDs {
            guard Date() < deadline,
                  let book = store.notebook(bookID),
                  let index = book.pages.firstIndex(where: { $0.id == pageID }) else { break }
            let page = book.pages[index]
            let cached = (page.aiText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if cached.isEmpty && !page.drawingData.isEmpty {
                progress("Reading handwriting on page \(index + 1)…")
                if let text = try? await NoviAI.handwriting(page: page) {
                    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty,
                       store.notebook(bookID)?.pages.first(where: { $0.id == page.id })?.drawingData == page.drawingData {
                        store.updateAIText(bookID: bookID, pageID: page.id, text: clean)
                    }
                }
            }
        }

        progress("Checking notes, visuals, and lecture context…")
        guard let book = store.notebook(bookID) else {
            return Result(context: "", meaningfulCharacterCount: 0, didReachDeadline: Date() >= deadline)
        }

        var sections: [String] = []
        var meaningfulCount = 0

        func append(_ label: String, _ raw: String?) {
            guard let raw else { return }
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            meaningfulCount += clean.count
            sections.append("[\(label)]\n\(clean)")
        }

        // Put current page content first in the assembled context as well.
        let orderedPages: [(Int, NoviPage)] = pageIDs.compactMap { id in
            guard let index = book.pages.firstIndex(where: { $0.id == id }) else { return nil }
            return (index, book.pages[index])
        }
        for (index, page) in orderedPages {
            append("Page \(index + 1) handwriting", page.aiText)
            append("Page \(index + 1) typed notes", page.notes)
            append("Page \(index + 1) AI note", page.aiNote?.plainText)

            let visualTopics = (page.pageVisuals ?? []).compactMap { visual -> String? in
                if let locked = visual.smartMetadata?.topicLock.requestedTopic
                    .trimmingCharacters(in: .whitespacesAndNewlines), !locked.isEmpty {
                    return locked
                }
                let title = visual.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return title.isEmpty ? nil : title
            }
            if !visualTopics.isEmpty {
                append("Page \(index + 1) visual topics", visualTopics.joined(separator: ", "))
            }

            let whiteboardTopics = (page.whiteboardVisuals ?? []).compactMap { visual -> String? in
                if let locked = visual.smartMetadata?.topicLock.requestedTopic
                    .trimmingCharacters(in: .whitespacesAndNewlines), !locked.isEmpty {
                    return locked
                }
                let title = visual.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return title.isEmpty ? nil : title
            }
            if !whiteboardTopics.isEmpty {
                append("Whiteboard visual topics", whiteboardTopics.joined(separator: ", "))
            }
        }

        for (index, lecture) in book.lectures.enumerated() {
            let interpreted = (lecture.interpretedTranscript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = (lecture.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            append("Lecture \(index + 1) transcript", interpreted.isEmpty ? raw : interpreted)
        }

        guard meaningfulCount >= 12 else {
            // The notebook name is deliberately NOT used as a fake subject when the body is empty.
            return Result(context: "", meaningfulCharacterCount: meaningfulCount, didReachDeadline: Date() >= deadline)
        }

        let name = book.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            sections.insert("[Notebook]\n\(name)", at: 0)
        }
        return Result(
            context: sections.joined(separator: "\n\n"),
            meaningfulCharacterCount: meaningfulCount,
            didReachDeadline: Date() >= deadline
        )
    }
}
