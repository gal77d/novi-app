import SwiftUI

/// One ordered collection; each item retains its existing editor and card actions.
struct NoviUnifiedLibraryGrid: View {
    let books: [NoviNotebook]
    let lessons: [SavedLesson]
    let documents: [NoviTypedDocument]
    let parentID: UUID?
    let recent: Bool
    let openBook: (NoviNotebook) -> Void
    let exportBook: (NoviNotebook) -> Void
    let openLesson: (SavedLesson) -> Void
    let openDocument: (NoviTypedDocument) -> Void
    let lessonsChanged: () -> Void

    private enum Item: Identifiable {
        case book(NoviNotebook), lesson(SavedLesson), document(NoviTypedDocument)
        var id: String {
            switch self {
            case .book(let item): return "book:" + item.id.uuidString
            case .lesson(let item): return "lesson:" + item.id.uuidString
            case .document(let item): return "document:" + item.id.uuidString
            }
        }
        var date: Date {
            switch self {
            case .book(let item): return item.createdAt
            case .lesson(let item): return item.createdAt
            case .document(let item): return item.createdAt
            }
        }
        func order(parent: UUID?) -> Double {
            let fallback = -date.timeIntervalSince1970
            switch self {
            case .book(let item):
                return NoviLibraryPlacementStore.order(for: .init(kind: .notebook, id: item.id), parentID: parent, fallback: fallback)
            case .lesson(let item):
                return NoviLibraryPlacementStore.order(for: .init(kind: .lesson, id: item.id), parentID: parent, fallback: fallback)
            case .document: return fallback
            }
        }
    }
    private var items: [Item] {
        let values = books.map(Item.book) + lessons.map(Item.lesson) + documents.map(Item.document)
        // Resolve persisted ordering once per item, not repeatedly during comparison.
        return values.map { ($0, recent ? -$0.date.timeIntervalSince1970 : $0.order(parent: parentID)) }
            .sorted { lhs, rhs in
                if lhs.1 == rhs.1 { return lhs.0.id < rhs.0.id }
                return lhs.1 < rhs.1
            }.map { $0.0 }
    }
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 18, alignment: .top)], spacing: 18) {
            ForEach(items) { item in
                switch item {
                case .book(let book):
                    NotebookCard(book: book, open: { openBook(book) }, export: { exportBook(book) })
                case .lesson(let lesson):
                    LessonLibrarySection(lessons: [lesson], open: openLesson, onLibraryChanged: lessonsChanged, compact: true)
                case .document(let document):
                    NoviTypedDocumentCard(document: document, open: { openDocument(document) })
                }
            }
        }
    }
}

struct NoviImportProgressView: View {
    var message = "Importing pages…"
    var cancel: () -> Void = {}
    var body: some View {
        HStack(spacing: 14) {
            ProgressView()
            Text(message).font(.callout).lineLimit(2)
            Button("Stop", action: cancel).buttonStyle(.bordered)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding()
        .accessibilityLabel(message)
    }
}
