import SwiftUI
import Foundation
import PencilKit
@preconcurrency import UIKit
import UniformTypeIdentifiers
import CoreTransferable
@preconcurrency import Vision

// MARK: - Explicit clipboard image import

@MainActor
enum NoviClipboardImageImporter {
    enum ClipboardContent {
        case image(Data)
        case text(String)
    }

    enum ImportError: LocalizedError {
        case noImage
        case unreadableImage

        var errorDescription: String? {
            switch self {
            case .noImage:
                return "There isn't an image on the clipboard. Copy an image first, then choose Paste."
            case .unreadableImage:
                return "Novi found clipboard content, but it could not read it as an image."
            }
        }
    }

    /// Reads the clipboard only after explicit user intent. Images remain ordinary
    /// page images; copied text becomes a normal page text object.
    static func loadContentFromUserPaste() async throws -> ClipboardContent {
        let pasteboard = UIPasteboard.general

        if let image = pasteboard.image,
           let data = normalizedImageData(image) {
            return .image(data)
        }

        if let string = pasteboard.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !string.isEmpty {
            return .text(string)
        }

        // Some apps expose images only through an item provider.
        if let data = try? await loadImageDataFromUserPaste() {
            return .image(data)
        }

        throw ImportError.noImage
    }

    /// Reads the general pasteboard only after a user invokes Paste / Cmd-V.
    /// Nothing in this importer performs network activity or converts the image into a Smart Visual.
    static func loadImageDataFromUserPaste() async throws -> Data {
        let pasteboard = UIPasteboard.general

        // Fast path for normal image copies from Photos, Safari, ChatGPT, Files, etc.
        if let image = pasteboard.image,
           let data = normalizedImageData(image) {
            return data
        }

        let providers = pasteboard.itemProviders
        guard !providers.isEmpty else { throw ImportError.noImage }

        let preferredTypes: [UTType] = [
            .png,
            .jpeg,
            .heic,
            .image
        ]

        for provider in providers {
            for type in preferredTypes where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                if let data = try? await loadData(provider: provider, typeIdentifier: type.identifier),
                   let image = UIImage(data: data),
                   let normalized = normalizedImageData(image) {
                    return normalized
                }
            }

            // Some apps expose an UIImage object rather than a direct data representation.
            if provider.canLoadObject(ofClass: UIImage.self),
               let image = try? await loadImageObject(provider: provider),
               let normalized = normalizedImageData(image) {
                return normalized
            }
        }

        throw ImportError.unreadableImage
    }

    private static func loadData(provider: NSItemProvider, typeIdentifier: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, error in
                if let data {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(throwing: ImportError.unreadableImage)
                }
            }
        }
    }

    private static func loadImageObject(provider: NSItemProvider) async throws -> UIImage {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadObject(ofClass: UIImage.self) { object, error in
                if let image = object as? UIImage {
                    continuation.resume(returning: image)
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(throwing: ImportError.unreadableImage)
                }
            }
        }
    }

    private static func normalizedImageData(_ image: UIImage) -> Data? {
        // Keep clipboard paste local and preserve enough detail for deep notebook zoom.
        // Bound pathological screenshots to avoid huge allocations inside Swift Playgrounds.
        let maxDimension: CGFloat = 6000
        let longest = max(image.size.width, image.size.height)
        let scale = longest > maxDimension ? maxDimension / longest : 1
        let targetSize = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))

        let normalized: UIImage
        if abs(scale - 1) < 0.001 {
            normalized = image
        } else {
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            normalized = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        }

        if normalizedHasAlpha(normalized), let png = normalized.pngData() {
            return png
        }
        return normalized.jpegData(compressionQuality: 0.94) ?? normalized.pngData()
    }

    private static func normalizedHasAlpha(_ image: UIImage) -> Bool {
        guard let alphaInfo = image.cgImage?.alphaInfo else { return false }
        switch alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            return true
        default:
            return false
        }
    }
}

// MARK: - Library drag/drop + unified placement

