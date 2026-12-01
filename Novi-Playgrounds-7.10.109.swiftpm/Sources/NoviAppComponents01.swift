import SwiftUI
import PhotosUI
import PencilKit
@preconcurrency import UIKit
@preconcurrency import PDFKit
import UniformTypeIdentifiers
import ImageIO
@preconcurrency import AVFoundation
import FoundationModels
import Speech
import AuthenticationServices
@preconcurrency import Vision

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
