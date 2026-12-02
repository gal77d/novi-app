import SwiftUI
import PhotosUI
import PencilKit
@preconcurrency import UIKit
@preconcurrency import PDFKit
import UniformTypeIdentifiers
import ImageIO
@preconcurrency import AVFoundation
import Speech
import AuthenticationServices
@preconcurrency import Vision

// MARK: - Models

enum PaperTemplate: String, CaseIterable, Codable, Identifiable {
    case blank = "Blank"
    case ruled = "Ruled"
    case grid = "Grid"
    case dotted = "Dotted"
    case cornell = "Cornell"
    var id: String { rawValue }
}

enum NoviNotebookKind: String, CaseIterable, Codable, Identifiable {
    case notebook = "Notebook"
    case whiteboard = "Whiteboard"
    var id: String { rawValue }
}

enum NoviPageOrientation: String, CaseIterable, Codable, Identifiable {
    case portrait = "Portrait"
    case landscape = "Landscape"
    var id: String { rawValue }
}

enum NoviPaperSize: String, CaseIterable, Codable, Identifiable {
    case standard = "Standard"
    case a4 = "A4"
    case wideStudy = "Wide Study"
    var id: String { rawValue }

    func logicalSize(for orientation: NoviPageOrientation) -> CGSize {
        let portrait: CGSize
        switch self {
        case .standard: portrait = CGSize(width: 1180, height: 1527)
        case .a4: portrait = CGSize(width: 1191, height: 1684)
        case .wideStudy: portrait = CGSize(width: 1680, height: 1260)
        }
        if self == .wideStudy || orientation == .portrait { return portrait }
        return CGSize(width: portrait.height, height: portrait.width)
    }
}

struct NoviWhiteboardVisual: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var imageData: Data
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    // Visual 2.0 metadata is optional so every older whiteboard still decodes.
    var objectKind: NoviVisualObjectKind? = nil
    var smartMetadata: NoviSmartVisualMetadata? = nil

    var effectiveObjectKind: NoviVisualObjectKind { objectKind ?? .ordinaryImage }
    var isSmartVisual: Bool { effectiveObjectKind == .smartVisual && smartMetadata != nil }

    var frame: CGRect {
        CGRect(
            x: x,
            y: y,
            width: width,
            height: height
        )
    }

    mutating func apply(_ frame: CGRect) {
        x = frame.origin.x
        y = frame.origin.y
        width = frame.size.width
        height = frame.size.height
    }
}

struct NoviPage: Identifiable, Codable, Equatable {
    var id = UUID()
    var template: PaperTemplate = .blank
    var drawingData = Data()
    // Separate canonical storage for strokes rendered by NoviInkEngine. Optional
    // preserves every existing PencilKit-only notebook/whiteboard unchanged.
    var noviInkData: Data? = nil
    var notes = ""
    var aiText: String? = nil
    var aiNote: NoviAINotePage? = nil
    // Optional for backwards compatibility. Whiteboard visuals are independent,
    // persistent objects that move/zoom with the virtual canvas.
    var whiteboardVisuals: [NoviWhiteboardVisual]? = nil
    // Whiteboard camera state is persisted separately from the PencilKit drawing.
    // Optional fields keep all notebooks created before the stable-camera rebuild decodable.
    var whiteboardZoomScale: Double? = nil
    var whiteboardOffsetX: Double? = nil
    var whiteboardOffsetY: Double? = nil
    // Generated visuals inserted directly onto a normal notebook page.
    // Optional keeps every notebook saved before 7.3 fully decodable.
    var pageVisuals: [NoviPageVisual]? = nil
    // AI Notes are stored as a high-resolution page image. This is intentionally
    // separate from PencilKit so Add to Notebook is instant and letter shapes
    // stay crisp instead of being approximated by thousands of tiny strokes.
    var aiNoteImageData: Data? = nil
    var importedPDFData: Data? = nil
    var importedAspectRatio: Double? = nil
    var importedPageCrop: NoviNormalizedCrop? = nil
    var importedLayoutVersion: Int? = nil
    var importedOriginalImageData: Data? = nil
    var importedFramingIsManual: Bool? = nil

    /// Empty serialized ink is still an unannotated page. Unknown data is kept safe.
    var hasImportAnnotations: Bool {
        if !drawingData.isEmpty {
            guard let drawing = try? PKDrawing(data: drawingData), drawing.strokes.isEmpty else { return true }
        }
        if let ink = noviInkData, !ink.isEmpty {
            guard let document = try? JSONDecoder().decode(NoviInkDocument.self, from: ink),
                  document.strokes.isEmpty else { return true }
        }
        return !(pageVisuals ?? []).isEmpty
    }

    func effectiveCanvasSize(fallback: CGSize) -> CGSize {
        guard let ratio = importedAspectRatio, ratio.isFinite, ratio > 0.1, ratio < 10 else { return fallback }
        return CGSize(width: fallback.width, height: fallback.width / CGFloat(ratio))
    }
}

struct NoviLecture: Identifiable, Codable, Equatable {
    var id = UUID()
    var createdAt = Date()
    var fileName: String
    var duration: TimeInterval
    var markers: [String] = []
    // Raw speech-recognition output is always preserved for the student to inspect.
    var transcript: String? = nil
    var transcriptIsPartial: Bool? = nil
    // Novi AI reasons from an interpreted understanding instead of blindly trusting
    // every speech-recognition token. These are optional for backward compatibility.
    var interpretedTranscript: String? = nil
    var transcriptInterpretationNotes: [String]? = nil
    var lecturerQuestion: String? = nil
    var conclusion: String? = nil
    // Optional source metadata keeps every lecture from older Novi builds decodable.
    // Live microphone recordings leave these nil; course/video capture fills them in.
    var sourceKind: String? = nil
    var sourceTitle: String? = nil
    var sourceURL: String? = nil
}