extension UTType {
    static let noviLibraryItem = UTType(exportedAs: "com.novi.library-item")
}

struct NoviLibraryDragPayload: Codable, Hashable, Transferable {
    enum Kind: String, Codable, Hashable {
        case folder
        case notebook
        case lesson
    }

    var kind: Kind
    var id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .noviLibraryItem)
    }
}

extension Notification.Name {
    static let noviLibraryPlacementDidChange = Notification.Name("novi.library.placement.changed")
}

enum NoviLibraryPlacementStore {
    private struct Placement: Codable {
        var key: String
        var parentID: UUID?
        var order: Double
    }

    private static let defaultsKey = "novi.library.unifiedPlacement.v1"

    private static func key(for payload: NoviLibraryDragPayload) -> String {
        "\(payload.kind.rawValue):\(payload.id.uuidString)"
    }

    private static func load() -> [String: Placement] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let values = try? JSONDecoder().decode([Placement].self, from: data) else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: values.map { ($0.key, $0) })
    }

    private static func save(_ values: [String: Placement]) {
        guard let data = try? JSONEncoder().encode(Array(values.values)) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
        NotificationCenter.default.post(name: .noviLibraryPlacementDidChange, object: nil)
    }

    static func record(_ payload: NoviLibraryDragPayload, parentID: UUID?, append: Bool = true) {
        var values = load()
        let parentOrders = values.values.filter { $0.parentID == parentID }.map(\.order)
        let order = append ? ((parentOrders.max() ?? 0) + 1) : ((parentOrders.min() ?? 0) - 1)
        values[key(for: payload)] = Placement(key: key(for: payload), parentID: parentID, order: order)
        save(values)
    }

    /// Seeds placement during migration without disturbing an order the user has already established.
    static func seedIfMissing(_ payload: NoviLibraryDragPayload, parentID: UUID?) {
        var values = load()
        let itemKey = key(for: payload)
        guard values[itemKey] == nil else { return }
        let order = (values.values.filter { $0.parentID == parentID }.map(\.order).max() ?? -1) + 1
        values[itemKey] = Placement(key: itemKey, parentID: parentID, order: order)
        save(values)
    }

    static func reorder(_ payload: NoviLibraryDragPayload, before target: NoviLibraryDragPayload, parentID: UUID?) {
        var values = load()
        let movingKey = key(for: payload)
        let targetKey = key(for: target)

        if values[movingKey] == nil {
            values[movingKey] = Placement(key: movingKey, parentID: parentID, order: 10_000)
        }
        if values[targetKey] == nil {
            values[targetKey] = Placement(key: targetKey, parentID: parentID, order: 10_001)
        }

        var siblings = values.values
            .filter { $0.parentID == parentID && $0.key != movingKey }
            .sorted { $0.order < $1.order }
        let targetIndex = siblings.firstIndex { $0.key == targetKey } ?? siblings.count
        let moving = Placement(key: movingKey, parentID: parentID, order: 0)
        siblings.insert(moving, at: min(targetIndex, siblings.count))

        for (index, placement) in siblings.enumerated() {
            var updated = placement
            updated.order = Double(index)
            updated.parentID = parentID
            values[updated.key] = updated
        }
        save(values)
    }

    static func order(for payload: NoviLibraryDragPayload, parentID: UUID?, fallback: Double) -> Double {
        let values = load()
        guard let placement = values[key(for: payload)], placement.parentID == parentID else {
            return fallback
        }
        return placement.order
    }

    static func sortedNotebooks(_ values: [NoviNotebook], parentID: UUID?) -> [NoviNotebook] {
        values.sorted { lhs, rhs in
            let l = order(
                for: NoviLibraryDragPayload(kind: .notebook, id: lhs.id),
                parentID: parentID,
                fallback: -lhs.createdAt.timeIntervalSince1970
            )
            let r = order(
                for: NoviLibraryDragPayload(kind: .notebook, id: rhs.id),
                parentID: parentID,
                fallback: -rhs.createdAt.timeIntervalSince1970
            )
            if abs(l - r) < 0.0001 { return lhs.createdAt > rhs.createdAt }
            return l < r
        }
    }

    static func sortedFolders(_ values: [NoviFileContainer], parentID: UUID?) -> [NoviFileContainer] {
        values.sorted { lhs, rhs in
            let l = order(
                for: NoviLibraryDragPayload(kind: .folder, id: lhs.id),
                parentID: parentID,
                fallback: -lhs.createdAt.timeIntervalSince1970
            )
            let r = order(
                for: NoviLibraryDragPayload(kind: .folder, id: rhs.id),
                parentID: parentID,
                fallback: -rhs.createdAt.timeIntervalSince1970
            )
            if abs(l - r) < 0.0001 { return lhs.createdAt > rhs.createdAt }
            return l < r
        }
    }

    static func sortedLessons(_ values: [SavedLesson], parentID: UUID?) -> [SavedLesson] {
        values.sorted { lhs, rhs in
            let l = order(
                for: NoviLibraryDragPayload(kind: .lesson, id: lhs.id),
                parentID: parentID,
                fallback: -lhs.createdAt.timeIntervalSince1970
            )
            let r = order(
                for: NoviLibraryDragPayload(kind: .lesson, id: rhs.id),
                parentID: parentID,
                fallback: -rhs.createdAt.timeIntervalSince1970
            )
            if abs(l - r) < 0.0001 { return lhs.createdAt > rhs.createdAt }
            return l < r
        }
    }
}

