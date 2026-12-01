import Foundation
@preconcurrency import UIKit
@preconcurrency import PDFKit
@preconcurrency import Vision
import ImageIO

/// Test-only files. No writes to the notebook library or original imports.
actor NoviExamFiles {
    static let shared = NoviExamFiles()
    private var revisions: [UUID: Int] = [:]
    private var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NoviTests", isDirectory: true)
    }
    private func createDirectories() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Attachments"), withIntermediateDirectories: true)
    }
    func load() throws -> (documents: [NoviExamDocument], warnings: [String]) {
        try createDirectories()
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var documents: [NoviExamDocument] = []
        var warnings: [String] = []
        for url in urls where url.pathExtension == "json" {
            do {
                let document = try JSONDecoder().decode(NoviExamDocument.self, from: Data(contentsOf: url))
                guard document.schemaVersion == 1 else { throw NoviExamFailure.message("Unknown test version") }
                documents.append(document)
            } catch { warnings.append("Could not open \(url.lastPathComponent). The saved file was kept.") }
        }
        return (documents.sorted { $0.updatedAt > $1.updatedAt }, warnings)
    }
    func save(_ document: NoviExamDocument, revision: Int) throws {
        guard revision >= (revisions[document.id] ?? 0) else { return }
        try createDirectories()
        var snapshot = document
        snapshot.pauseClock()
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: root.appendingPathComponent(document.id.uuidString + ".json"), options: .atomic)
        revisions[document.id] = revision
    }
    func importFile(_ url: URL) throws -> NoviExamSource {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try createDirectories()
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 50_000_000 else { throw NoviExamFailure.message("This file is larger than 50 MB. Import a smaller PDF or split it into sections.") }
        let ext = url.pathExtension.lowercased()
        let filename = UUID().uuidString + "." + ext
        let copy = root.appendingPathComponent("Attachments").appendingPathComponent(filename)
        try FileManager.default.copyItem(at: url, to: copy)
        do {
            var source = NoviExamSource(title: url.lastPathComponent, attachmentName: filename, passages: [])
            if ext == "pdf" {
                guard let pdf = PDFDocument(url: copy), !pdf.isLocked, pdf.pageCount > 0 else {
                    throw NoviExamFailure.message("This PDF is locked or unreadable.")
                }
                for index in 0..<pdf.pageCount {
                    try Task.checkCancellation()
                    guard let page = pdf.page(at: index) else {
                        source.notices.append("Page \(index + 1) could not be read."); continue
                    }
                    var text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty {
                        let bounds = page.bounds(for: .mediaBox)
                        let scale = 1800 / max(1, max(bounds.width, bounds.height))
                        let thumbnail = page.thumbnail(of: CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale)), for: .mediaBox)
                        if let data = thumbnail.pngData() { text = (try? recognizeImage(data)) ?? "" }
                        source.notices.append("Page \(index + 1): text was read from an image; check equations and quotations in the source preview.")
                    }
                    append(text, label: "\(source.title) · page \(index + 1)", to: &source)
                }
            } else if ["txt", "text", "md"].contains(ext) {
                let text = try String(contentsOf: copy, encoding: .utf8)
                append(text, label: source.title, to: &source)
            } else if ext == "rtf" {
                let document = try NSAttributedString(url: copy, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
                append(document.string, label: source.title, to: &source)
            } else if ["jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "webp", "bmp"].contains(ext) {
                let text = try recognizeImage(Data(contentsOf: copy))
                source.notices.append("Image text was recognised automatically. Check the preview; visual relationships without readable text are not assessed.")
                append(text, label: source.title, to: &source)
            } else { throw NoviExamFailure.message("Supported files: PDF, UTF-8 text, RTF and images. Export this document as PDF first.") }
            if source.passages.isEmpty { source.notices.append("No readable text was found. This source will not contribute questions.") }
            return source
        } catch {
            try? FileManager.default.removeItem(at: copy) // Only the new failed temporary copy.
            throw error
        }
    }
    private func append(_ text: String, label: String, to source: inout NoviExamSource) {
        let chunks = NoviExamRules.chunks(text)
        if chunks.isEmpty { source.notices.append("\(label): no readable text; excluded.") }
        for (index, chunk) in chunks.enumerated() {
            source.passages.append(NoviExamPassage(label: chunks.count > 1 ? "\(label) · excerpt \(index + 1)" : label, text: chunk))
        }
    }
    func recognizeImage(_ data: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2200] as CFDictionary) else {
            throw NoviExamFailure.message("The image could not be decoded.")
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

@MainActor
enum NoviExamNotebookReader {
    static func read(_ book: NoviNotebook, progress: (String) -> Void) async throws -> NoviExamSource {
        var result = NoviExamSource(title: book.name, notebookID: book.id, passages: [])
        func add(_ text: String, _ label: String) {
            for (index, chunk) in NoviExamRules.chunks(text).enumerated() {
                result.passages.append(NoviExamPassage(label: "\(book.name) · \(label) · excerpt \(index + 1)", text: chunk))
            }
        }
        for (index, page) in book.pages.enumerated() {
            try Task.checkCancellation()
            progress("Reading \(book.name), page \(index + 1) of \(book.pages.count)…")
            add(page.notes, "page \(index + 1), typed notes")
            if let note = page.aiNote { add(note.plainText, "page \(index + 1), saved note") }
            if !page.drawingData.isEmpty || !(page.noviInkData ?? Data()).isEmpty {
                do {
                    let text = try await NoviAI.handwriting(page: page)
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if let cached = page.aiText, !cached.isEmpty { add(cached, "page \(index + 1), previously recognised handwriting") }
                        result.notices.append("Page \(index + 1): fresh handwriting recognition returned no text; review the included source preview.")
                    } else { add(text, "page \(index + 1), handwriting") }
                    if !(page.noviInkData ?? Data()).isEmpty {
                        result.notices.append("Page \(index + 1) contains legacy ink. Open it in the notebook editor to convert it, then refresh this test source for complete handwriting coverage.")
                    }
                }
                catch {
                    if let cached = page.aiText, !cached.isEmpty { add(cached, "page \(index + 1), previously recognised handwriting") }
                    result.notices.append("Page \(index + 1): handwriting could not be refreshed; only existing readable text is included.")
                }
            } else if let cached = page.aiText { add(cached, "page \(index + 1), recognised text") }
            if let image = page.aiNoteImageData, page.notes.isEmpty, page.aiNote == nil {
                do { add(try await NoviExamFiles.shared.recognizeImage(image), "page \(index + 1), image text") }
                catch { result.notices.append("Page \(index + 1): image text could not be read.") }
            }
            let images = (page.pageVisuals ?? []).map(\.imageData) + (page.whiteboardVisuals ?? []).map(\.imageData)
            for (imageIndex, data) in images.enumerated() {
                if let text = try? await NoviExamFiles.shared.recognizeImage(data), !text.isEmpty {
                    add(text, "page \(index + 1), visual \(imageIndex + 1) text")
                } else { result.notices.append("Page \(index + 1), visual \(imageIndex + 1): no readable text; visual meaning was not inferred.") }
            }
        }
        for (index, lecture) in book.lectures.enumerated() {
            let raw = (lecture.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let text = raw.isEmpty ? (lecture.interpretedTranscript ?? "") : raw
            if text.isEmpty { result.notices.append("Lecture \(index + 1) has no saved transcript; audio was not reprocessed.") }
            else { add(text, "lecture \(index + 1) transcript") }
        }
        if result.passages.isEmpty { result.notices.append("No readable study content was found; this notebook contributes no questions.") }
        return result
    }
}