struct NoviFileContainer: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var createdAt = Date()
    // "File" was Novi's original container type. It is now presented as a Folder.
    // Optional parent keeps every existing saved library decodable and allows unlimited nesting.
    var parentFolderID: UUID? = nil
    // Optional keeps every pre-cover Novi library backwards compatible.
    var coverStyle: String? = nil
    var coverImageBase64: String? = nil
}

struct NoviNotebook: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var createdAt = Date()
    var isFavorite = false
    var fileID: UUID? = nil
    var pages: [NoviPage]
    var lectures: [NoviLecture] = []
    // Optional fields keep every older Novi library decodable.
    var notebookKind: NoviNotebookKind? = nil
    var pageOrientation: NoviPageOrientation? = nil
    // Optional keeps notebooks created before the paper-engine rebuild decodable.
    var paperSize: NoviPaperSize? = nil
    var coverStyle: String? = nil
    var coverImageBase64: String? = nil

    var effectiveKind: NoviNotebookKind { notebookKind ?? .notebook }
    var effectiveOrientation: NoviPageOrientation { pageOrientation ?? .portrait }
    var effectivePaperSize: NoviPaperSize { paperSize ?? .standard }

    var canvasSize: CGSize {
        switch (effectiveKind, effectiveOrientation) {
        case (.notebook, _): return effectivePaperSize.logicalSize(for: effectiveOrientation)
        // Whiteboards are a single enormous spatial surface rather than pages.
        // Infinite whiteboards use a viewport-sized PencilKit surface and virtual
        // camera transforms. These reference dimensions are only for export/fallbacks.
        case (.whiteboard, .portrait): return CGSize(width: 1200, height: 1600)
        case (.whiteboard, .landscape): return CGSize(width: 1600, height: 1200)
        }
    }
}

struct NoviFlashcard: Identifiable, Codable, Equatable {
    var id = UUID()
    var front: String
    var back: String
}

struct NoviFlashcardDeck: Identifiable, Codable, Equatable {
    var id = UUID()
    var bookID: UUID
    var title: String
    var createdAt = Date()
    var cards: [NoviFlashcard]
}

@MainActor
final class NoviStore: ObservableObject {
    @Published var files: [NoviFileContainer] = [] { didSet { scheduleSave() } }
    @Published var notebooks: [NoviNotebook] = [] { didSet { scheduleSave() } }
    @Published var trashed: [NoviNotebook] = [] { didSet { scheduleSave() } }
    @Published var flashcardDecks: [NoviFlashcardDeck] = [] { didSet { scheduleSave() } }
    private var saveTask: Task<Void, Never>?
    private let key = "novi.playgrounds.safe.v4" // legacy UserDefaults migration key
    private let libraryFileName = "novi-library-v4.json"

    init() {
        load()
        // The automatic "Welcome to Novi" notebook has been retired. Existing
        // copies are removed once; a fresh library starts clean.
        if removeStarterGuideIfPresent() { saveNow() }
        if NoviBuiltInLibraryNotebook.install(into: self) { saveNow() }
    }

    func addFile(name: String, parentFolderID: UUID? = nil) -> UUID {
        let folder = NoviFileContainer(name: name, parentFolderID: parentFolderID)
        files.insert(folder, at: 0)
        NoviLibraryPlacementStore.record(
            NoviLibraryDragPayload(kind: .folder, id: folder.id),
            parentID: parentFolderID
        )
        return folder.id
    }

    func file(_ id: UUID) -> NoviFileContainer? { files.first { $0.id == id } }