@MainActor
enum NoviLibraryMover {
    @discardableResult
    static func move(_ payload: NoviLibraryDragPayload, to folderID: UUID?, store: NoviStore) -> Bool {
        switch payload.kind {
        case .notebook:
            guard store.notebook(payload.id) != nil else { return false }
            store.moveNotebook(payload.id, to: folderID)
        case .lesson:
            guard SavedLessonLibrary.load().contains(where: { $0.id == payload.id }) else { return false }
            SavedLessonLibrary.move(payload.id, to: folderID)
        case .folder:
            guard store.file(payload.id) != nil else { return false }
            let oldParent = store.file(payload.id)?.parentFolderID
            store.moveFolder(payload.id, to: folderID)
            // moveFolder intentionally refuses cycles. Verify the destination actually changed.
            if store.file(payload.id)?.parentFolderID != folderID && oldParent != folderID {
                return false
            }
        }
        NoviLibraryPlacementStore.record(payload, parentID: folderID)
        return true
    }

    @discardableResult
    static func move(_ payload: NoviLibraryDragPayload, before target: NoviLibraryDragPayload, parentID: UUID?, store: NoviStore) -> Bool {
        guard payload != target else { return false }
        guard move(payload, to: parentID, store: store) else { return false }
        NoviLibraryPlacementStore.reorder(payload, before: target, parentID: parentID)
        return true
    }
}

// MARK: - Cached no-cover previews

@MainActor
final class NoviNotebookThumbnailCache {
    static let shared = NoviNotebookThumbnailCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 24
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    func thumbnail(for book: NoviNotebook, cacheKey: String? = nil) -> UIImage? {
        guard let page = book.pages.first else { return nil }
        guard let stableKey = cacheKey ?? NoviContentCoverRenderer.key(for: book) else { return nil }
        if let persistent = NoviCoverPreviewCache.shared.image(for: stableKey) { return persistent }
        let key = stableKey as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let image = render(book: book, page: page)
        if let image {
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height }
                ?? Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            cache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    private func render(book: NoviNotebook, page: NoviPage) -> UIImage? {
        let maxLongEdge: CGFloat = 800
        if book.id == NoviBuiltInLibraryNotebook.id,
           let image = NoviBuiltInLibraryNotebook.coverThumbnail(longEdge: maxLongEdge) {
            return image
        }
        if book.effectiveKind == .whiteboard {
            return NoviContentCoverRenderer.renderWhiteboard(book, page: page, maxLongEdge: maxLongEdge)
        }
        let logicalSize = page.effectiveCanvasSize(fallback: book.canvasSize)
        guard logicalSize.width > 1, logicalSize.height > 1 else { return nil }

        // Library previews must show the WHOLE page. Cropping to the written region made
        // a no-cover notebook look like a random strip instead of a recognisable sheet.
        // Render the full logical page at a high-enough resolution, preserving its aspect.
        let pageRect = CGRect(origin: .zero, size: logicalSize)
        let aspect = logicalSize.width / logicalSize.height
        let target: CGSize
        if logicalSize.height >= logicalSize.width {
            target = CGSize(width: maxLongEdge * aspect, height: maxLongEdge)
        } else {
            target = CGSize(width: maxLongEdge, height: maxLongEdge / aspect)
        }

        let scale = min(
            target.width / logicalSize.width,
            target.height / logicalSize.height
        )
        let tx = (target.width - logicalSize.width * scale) / 2
        let ty = (target.height - logicalSize.height * scale) / 2

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true

        return UIGraphicsImageRenderer(size: target, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: target))

            ctx.cgContext.saveGState()
            ctx.cgContext.translateBy(x: tx, y: ty)
            ctx.cgContext.scaleBy(x: scale, y: scale)

            NoviContentCoverRenderer.drawCoverPaper(page.template, size: logicalSize, in: ctx.cgContext)

            if let noteData = page.aiNoteImageData,
               let noteImage = UIImage(data: noteData) {
                noteImage.draw(in: fittedRect(for: noteImage.size, inside: pageRect))
            } else {
                let hasInk = (try? PKDrawing(data: page.drawingData).strokes.isEmpty) == false
                let pageText = [page.aiNote?.plainText, hasInk ? nil : page.notes]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
                if !pageText.isEmpty {
                    let inset = max(42, min(logicalSize.width, logicalSize.height) * 0.075)
                    let textBounds = pageRect.insetBy(dx: inset, dy: inset)
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.lineSpacing = max(2, logicalSize.width * 0.006)
                    let titleFont = UIFont.systemFont(ofSize: max(20, logicalSize.width * 0.032), weight: .semibold)
                    let bodyFont = UIFont.systemFont(ofSize: max(15, logicalSize.width * 0.022), weight: .regular)
                    let attributed = NSMutableAttributedString(string: pageText, attributes: [
                        .font: bodyFont,
                        .foregroundColor: UIColor(red: 0.13, green: 0.15, blue: 0.18, alpha: 1),
                        .paragraphStyle: paragraph
                    ])
                    if let lineRange = pageText.range(of: "\n") {
                        let headingRange = NSRange(pageText.startIndex..<lineRange.lowerBound, in: pageText)
                        attributed.addAttribute(.font, value: titleFont, range: headingRange)
                    } else {
                        attributed.addAttribute(.font, value: titleFont, range: NSRange(location: 0, length: min(pageText.count, 100)))
                    }
                    attributed.draw(in: textBounds)
                }
            }

            for visual in page.pageVisuals ?? [] {
                guard let image = NoviPageVisualImageRenderer.displayedImage(UIImage(data: visual.imageData), crop: visual.crop) else { continue }
                let rect = visual.frame
                ctx.cgContext.saveGState()
                ctx.cgContext.translateBy(x: rect.midX, y: rect.midY)
                ctx.cgContext.rotate(by: CGFloat((visual.rotationDegrees ?? 0) * .pi / 180))
                let visualRect = CGRect(
                    x: -rect.width / 2,
                    y: -rect.height / 2,
                    width: rect.width,
                    height: rect.height
                )
                image.draw(in: fittedRect(for: image.size, inside: visualRect))
                ctx.cgContext.restoreGState()
            }

            if let drawing = try? PKDrawing(data: page.drawingData), !drawing.strokes.isEmpty {
                let inkImage = drawing.image(from: pageRect, scale: scale)
                inkImage.draw(in: pageRect)
            }

            NoviContentCoverRenderer.drawNoviInk(page.noviInkData, in: ctx.cgContext)

            ctx.cgContext.restoreGState()
        }
    }

    private func fittedRect(for imageSize: CGSize, inside bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }
}