    func folders(in parentFolderID: UUID?) -> [NoviFileContainer] {
        files.filter { $0.parentFolderID == parentFolderID }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func notebooks(in fileID: UUID?) -> [NoviNotebook] {
        notebooks.filter { $0.fileID == fileID }
    }

    func moveNotebook(_ notebookID: UUID, to folderID: UUID?) {
        guard let index = notebooks.firstIndex(where: { $0.id == notebookID }) else { return }
        notebooks[index].fileID = folderID
        NoviLibraryPlacementStore.record(
            NoviLibraryDragPayload(kind: .notebook, id: notebookID),
            parentID: folderID
        )
    }

    func moveFolder(_ folderID: UUID, to parentID: UUID?) {
        guard folderID != parentID,
              let index = files.firstIndex(where: { $0.id == folderID }) else { return }
        // Prevent putting a folder inside one of its descendants.
        var cursor = parentID
        while let id = cursor {
            if id == folderID { return }
            cursor = file(id)?.parentFolderID
        }
        files[index].parentFolderID = parentID
        NoviLibraryPlacementStore.record(
            NoviLibraryDragPayload(kind: .folder, id: folderID),
            parentID: parentID
        )
    }

    func flattenedFolders() -> [(folder: NoviFileContainer, depth: Int)] {
        var result: [(NoviFileContainer, Int)] = []
        func walk(_ parent: UUID?, depth: Int) {
            for folder in folders(in: parent) {
                result.append((folder, depth))
                walk(folder.id, depth: depth + 1)
            }
        }
        walk(nil, depth: 0)
        return result
    }

    func notebooksRecursively(in folderID: UUID) -> [NoviNotebook] {
        var ids: Set<UUID> = [folderID]
        func collect(_ id: UUID) {
            for child in folders(in: id) {
                ids.insert(child.id)
                collect(child.id)
            }
        }
        collect(folderID)
        return notebooks.filter { book in
            guard let id = book.fileID else { return false }
            return ids.contains(id)
        }
    }

    func addLessonTextToNotebook(bookID: UUID, title: String, text: String) {
        guard let index = notebooks.firstIndex(where: { $0.id == bookID }) else { return }
        let template = notebooks[index].pages.last?.template ?? .blank
        var page = NoviPage(template: template)
        page.notes = "\(title)\n\n\(text)"
        notebooks[index].pages.append(page)
    }

    func addNotebook(
        name: String,
        template: PaperTemplate,
        kind: NoviNotebookKind = .notebook,
        orientation: NoviPageOrientation = .portrait,
        paperSize: NoviPaperSize = .standard,
        fileID: UUID? = nil
    ) -> UUID {
        var book = NoviNotebook(
            name: name,
            fileID: fileID,
            pages: [NoviPage(template: template)],
            notebookKind: kind,
            pageOrientation: orientation,
            paperSize: paperSize
        )
        // New notebooks/whiteboards default to a live first-page preview rather than
        // an artificial cover. Existing saved notebooks keep their old cover value.
        book.coverStyle = NoviCoverStyle.none.rawValue
        notebooks.insert(book, at: 0)
        NoviLibraryPlacementStore.record(
            NoviLibraryDragPayload(kind: .notebook, id: book.id),
            parentID: fileID
        )
        return book.id
    }

    func addImportedNotebook(
        name: String,
        pages: [NoviPage],
        fileID: UUID? = nil,
        orientation: NoviPageOrientation = .portrait
    ) -> UUID {
        let safePages = pages.isEmpty ? [NoviPage(template: .blank)] : pages
        var book = NoviNotebook(
            name: name,
            fileID: fileID,
            pages: safePages,
            notebookKind: .notebook,
            pageOrientation: orientation
        )
        book.coverStyle = NoviCoverStyle.none.rawValue
        notebooks.insert(book, at: 0)
        NoviLibraryPlacementStore.record(
            NoviLibraryDragPayload(kind: .notebook, id: book.id),
            parentID: fileID
        )
        return book.id
    }

    func completeImportedText(bookID: UUID) async {
        guard let book = notebook(bookID) else { return }
        for page in book.pages where page.notes.isEmpty && page.aiNote == nil {
            guard let data = page.aiNoteImageData else { continue }
            let text = await NoviLibraryImporter.recognizeImportedText(data)
            guard !text.isEmpty,
                  let bi = notebooks.firstIndex(where: { $0.id == bookID }),
                  let pi = notebooks[bi].pages.firstIndex(where: { $0.id == page.id }),
                  notebooks[bi].pages[pi].notes.isEmpty,
                  notebooks[bi].pages[pi].aiNoteImageData == data else { continue }
            notebooks[bi].pages[pi].notes = text
        }
    }

    func appendImportedPages(bookID: UUID, pages: [NoviPage]) {
        guard !pages.isEmpty,
              let index = notebooks.firstIndex(where: { $0.id == bookID }) else { return }
        notebooks[index].pages.append(contentsOf: pages)
    }

    /// Upgrade untouched imports in the background. Never move
    /// existing handwriting or image objects by silently changing their page.
    func refreshImportedPageLayout(bookID: UUID, pageID: UUID) async {
        guard let page = notebook(bookID)?.pages.first(where: { $0.id == pageID }),
              page.importedLayoutVersion != 84, page.aiNote == nil,
              page.importedFramingIsManual != true,
              page.importedPDFData != nil || page.aiNoteImageData != nil,
              !page.hasImportAnnotations else { return }
        let pdfData = page.importedPDFData
        let imageData = page.importedOriginalImageData ?? page.aiNoteImageData
        // Re-evaluate the retained original so earlier over-tight automatic crops expand.
        let existingCrop: NoviNormalizedCrop? = nil
        let prepared = await Task.detached(priority: .utility) { () -> NoviImportedPageMargins.Prepared? in
            if let pdf = pdfData { return NoviImportedPageMargins.prepare(pdf: pdf, trim: existingCrop == nil, override: existingCrop) }
            if let image = imageData {
                return NoviImportedPageMargins.prepare(imageData: image, trim: existingCrop == nil, override: existingCrop)
            }
            return nil
        }.value
        guard !Task.isCancelled, let prepared,
              let bookIndex = notebooks.firstIndex(where: { $0.id == bookID }),
              let pageIndex = notebooks[bookIndex].pages.firstIndex(where: { $0.id == pageID }) else { return }
        let current = notebooks[bookIndex].pages[pageIndex]
        // Recheck after awaiting: the student may have started writing meanwhile.
        guard !current.hasImportAnnotations,
              current.importedPDFData == page.importedPDFData,
              current.aiNoteImageData == page.aiNoteImageData,
              current.importedLayoutVersion != 84 else { return }
        if page.importedPDFData == nil, page.importedOriginalImageData == nil {
            notebooks[bookIndex].pages[pageIndex].importedOriginalImageData = page.aiNoteImageData
        }
        notebooks[bookIndex].pages[pageIndex].importedPageCrop = prepared.crop
        notebooks[bookIndex].pages[pageIndex].importedAspectRatio = prepared.aspect
        notebooks[bookIndex].pages[pageIndex].aiNoteImageData = prepared.preview
        notebooks[bookIndex].pages[pageIndex].importedLayoutVersion = 84
        notebooks[bookIndex].pages[pageIndex].importedFramingIsManual = nil
        if pageIndex == 0 {
            notebooks[bookIndex].pageOrientation = prepared.aspect > 1 ? .landscape : .portrait
        }
    }

    func setImportedPageFrame(bookID: UUID, pageID: UUID, crop: NoviNormalizedCrop) throws {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else { return }
        var page = notebooks[bi].pages[pi]
        if let legacy = page.noviInkData, !legacy.isEmpty {
            guard let document = try? JSONDecoder().decode(NoviInkDocument.self, from: legacy), document.strokes.isEmpty else {
                throw NoviCloudFailure(message: "Open this page first so its older handwriting can finish loading, then adjust its edges.")
            }
        }
        let prepared: NoviImportedPageMargins.Prepared?
        let full: NoviImportedPageMargins.Prepared?
        if let pdf = page.importedPDFData {
            full = NoviImportedPageMargins.prepare(pdf: pdf, trim: false)
            prepared = NoviImportedPageMargins.prepare(pdf: pdf, trim: false, override: crop)
        } else if let data = page.importedOriginalImageData ?? page.aiNoteImageData {
            full = NoviImportedPageMargins.prepare(imageData: data, trim: false)
            prepared = NoviImportedPageMargins.prepare(imageData: data, trim: false, override: crop)
            if page.importedOriginalImageData == nil { page.importedOriginalImageData = data }
        } else { return }
        guard let prepared, let full else { throw NoviCloudFailure(message: "The original page could not be read.") }
        let oldSize = page.effectiveCanvasSize(fallback: notebooks[bi].canvasSize)
        let newSize = CGSize(width: oldSize.width, height: oldSize.width / prepared.aspect)
        let transform = NoviImportCoordinateMap.transform(oldSize: oldSize, sourceAspect: full.aspect,
            oldCrop: NoviImportPageGeometry.validCrop(page.importedPageCrop) ?? .full,
            newSize: newSize, newCrop: NoviImportPageGeometry.validCrop(crop) ?? .full)
        if !page.drawingData.isEmpty {
            guard let drawing = try? PKDrawing(data: page.drawingData) else {
                throw NoviCloudFailure(message: "This page's handwriting could not be read. Its layout was left unchanged.")
            }
            page.drawingData = drawing.transformed(using: transform).dataRepresentation()
        }
        if var objects = page.pageVisuals {
            for i in objects.indices { objects[i].apply(objects[i].frame.applying(transform)) }
            page.pageVisuals = objects
        }
        page.importedPageCrop = crop
        page.importedAspectRatio = prepared.aspect
        page.aiNoteImageData = prepared.preview
        page.importedLayoutVersion = 84
        page.importedFramingIsManual = true
        notebooks[bi].pages[pi] = page
    }

    func notebook(_ id: UUID) -> NoviNotebook? { notebooks.first { $0.id == id } }

    func rename(_ id: UUID, to name: String) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        notebooks[i].name = name
    }