// MARK: - Remote resource hardening

enum NoviRemoteResourceSafety {
    static let maximumPresentationBytes = 45_000_000
    static let maximumImageBytes = 30_000_000

    static func isSafePublicHTTPSURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else { return false }

        if host == "localhost" || host.hasSuffix(".local") || host == "0.0.0.0" || host == "::1" {
            return false
        }
        if isPrivateIPv4(host) { return false }
        return true
    }

    private static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 || parts[0] == 127 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        if parts[0] == 169 && parts[1] == 254 { return true }
        return false
    }
}

// MARK: - Stage 2 quality/performance contracts

struct NoviPerformanceBudget {
    static let selectionResponseMilliseconds = 80
    static let dragFrameBudgetMilliseconds = 16.7
    static let firstCachedVisualMilliseconds = 120
    static let visualSearchInitialFeedbackMilliseconds = 350
}

struct NoviVisualBenchmarkCase: Codable, Hashable, Identifiable {
    var id: String { topic + "|" + expectedRepresentation.rawValue }
    var topic: String
    var expectedDomain: NoviVisualDomain
    var expectedRepresentation: NoviVisualRepresentation
    var requiredTerms: [String]
    var forbiddenTopicNarrowing: [String]
}

enum NoviVisualBenchmarkCatalog {
    static let core: [NoviVisualBenchmarkCase] = [
        .init(topic: "whole cell", expectedDomain: .biology, expectedRepresentation: .labelledStructure, requiredTerms: ["nucleus", "membrane", "cytoplasm"], forbiddenTopicNarrowing: ["cell membrane"]),
        .init(topic: "cell membrane", expectedDomain: .biology, expectedRepresentation: .crossSection, requiredTerms: ["membrane"], forbiddenTopicNarrowing: ["whole cell"]),
        .init(topic: "neural network architecture", expectedDomain: .machineLearning, expectedRepresentation: .network, requiredTerms: ["input", "hidden", "output"], forbiddenTopicNarrowing: ["machine learning overview"]),
        .init(topic: "gradient descent", expectedDomain: .machineLearning, expectedRepresentation: .graph, requiredTerms: ["gradient", "loss"], forbiddenTopicNarrowing: ["neural network"]),
        .init(topic: "supply and demand", expectedDomain: .economics, expectedRepresentation: .graph, requiredTerms: ["supply", "demand"], forbiddenTopicNarrowing: ["supply only"]),
        .init(topic: "French Revolution timeline", expectedDomain: .history, expectedRepresentation: .timeline, requiredTerms: ["revolution"], forbiddenTopicNarrowing: ["Napoleon only"])
    ]
}

struct NoviVisualValidationIssue: Hashable {
    enum Kind: String {
        case topicDrift
        case missingRequiredContent
        case emptyVisual
        case unreadableDensity
    }
    var kind: Kind
    var message: String
}

enum NoviVisualQualityGate {
    static func validate(topic: String, metadata: NoviSmartVisualMetadata?, imageData: Data) -> [NoviVisualValidationIssue] {
        var issues: [NoviVisualValidationIssue] = []
        let clean = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if imageData.isEmpty {
            issues.append(.init(kind: .emptyVisual, message: "Rendered visual has no image data."))
        }
        if let metadata {
            let locked = metadata.topicLock.requestedTopic.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && !locked.isEmpty && clean.caseInsensitiveCompare(locked) != .orderedSame {
                issues.append(.init(kind: .topicDrift, message: "Requested topic changed from \(clean) to \(locked)."))
            }
            if metadata.semanticNodes.isEmpty {
                issues.append(.init(kind: .missingRequiredContent, message: "Smart Visual contains no semantic nodes."))
            }
            if metadata.semanticNodes.count > 18 {
                issues.append(.init(kind: .unreadableDensity, message: "Too many first-level labels for a single visual."))
            }
        }
        return issues
    }
}