    func renameFile(_ id: UUID, to name: String) {
        guard let i = files.firstIndex(where: { $0.id == id }) else { return }
        files[i].name = name
    }

    func toggleFavorite(_ id: UUID) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        notebooks[i].isFavorite.toggle()
    }

    func moveToTrash(_ id: UUID) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        trashed.append(notebooks.remove(at: i))
    }

    func restore(_ id: UUID) {
        guard let i = trashed.firstIndex(where: { $0.id == id }) else { return }
        notebooks.insert(trashed.remove(at: i), at: 0)
    }

    func deletePermanently(_ id: UUID) {
        guard let book = trashed.first(where: { $0.id == id }) else { return }
        for lecture in book.lectures where !lecture.fileName.isEmpty {
            let url = LectureRecorder.documentsURL.appendingPathComponent(lecture.fileName)
            try? FileManager.default.removeItem(at: url)
        }
        flashcardDecks.removeAll { $0.bookID == id }
        trashed.removeAll { $0.id == id }
    }

    func updateFolderCover(_ id: UUID, style: String?, imageBase64: String?) {
        guard let index = files.firstIndex(where: { $0.id == id }) else { return }
        files[index].coverStyle = style
        files[index].coverImageBase64 = imageBase64
    }

    func updateNotebookCover(_ id: UUID, style: String?, imageBase64: String?) {
        guard let index = notebooks.firstIndex(where: { $0.id == id }) else { return }
        notebooks[index].coverStyle = style
        notebooks[index].coverImageBase64 = imageBase64
    }

    func deleteFile(_ id: UUID) {
        // Keep content safe. Direct notebooks return to the root, while child folders become root folders.
        for i in notebooks.indices where notebooks[i].fileID == id {
            notebooks[i].fileID = nil
        }
        for i in files.indices where files[i].parentFolderID == id {
            files[i].parentFolderID = nil
        }
        files.removeAll { $0.id == id }
    }

    func updateDrawing(bookID: UUID, pageID: UUID, data: Data) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else { return }
        notebooks[bi].pages[pi].drawingData = data
        notebooks[bi].pages[pi].aiText = nil
    }

    func updateNoviInk(bookID: UUID, pageID: UUID, data: Data) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else { return }
        notebooks[bi].pages[pi].noviInkData = data
    }

    @discardableResult
    func deletePage(bookID: UUID, pageID: UUID) -> UUID? {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              notebooks[bi].pages.count > 1,
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else {
            return nil
        }

        notebooks[bi].pages.remove(at: pi)
        let nextIndex = min(pi, notebooks[bi].pages.count - 1)
        return notebooks[bi].pages[nextIndex].id
    }

    func updateNotes(bookID: UUID, pageID: UUID, notes: String) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else { return }
        notebooks[bi].pages[pi].notes = notes
    }

    func updateAIText(bookID: UUID, pageID: UUID, text: String) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else { return }
        notebooks[bi].pages[pi].aiText = text
    }

    func renameLecture(bookID: UUID, lectureID: UUID, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let li = notebooks[bi].lectures.firstIndex(where: { $0.id == lectureID }) else { return }
        notebooks[bi].lectures[li].sourceTitle = String(clean.prefix(200))
        flushRecordingChanges()
    }

    func updateLectureTranscript(bookID: UUID, lectureID: UUID, transcript: String) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let li = notebooks[bi].lectures.firstIndex(where: { $0.id == lectureID }) else { return }
        notebooks[bi].lectures[li].transcript = transcript
        notebooks[bi].lectures[li].transcriptIsPartial = false
        // A changed raw transcript invalidates a previous semantic interpretation.
        notebooks[bi].lectures[li].interpretedTranscript = nil
        notebooks[bi].lectures[li].transcriptInterpretationNotes = nil
    }

    func updateLectureInterpretation(
        bookID: UUID,
        lectureID: UUID,
        interpretedTranscript: String,
        notes: [String]
    ) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let li = notebooks[bi].lectures.firstIndex(where: { $0.id == lectureID }) else { return }
        notebooks[bi].lectures[li].interpretedTranscript = interpretedTranscript
        notebooks[bi].lectures[li].transcriptInterpretationNotes = notes
    }

    func updateLectureQuestion(bookID: UUID, lectureID: UUID, question: String) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let li = notebooks[bi].lectures.firstIndex(where: { $0.id == lectureID }) else { return }
        notebooks[bi].lectures[li].lecturerQuestion = question
    }

    func updateLectureConclusion(bookID: UUID, lectureID: UUID, conclusion: String) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let li = notebooks[bi].lectures.firstIndex(where: { $0.id == lectureID }) else { return }
        notebooks[bi].lectures[li].conclusion = conclusion
    }

    func addPage(bookID: UUID, after pageID: UUID, sameTemplate: Bool = true) -> UUID? {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else { return nil }
        let template = sameTemplate ? notebooks[bi].pages[pi].template : .blank
        let page = NoviPage(template: template)
        notebooks[bi].pages.insert(page, at: pi + 1)
        return page.id
    }

    func addGeneratedVisualToPage(
        bookID: UUID,
        pageID: UUID,
        title: String,
        imageData: Data,
        objectKind: NoviVisualObjectKind = .smartVisual,
        smartMetadata: NoviSmartVisualMetadata? = nil,
        preferredCenter: CGPoint? = nil,
        textContent: String? = nil
    ) -> UUID? {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              notebooks[bi].effectiveKind == .notebook,
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else {
            return nil
        }

        let pageSize: CGSize = notebooks[bi].canvasSize
        // Keep this arithmetic deliberately explicit. Swift Playgrounds' Swift 6
        // type-checker can struggle with deeply nested generic min/max/Optional.map
        // expressions in this very large source file.
        let sourceImage = UIImage(data: imageData)
        var sourceRatio: CGFloat = 1.35
        if let sourceImage {
            let imageWidth: CGFloat = sourceImage.size.width
            let imageHeight: CGFloat = max(CGFloat(1), sourceImage.size.height)
            let rawRatio: CGFloat = imageWidth / imageHeight
            sourceRatio = min(CGFloat(6), max(CGFloat(0.15), rawRatio))
        }

        let targetFraction: CGFloat
        let minimumWidth: CGFloat
        let maximumWidth: CGFloat
        let heightFraction: CGFloat
        switch objectKind {
        case .smartVisual:
            targetFraction = 0.90
            minimumWidth = 620
            maximumWidth = 980
            heightFraction = 0.72
        case .text:
            targetFraction = 0.56
            minimumWidth = 260
            maximumWidth = 680
            heightFraction = 0.55
        case .ordinaryImage:
            targetFraction = 0.64
            minimumWidth = 360
            maximumWidth = 820
            heightFraction = 0.55
        }

        let proposedWidth: CGFloat = pageSize.width * targetFraction
        var width: CGFloat = max(minimumWidth, proposedWidth)
        width = min(maximumWidth, width)

        var height: CGFloat = width / sourceRatio
        let maxHeight: CGFloat = pageSize.height * heightFraction
        if height > maxHeight {
            height = maxHeight
            width = height * sourceRatio
        }

        let halfWidth: CGFloat = width / 2
        let halfHeight: CGFloat = height / 2
        let fallbackX: CGFloat = pageSize.width / 2
        let requestedY: CGFloat = pageSize.height * 0.25
        let minimumCenterY: CGFloat = 110 + halfHeight
        let maximumCenterY: CGFloat = pageSize.height - halfHeight - 40
        let fallbackY: CGFloat = min(maximumCenterY, max(minimumCenterY, requestedY))
        let fallbackCenter = CGPoint(x: fallbackX, y: fallbackY)
        let center: CGPoint = preferredCenter ?? fallbackCenter

        let minimumOrigin: CGFloat = 20
        let maximumOriginX: CGFloat = max(minimumOrigin, pageSize.width - width - 20)
        let maximumOriginY: CGFloat = max(minimumOrigin, pageSize.height - height - 20)
        let requestedOriginX: CGFloat = center.x - halfWidth
        let requestedOriginY: CGFloat = center.y - halfHeight
        let originX: CGFloat = min(maximumOriginX, max(minimumOrigin, requestedOriginX))
        let originY: CGFloat = min(maximumOriginY, max(minimumOrigin, requestedOriginY))

        let visual = NoviPageVisual(
            title: title,
            imageData: imageData,
            x: originX,
            y: originY,
            width: width,
            height: height,
            objectKind: objectKind,
            smartMetadata: smartMetadata,
            textContent: textContent
        )

        if notebooks[bi].pages[pi].pageVisuals == nil {
            notebooks[bi].pages[pi].pageVisuals = []
        }
        notebooks[bi].pages[pi].pageVisuals?.append(visual)
        return visual.id
    }

    func updatePageVisuals(
        bookID: UUID,
        pageID: UUID,
        visuals: [NoviPageVisual]
    ) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else {
            return
        }
        notebooks[bi].pages[pi].pageVisuals = visuals
    }

    func addGeneratedVisualToWhiteboard(
        bookID: UUID,
        pageID: UUID,
        title: String,
        imageData: Data,
        objectKind: NoviVisualObjectKind = .smartVisual,
        smartMetadata: NoviSmartVisualMetadata? = nil,
        preferredCenter: CGPoint? = nil
    ) -> UUID? {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              notebooks[bi].effectiveKind == .whiteboard,
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else {
            return nil
        }

        let storedZoom: CGFloat = notebooks[bi].pages[pi].whiteboardZoomScale ?? 1
        let zoom: CGFloat = max(CGFloat(0.18), storedZoom)
        let offsetX = notebooks[bi].pages[pi].whiteboardOffsetX
        let offsetY = notebooks[bi].pages[pi].whiteboardOffsetY
        // Place new material near the visible camera when possible. Keep the
        // Optional arithmetic explicit for Swift Playgrounds' type-checker.
        var visibleCentreX: CGFloat = 6000
        var visibleCentreY: CGFloat = 6000
        if let preferredCenter {
            visibleCentreX = preferredCenter.x
            visibleCentreY = preferredCenter.y
        } else {
            if let offsetX { visibleCentreX = (offsetX + 520) / zoom }
            if let offsetY { visibleCentreY = (offsetY + 380) / zoom }
        }

        let width: CGFloat = 620
        let height: CGFloat = 470
        let minimumObjectOrigin: CGFloat = 40
        let maximumObjectX: CGFloat = 12_000 - width - 40
        let maximumObjectY: CGFloat = 12_000 - height - 40
        let requestedObjectX: CGFloat = visibleCentreX - width / 2
        let requestedObjectY: CGFloat = visibleCentreY - height / 2
        let objectX: CGFloat = min(maximumObjectX, max(minimumObjectOrigin, requestedObjectX))
        let objectY: CGFloat = min(maximumObjectY, max(minimumObjectOrigin, requestedObjectY))

        let visual = NoviWhiteboardVisual(
            title: title,
            imageData: imageData,
            x: objectX,
            y: objectY,
            width: width,
            height: height,
            objectKind: objectKind,
            smartMetadata: smartMetadata
        )
        if notebooks[bi].pages[pi].whiteboardVisuals == nil {
            notebooks[bi].pages[pi].whiteboardVisuals = []
        }
        notebooks[bi].pages[pi].whiteboardVisuals?.append(visual)
        return visual.id
    }

    func updateWhiteboardVisuals(
        bookID: UUID,
        pageID: UUID,
        visuals: [NoviWhiteboardVisual]
    ) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else {
            return
        }
        notebooks[bi].pages[pi].whiteboardVisuals = visuals
    }

    func updateWhiteboardViewport(
        bookID: UUID,
        pageID: UUID,
        zoomScale: Double,
        offsetX: Double,
        offsetY: Double
    ) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else {
            return
        }
        notebooks[bi].pages[pi].whiteboardZoomScale = zoomScale
        notebooks[bi].pages[pi].whiteboardOffsetX = offsetX
        notebooks[bi].pages[pi].whiteboardOffsetY = offsetY
    }

    func addGeneratedVisualPage(
        bookID: UUID,
        after pageID: UUID,
        title: String,
        imageData: Data,
        plainText: String
    ) -> UUID? {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              notebooks[bi].effectiveKind == .notebook,
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }) else {
            return nil
        }

        var page = NoviPage(template: .blank)
        page.notes = plainText
        page.aiText = plainText
        page.aiNoteImageData = imageData
        notebooks[bi].pages.insert(page, at: pi + 1)
        return page.id
    }

    func addAINotePages(bookID: UUID, after pageID: UUID, document: NoviAINoteDocument) -> [UUID] {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let pi = notebooks[bi].pages.firstIndex(where: { $0.id == pageID }),
              !document.pages.isEmpty else { return [] }

        let template = notebooks[bi].pages[pi].template
        var insertIndex = pi + 1
        var newIDs: [UUID] = []

        for note in document.pages {
            // Render the finished note page once at 3x resolution. The notebook stores
            // the PNG directly, so adding a page does not depend on expensive PencilKit
            // stroke conversion and the typography remains exactly as previewed.
            let image = NoviAINoteRenderer.image(
                note: note,
                size: CGSize(width: 2700, height: 3480),
                contentScale: 3.0
            )
            guard let png = image.pngData(), !png.isEmpty else { continue }

            var page = NoviPage(template: template)
            page.aiNote = note
            page.aiText = note.plainText
            page.aiNoteImageData = png
            notebooks[bi].pages.insert(page, at: insertIndex)
            newIDs.append(page.id)
            insertIndex += 1
        }
        return newIDs
    }

    func addLecture(bookID: UUID, lecture: NoviLecture) {
        guard let i = notebooks.firstIndex(where: { $0.id == bookID }) else { return }
        notebooks[i].lectures.insert(lecture, at: 0)
    }

    func deleteLecture(bookID: UUID, lectureID: UUID) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let li = notebooks[bi].lectures.firstIndex(where: { $0.id == lectureID }) else { return }
        let fileName = notebooks[bi].lectures[li].fileName
        notebooks[bi].lectures.remove(at: li)
        guard !fileName.isEmpty else { return }
        let url = LectureRecorder.documentsURL.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: url)
    }

    func addMarker(bookID: UUID, lectureID: UUID, text: String) {
        guard let bi = notebooks.firstIndex(where: { $0.id == bookID }),
              let li = notebooks[bi].lectures.firstIndex(where: { $0.id == lectureID }) else { return }
        notebooks[bi].lectures[li].markers.append(text)
    }

    func flashcardDecks(for bookID: UUID) -> [NoviFlashcardDeck] {
        flashcardDecks
            .filter { $0.bookID == bookID }
            .compactMap(sanitizedFlashcardDeck)
            .sorted { $0.createdAt > $1.createdAt }
    }

    func saveFlashcardDeck(_ deck: NoviFlashcardDeck) {
        guard let cleanDeck = sanitizedFlashcardDeck(deck), !cleanDeck.cards.isEmpty else { return }
        if let index = flashcardDecks.firstIndex(where: { $0.id == cleanDeck.id }) {
            flashcardDecks[index] = cleanDeck
        } else {
            flashcardDecks.insert(cleanDeck, at: 0)
        }
    }

    private func sanitizedFlashcardDeck(_ deck: NoviFlashcardDeck) -> NoviFlashcardDeck? {
        let forbidden = [
            "question for lecturer",
            "question for the lecturer",
            "ai pen selection",
            "lecture marker",
            "markers/questions",
            "begin_card",
            "end_card"
        ]
        let removablePrefixes = [
            "FRONT:", "BACK:", "QUESTION:", "ANSWER:",
            "CARD FRONT:", "CARD BACK:", "Q:", "A:"
        ]

        func clean(_ raw: String) -> String {
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            var changed = true
            while changed {
                changed = false
                let upper = value.uppercased()
                for prefix in removablePrefixes where upper.hasPrefix(prefix) {
                    value = String(value.dropFirst(prefix.count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                    break
                }
            }
            return value
        }

        var seen = Set<String>()
        let cards = deck.cards.compactMap { card -> NoviFlashcard? in
            let front = clean(card.front)
            let back = clean(card.back)
            guard !front.isEmpty, !back.isEmpty else { return nil }

            let combined = (front + "\n" + back).lowercased()
            guard !forbidden.contains(where: { combined.contains($0) }) else { return nil }

            let key = front.lowercased()
            guard seen.insert(key).inserted else { return nil }
            return NoviFlashcard(id: card.id, front: front, back: back)
        }

        guard !cards.isEmpty else { return nil }
        var cleanDeck = deck
        cleanDeck.cards = cards
        return cleanDeck
    }

    func deleteFlashcardDeck(_ deckID: UUID) {
        flashcardDecks.removeAll { $0.id == deckID }
    }

    func renameFlashcardDeck(_ deckID: UUID, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              let index = flashcardDecks.firstIndex(where: { $0.id == deckID }) else {
            return
        }
        flashcardDecks[index].title = name
    }

    /// Educational source for Study generation only.
    /// Deliberately excludes lecture markers, saved lecturer questions, AI conversations,
    /// and other Novi-generated metadata so Study never studies Novi itself.
    func studySourceText(bookID: UUID) -> String {
        guard let book = notebook(bookID) else { return "" }
        var parts: [String] = []

        for page in book.pages {
            let handwriting = (page.aiText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let typed = page.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !handwriting.isEmpty { parts.append(handwriting) }
            if !typed.isEmpty { parts.append(typed) }
        }

        for lecture in book.lectures {
            let interpreted = (lecture.interpretedTranscript ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = (lecture.transcript ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let educational = interpreted.isEmpty ? raw : interpreted
            if !educational.isEmpty { parts.append(educational) }
        }

        return parts.joined(separator: "\n\n")
    }

    func sourceText(bookID: UUID) -> String {
        guard let book = notebook(bookID) else { return "" }
        var parts: [String] = ["NOTEBOOK: \(book.name)"]

        for (index, page) in book.pages.enumerated() {
            let handwriting = (page.aiText ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            let typed = page.notes.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            if !handwriting.isEmpty {
                parts.append("[Page \(index + 1) handwriting]\n\(handwriting)")
            }
            if !typed.isEmpty {
                parts.append("[Page \(index + 1) typed notes]\n\(typed)")
            }
        }

        for (index, lecture) in book.lectures.enumerated() {
            let interpreted = (lecture.interpretedTranscript ?? "")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            let raw = (lecture.transcript ?? "")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            let educational = interpreted.isEmpty ? raw : interpreted
            if !educational.isEmpty {
                let label = interpreted.isEmpty ? "raw transcript" : "interpreted transcript"
                parts.append("[Lecture \(index + 1) \(label)]\n\(educational)")
            }
            if !lecture.markers.isEmpty {
                parts.append("[Lecture \(index + 1) markers]\n" + lecture.markers.joined(separator: "\n"))
            }
            if let question = lecture.lecturerQuestion?.trimmingCharacters(in: .whitespacesAndNewlines), !question.isEmpty {
                parts.append("[Lecture \(index + 1) saved lecturer question]\n\(question)")
            }
            if let conclusion = lecture.conclusion?.trimmingCharacters(in: .whitespacesAndNewlines), !conclusion.isEmpty {
                parts.append("[Lecture \(index + 1) saved conclusion]\n\(conclusion)")
            }
        }

        return parts.joined(separator: "\n\n")
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private var libraryURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(libraryFileName)
    }

    func flushRecordingChanges() {
        saveTask?.cancel()
        saveNow()
    }

    private func saveNow() {
        struct Snapshot: Codable {
            var schemaVersion: Int?
            var files: [NoviFileContainer]
            var notebooks: [NoviNotebook]
            var trashed: [NoviNotebook]
            var flashcardDecks: [NoviFlashcardDeck]?
        }
        do {
            let data = try JSONEncoder().encode(
                Snapshot(schemaVersion: 6, files: files, notebooks: notebooks, trashed: trashed, flashcardDecks: flashcardDecks)
            )
            try data.write(to: libraryURL, options: .atomic)
        } catch {
            // Keep a small compatibility fallback rather than losing the user's latest state.
            if let data = try? JSONEncoder().encode(
                Snapshot(schemaVersion: 6, files: files, notebooks: notebooks, trashed: trashed, flashcardDecks: flashcardDecks)
            ) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private func load() {
        struct Snapshot: Codable {
            var schemaVersion: Int?
            var files: [NoviFileContainer]
            var notebooks: [NoviNotebook]
            var trashed: [NoviNotebook]
            var flashcardDecks: [NoviFlashcardDeck]?
        }
        struct OldSnapshot: Codable { var notebooks: [NoviNotebook]; var trashed: [NoviNotebook] }

        let diskData = try? Data(contentsOf: libraryURL)
        let legacyData = UserDefaults.standard.data(forKey: key)
        guard let data = diskData ?? legacyData else { return }

        if let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
            files = snap.files
            notebooks = snap.notebooks
            trashed = snap.trashed
            flashcardDecks = (snap.flashcardDecks ?? []).compactMap(sanitizedFlashcardDeck)
            upgradeStaticAINotesToEditableInk()
            let removedStarterGuide = removeStarterGuideIfPresent()
            performStage2Migrations(from: snap.schemaVersion ?? 4)
            if diskData == nil || (snap.schemaVersion ?? 4) < 6 || removedStarterGuide { saveNow() } // one-time migration from old builds
        } else if let old = try? JSONDecoder().decode(OldSnapshot.self, from: data) {
            notebooks = old.notebooks; trashed = old.trashed
            upgradeStaticAINotesToEditableInk()
            _ = removeStarterGuideIfPresent()
            performStage2Migrations(from: 3)
            saveNow()
        }
    }

    private func performStage2Migrations(from schemaVersion: Int) {
        guard schemaVersion < 6 else { return }

        // Existing covers are deliberately left untouched. A nil legacy cover continues
        // to render exactly as it did; only newly-created notebooks default to No Cover.
        for folder in files.sorted(by: { $0.createdAt > $1.createdAt }) {
            NoviLibraryPlacementStore.seedIfMissing(
                NoviLibraryDragPayload(kind: .folder, id: folder.id),
                parentID: folder.parentFolderID
            )
        }
        for book in notebooks.sorted(by: { $0.createdAt > $1.createdAt }) {
            NoviLibraryPlacementStore.seedIfMissing(
                NoviLibraryDragPayload(kind: .notebook, id: book.id),
                parentID: book.fileID
            )
        }
        for lesson in SavedLessonLibrary.load().sorted(by: { $0.createdAt > $1.createdAt }) {
            NoviLibraryPlacementStore.seedIfMissing(
                NoviLibraryDragPayload(kind: .lesson, id: lesson.id),
                parentID: lesson.folderID
            )
        }
    }

    @discardableResult
    private func removeStarterGuideIfPresent() -> Bool {
        let retiredNames: Set<String> = ["Welcome to Novi", "Introduction to Novi"]
        let notebookCount = notebooks.count
        let trashCount = trashed.count
        notebooks.removeAll { retiredNames.contains($0.name.trimmingCharacters(in: .whitespacesAndNewlines)) }
        trashed.removeAll { retiredNames.contains($0.name.trimmingCharacters(in: .whitespacesAndNewlines)) }
        UserDefaults.standard.set(true, forKey: "novi.safe.welcomeNotebook.v3")
        return notebooks.count != notebookCount || trashed.count != trashCount
    }

    private func upgradeStaticAINotesToEditableInk() {
        // Older AI-note pages used an expensive raster-to-PencilKit conversion.
        // Preserve the notes as visual pages instead: generate a crisp PNG once and
        // leave the user's normal PencilKit layer free for handwriting on top.
        var changed = false
        for notebookIndex in notebooks.indices {
            for pageIndex in notebooks[notebookIndex].pages.indices {
                guard let note = notebooks[notebookIndex].pages[pageIndex].aiNote,
                      notebooks[notebookIndex].pages[pageIndex].aiNoteImageData == nil else { continue }
                let image = NoviAINoteRenderer.image(
                    note: note,
                    size: CGSize(width: 2700, height: 3480),
                    contentScale: 3.0
                )
                if let png = image.pngData(), !png.isEmpty {
                    notebooks[notebookIndex].pages[pageIndex].aiNoteImageData = png
                    notebooks[notebookIndex].pages[pageIndex].aiText = note.plainText
                    changed = true
                }
            }
        }
        if changed { saveNow() }
    }
}

// MARK: - Logo

struct NoviLogo: View {
    var size: CGFloat = 44
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(Color(red: 0.10, green: 0.11, blue: 0.10))
            RoundedRectangle(cornerRadius: size * 0.08, style: .continuous)
                .fill(Color(red: 0.82, green: 0.91, blue: 0.96))
                .frame(width: size * 0.19, height: size * 0.47)
                .rotationEffect(.degrees(-8)).offset(x: -size * 0.11)
            RoundedRectangle(cornerRadius: size * 0.08, style: .continuous)
                .fill(Color(red: 0.87, green: 0.94, blue: 0.82))
                .frame(width: size * 0.19, height: size * 0.47)
                .rotationEffect(.degrees(8)).offset(x: size * 0.11)
            Circle().fill(Color(red: 0.82, green: 0.72, blue: 0.42))
                .frame(width: size * 0.09, height: size * 0.09)
                .offset(x: size * 0.31, y: -size * 0.31)
        }
        .frame(width: size, height: size)
    }
}