/// Lightweight local instrumentation used to measure whether Novi's own search is good enough
/// that users do not need to immediately leave for a browser search.
final class NoviVisualSearchMetrics {
    static let shared = NoviVisualSearchMetrics()
    private let queue = DispatchQueue(label: "novi.visual-search.metrics")
    private var searches = 0
    private var inserted = 0
    private var repeatedSearches = 0
    private var lastTopic: String?

    private init() {}

    func recordSearch(topic: String) {
        queue.async {
            self.searches += 1
            if self.lastTopic?.caseInsensitiveCompare(topic) == .orderedSame {
                self.repeatedSearches += 1
            }
            self.lastTopic = topic
        }
    }

    func recordInsert() {
        queue.async { self.inserted += 1 }
    }
}

// MARK: - Library move UI

struct NoviMoveLibraryItemSheet: View {
    @EnvironmentObject private var store: NoviStore
    @Environment(\.dismiss) private var dismiss

    let payload: NoviLibraryDragPayload
    let currentParentID: UUID?
    var onMoved: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            List {
                Section("Move to") {
                    destinationRow(name: "Home", symbol: "books.vertical", folderID: nil, depth: 0)

                    ForEach(validFolders, id: \.folder.id) { entry in
                        destinationRow(
                            name: entry.folder.name,
                            symbol: "folder.fill",
                            folderID: entry.folder.id,
                            depth: entry.depth
                        )
                    }
                }
            }
            .navigationTitle("Move")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var validFolders: [(folder: NoviFileContainer, depth: Int)] {
        store.flattenedFolders().filter { entry in
            guard payload.kind == .folder else { return true }
            if entry.folder.id == payload.id { return false }
            // Do not offer descendants as destinations for a folder.
            var cursor: UUID? = entry.folder.id
            while let id = cursor {
                if id == payload.id { return false }
                cursor = store.file(id)?.parentFolderID
            }
            return true
        }
    }

    @ViewBuilder
    private func destinationRow(name: String, symbol: String, folderID: UUID?, depth: Int) -> some View {
        Button {
            if NoviLibraryMover.move(payload, to: folderID, store: store) {
                onMoved?()
                dismiss()
            }
        } label: {
            HStack(spacing: 10) {
                Color.clear.frame(width: CGFloat(depth) * 14, height: 1)
                Image(systemName: symbol)
                    .foregroundStyle(Color.accentColor)
                Text(name)
                Spacer()
                if folderID == currentParentID {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(folderID == currentParentID)
    }
}

struct NoviLibraryRootDropTarget: View {
    @EnvironmentObject private var store: NoviStore
    @State private var targeted = false

    var body: some View {
        Label("Home", systemImage: "chevron.left")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(targeted ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                targeted ? Color.accentColor.opacity(0.12) : Color(uiColor: .secondarySystemBackground),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(targeted ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.10))
            )
            .dropDestination(for: NoviLibraryDragPayload.self) { items, _ in
                var moved = false
                for item in items {
                    moved = NoviLibraryMover.move(item, to: nil, store: store) || moved
                }
                return moved
            } isTargeted: { targeted = $0 }
            .accessibilityHint("Drop a library item here to move it out of this folder")
    }
}

// MARK: - Visual image inspection + level-of-detail cache

struct NoviVisualInspection: Sendable {
    var recognizedText: [String]
    var textCoverageIsPlausible: Bool
}

enum NoviVisualImageInspector {
    /// A lightweight quality check for rendered Smart Visuals. It is intentionally separate
    /// from generation so a failed Vision request never blocks the notebook itself.
    static func inspect(imageData: Data, expectedLabels: [String]) async -> NoviVisualInspection {
        guard let image = UIImage(data: imageData)?.cgImage else {
            return NoviVisualInspection(recognizedText: [], textCoverageIsPlausible: false)
        }

        return await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { request, _ in
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                let strings = observations.compactMap { $0.topCandidates(1).first?.string }
                let haystack = strings.joined(separator: " ").lowercased()
                let meaningful = expectedLabels
                    .map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { $0.count >= 3 }
                let matches = meaningful.filter { label in
                    let key = label.split(separator: " ").first.map(String.init) ?? label
                    return haystack.contains(key)
                }.count
                let required = meaningful.isEmpty ? 0 : max(1, min(3, Int(ceil(Double(meaningful.count) * 0.25))))
                continuation.resume(
                    returning: NoviVisualInspection(
                        recognizedText: strings,
                        textCoverageIsPlausible: meaningful.isEmpty || matches >= required
                    )
                )
            }
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            DispatchQueue.global(qos: .utility).async {
                do { try handler.perform([request]) }
                catch {
                    continuation.resume(returning: NoviVisualInspection(recognizedText: [], textCoverageIsPlausible: true))
                }
            }
        }
    }
}

@MainActor
final class NoviImageLODCache {
    static let shared = NoviImageLODCache()
    private let lowDetail = NSCache<NSString, UIImage>()

    private init() {
        lowDetail.countLimit = 100
        lowDetail.totalCostLimit = 36 * 1024 * 1024
    }

    func image(data: Data, lowDetail useLowDetail: Bool) -> UIImage? {
        guard useLowDetail else { return UIImage(data: data) }
        let key = "\(data.count)-\(data.hashValue)" as NSString
        if let cached = lowDetail.object(forKey: key) { return cached }
        guard let source = UIImage(data: data) else { return nil }
        let maxDimension: CGFloat = 900
        let longest = max(source.size.width, source.size.height)
        guard longest > maxDimension else { return source }
        let scale = maxDimension / longest
        let target = CGSize(width: source.size.width * scale, height: source.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            source.draw(in: CGRect(origin: .zero, size: target))
        }
        lowDetail.setObject(rendered, forKey: key, cost: Int(target.width * target.height * 4))
        return rendered
    }
}

// MARK: - Model-level acceptance checks

enum NoviStage2AcceptanceChecks {
    static func run() -> [String] {
        var failures: [String] = []
        for test in NoviVisualBenchmarkCatalog.core {
            let domain = NoviVisualHeuristics.domain(for: test.topic)
            let representation = NoviVisualHeuristics.representation(for: test.topic, domain: domain)
            if domain != test.expectedDomain {
                failures.append("Domain mismatch for \(test.topic): \(domain.rawValue)")
            }
            if representation != test.expectedRepresentation {
                failures.append("Representation mismatch for \(test.topic): \(representation.rawValue)")
            }
        }
        let unsafe = [
            URL(string: "http://example.com/a.png")!,
            URL(string: "https://localhost/a.png")!,
            URL(string: "https://127.0.0.1/a.png")!,
            URL(string: "https://192.168.1.4/a.png")!
        ]
        if unsafe.contains(where: NoviRemoteResourceSafety.isSafePublicHTTPSURL) {
            failures.append("Remote-resource safety accepted an unsafe URL")
        }
        return failures
    }
}

@MainActor
enum NoviPastedTextRenderer {
    static func imageData(
        for text: String,
        maxWidth: CGFloat = 620
    ) -> (data: Data, size: CGSize)? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }

        let font = UIFont.systemFont(ofSize: 30, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        paragraph.lineBreakMode = .byWordWrapping

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.label,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: clean, attributes: attributes)
        let horizontalPadding: CGFloat = 24
        let verticalPadding: CGFloat = 18
        let measureWidth = max(220, maxWidth - horizontalPadding * 2)
        let measured = attributed.boundingRect(
            with: CGSize(width: measureWidth, height: 2_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let size = CGSize(
            width: min(maxWidth, max(220, ceil(measured.width) + horizontalPadding * 2)),
            height: max(70, ceil(measured.height) + verticalPadding * 2)
        )

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.clear.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            attributed.draw(
                with: CGRect(
                    x: horizontalPadding,
                    y: verticalPadding,
                    width: size.width - horizontalPadding * 2,
                    height: size.height - verticalPadding * 2
                ),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
        }

        guard let data = image.pngData() else { return nil }
        return (data, size)
    }
}
