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

enum NoviCoverStyle: String, CaseIterable, Identifiable {
    case none = "No Cover"
    case transparent = "Transparent"
    case auto = "Automatic"
    case ocean = "Ocean"
    case violet = "Violet"
    case mint = "Mint"
    case sunset = "Sunset"
    case rose = "Rose"
    case graphite = "Graphite"
    case paper = "Paper"

    var id: String { rawValue }

    var colors: [Color] {
        switch self {
        case .none, .transparent: return [Color.clear, Color.clear]
        case .auto: return [Color.blue.opacity(0.82), Color.cyan.opacity(0.58)]
        case .ocean: return [Color.indigo.opacity(0.88), Color.blue.opacity(0.62)]
        case .violet: return [Color.purple.opacity(0.84), Color.indigo.opacity(0.58)]
        case .mint: return [Color.green.opacity(0.72), Color.teal.opacity(0.62)]
        case .sunset: return [Color.orange.opacity(0.86), Color.pink.opacity(0.60)]
        case .rose: return [Color.pink.opacity(0.80), Color.purple.opacity(0.54)]
        case .graphite: return [Color.black.opacity(0.78), Color.gray.opacity(0.62)]
        case .paper: return [Color(red: 1.0, green: 0.99, blue: 0.94), Color(red: 0.91, green: 0.93, blue: 0.95)]
        }
    }
}

enum NoviLibraryCoverKind {
    case folder
    case notebook
    case whiteboard
    case lesson
    case document

    var label: String {
        switch self {
        case .folder: return "FOLDER"
        case .notebook: return "NOTEBOOK"
        case .whiteboard: return "WHITEBOARD"
        case .lesson: return "LESSON"
        case .document: return "DOCUMENT"
        }
    }

    var defaultSymbol: String {
        switch self {
        case .folder: return "folder.fill"
        case .notebook: return "book.closed.fill"
        case .whiteboard: return "rectangle.and.pencil.and.ellipsis"
        case .lesson: return "rectangle.stack.fill"
        case .document: return "doc.text.fill"
        }
    }
}

enum NoviCoverDesign {
    static func automaticStyle(for title: String, kind: NoviLibraryCoverKind) -> NoviCoverStyle {
        let lower = title.lowercased()
        if lower.contains("bio") || lower.contains("cell") || lower.contains("med") || lower.contains("health") { return .mint }
        if lower.contains("physics") || lower.contains("math") || lower.contains("calculus") || lower.contains("engineering") { return .ocean }
        if lower.contains("law") || lower.contains("politic") || lower.contains("history") || lower.contains("literature") { return .violet }
        if lower.contains("chem") || lower.contains("art") || lower.contains("design") { return .sunset }
        if lower.contains("computer") || lower.contains("code") || lower.contains("ai") || lower.contains("machine") { return .graphite }
        return kind == .folder ? .violet : .auto
    }

    static func symbol(for title: String, kind: NoviLibraryCoverKind) -> String {
        let lower = title.lowercased()
        if lower.contains("cell") || lower.contains("bio") { return "microbe.fill" }
        if lower.contains("chem") { return "flask.fill" }
        if lower.contains("physics") { return "atom" }
        if lower.contains("math") || lower.contains("calculus") { return "function" }
        if lower.contains("computer") || lower.contains("code") { return "chevron.left.forwardslash.chevron.right" }
        if lower.contains("ai") || lower.contains("machine") { return "brain.head.profile.fill" }
        if lower.contains("law") { return "building.columns.fill" }
        if lower.contains("history") { return "clock.arrow.circlepath" }
        return kind.defaultSymbol
    }
}

struct NoviLibraryCover: View {
    let title: String
    let kind: NoviLibraryCoverKind
    let styleRaw: String?
    let imageBase64: String?
    var previewImage: UIImage? = nil
    var previewKey: String? = nil
    var previewLoader: (@MainActor () async -> UIImage?)? = nil
    var contentPreview: Bool = false
    var contentLabel: String? = nil
    @State private var resolvedCustomImage: UIImage?
    @State private var generatedPreview: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        title: String,
        kind: NoviLibraryCoverKind,
        styleRaw: String?,
        imageBase64: String?,
        previewImage: UIImage? = nil,
        previewKey: String? = nil,
        previewLoader: (@MainActor () async -> UIImage?)? = nil,
        contentPreview: Bool = false,
        contentLabel: String? = nil
    ) {
        self.title = title
        self.kind = kind
        self.styleRaw = styleRaw
        self.imageBase64 = imageBase64
        self.previewImage = previewImage
        self.previewKey = previewKey
        self.previewLoader = previewLoader
        self.contentPreview = contentPreview
        self.contentLabel = contentLabel
        _resolvedCustomImage = State(initialValue: nil)
        _generatedPreview = State(initialValue: previewKey.flatMap { NoviCoverPreviewCache.shared.image(for: $0) })
    }

    private var image: UIImage? {
        imageBase64?.isEmpty == false ? resolvedCustomImage : nil
    }
    private var activePreview: UIImage? { generatedPreview ?? previewImage }
    private var shouldUseGeneratedPreview: Bool {
        styleRaw == nil || styleRaw == NoviCoverStyle.auto.rawValue || styleRaw == NoviCoverStyle.none.rawValue || styleRaw == NoviCoverStyle.transparent.rawValue
    }

    private var style: NoviCoverStyle {
        if let styleRaw,
           let explicit = NoviCoverStyle(rawValue: styleRaw),
           explicit != .auto {
            return explicit
        }
        return NoviCoverDesign.automaticStyle(for: title, kind: kind)
    }

    private var lightPaper: Bool { image == nil && style == .paper }
    private var coverForeground: Color { lightPaper ? Color.black.opacity(0.78) : .white }
    private var noCover: Bool { image == nil && style == .none }

    var body: some View {
        Group {
            if let image {
                fittedContent(image, glass: false)
            } else if kind == .folder {
                if let activePreview { folderCover(activePreview) }
                else { folderCover(UIImage()) }
            } else if style == .transparent {
                if let activePreview { transparentCover(activePreview) }
                else { transparentFallback }
            } else if contentPreview, shouldUseGeneratedPreview {
                if let activePreview { contentCover(activePreview) }
                else { contentFallback }
            } else if noCover {
                pagePreview
            } else {
                designedCover
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 180)
        .background {
            if kind != .folder && image == nil && activePreview == nil && style != .transparent && style != .none {
                NoviCoverFrameBackground()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .task(id: imageBase64) {
            let decoded = await NoviCoverImageProcessor.previewImage(fromBase64: imageBase64)
            guard !Task.isCancelled else { return }
            resolvedCustomImage = decoded
        }
        .task(id: "\(previewKey ?? "")|\(shouldUseGeneratedPreview)|\(imageBase64?.isEmpty == false)") {
            guard kind != .folder, imageBase64?.isEmpty != false,
                  shouldUseGeneratedPreview,
                  let previewKey,
                  let previewLoader else {
                generatedPreview = nil
                return
            }
            generatedPreview = nil
            if let cached = NoviCoverPreviewCache.shared.image(for: previewKey) {
                generatedPreview = cached
                return
            }
            let loaded = await previewLoader()
            guard !Task.isCancelled, previewKey == self.previewKey else { return }
            generatedPreview = loaded
        }
    }

    private var contentFallback: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: style.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(.white.opacity(0.12))
                .frame(width: 180, height: 180)
                .offset(x: 150, y: -54)
            VStack(alignment: .leading, spacing: 10) {
                Text(contentLabel ?? kind.label)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.18), in: Capsule())
                Text(title.isEmpty ? "Untitled" : title)
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .lineLimit(2)
                    .foregroundStyle(.white)
                Image(systemName: contentLabel == "VIDEO" ? "play.rectangle.fill" : NoviCoverDesign.symbol(for: title, kind: kind))
                    .font(.system(size: 28, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white.opacity(0.88))
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.17), lineWidth: 1))
    }

    private var emptyFolderCover: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.system(size: 92, weight: .ultraLight))
                .foregroundStyle(LinearGradient(colors: [Color(red: 0.65, green: 0.79, blue: 0.87).opacity(0.65), Color.blue.opacity(0.24)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
            Text("Empty folder")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var transparentFallback: some View {
        VStack(spacing: 12) {
            Image(systemName: kind.defaultSymbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.white.opacity(0.65))
            Text(title.isEmpty ? "Preview unavailable" : title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func transparentCover(_ image: UIImage) -> some View {
        fittedContent(image, glass: true)
    }

    private func contentCover(_ image: UIImage) -> some View {
        fittedContent(image, glass: false)
    }

    /// Size the actual sheet first. Material belongs to its edges, never to a
    /// larger portrait container and never across the text or paper rules.
    private func fittedContent(_ image: UIImage, glass: Bool) -> some View {
        GeometryReader { geometry in
            let aspect = image.size.width / max(1, image.size.height)
            let width = min(max(1, geometry.size.width - 24), max(1, geometry.size.height - 24) * aspect)
            let height = width / max(0.01, aspect)
            Image(uiImage: image)
                .resizable()
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(glass
                            ? LinearGradient(colors: [.white.opacity(0.24), .blue.opacity(0.04), .white.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            : LinearGradient(colors: [.primary.opacity(0.12), .primary.opacity(0.12)], startPoint: .top, endPoint: .bottom), lineWidth: glass ? 1.5 : 0.7)
                }
                .padding(12)
                .background { NoviCoverFrameBackground() }
                .shadow(color: .black.opacity(0.12), radius: 5, y: 3)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
        }
    }

    private func folderCover(_ image: UIImage) -> some View {
        Image(uiImage: NoviFolderArtwork.image)
            .resizable().scaledToFit()
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    /// No Cover means: show the entire first page as a real page preview.
    /// Keep its natural portrait/landscape aspect and never crop handwriting or visuals.
    private var pagePreview: some View {
        Group {
            if let activePreview { fittedContent(activePreview, glass: true) }
            else { transparentFallback }
        }
    }

    private var designedCover: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: style.colors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Circle()
                    .fill(.white.opacity(0.10))
                    .frame(width: 140, height: 140)
                    .offset(x: 105, y: -62)

                Image(systemName: NoviCoverDesign.symbol(for: title, kind: kind))
                    .font(.system(size: 42, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(lightPaper ? Color.blue.opacity(0.80) : Color.white.opacity(0.94))
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }

            // Cover art is intentionally text-free. The Library card below owns the
            // single authoritative title/metadata layout, so long names can never
            // collide with labels baked into arbitrary photographs.
            LinearGradient(
                colors: [.clear, lightPaper ? .black.opacity(0.025) : .black.opacity(0.14)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        )
    }

}

enum NoviCoverImageProcessor {
    static func base64JPEG(from data: Data) async -> String? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { return nil }
            let properties = [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
            CGImageDestinationAddImage(destination, thumbnail, properties)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return (output as Data).base64EncodedString()
        }.value
    }

    static func previewImage(fromBase64 base64: String?) async -> UIImage? {
        guard let base64, !base64.isEmpty else { return nil }
        let thumbnailData = await Task.detached(priority: .utility) { () -> Data? in
            guard let data = Data(base64Encoded: base64),
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { return nil }
            CGImageDestinationAddImage(destination, thumbnail, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
        }.value
        guard let thumbnailData else { return nil }
        return UIImage(data: thumbnailData)
    }
}

struct NoviCoverFrameBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.157, green: 0.169, blue: 0.188), Color(red: 0.098, green: 0.106, blue: 0.125)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 0.75)
            }
    }
}

struct NoviCoverPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let kind: NoviLibraryCoverKind
    let initialStyle: String?
    let initialImageBase64: String?
    var previewLoader: (@MainActor () async -> UIImage?)?
    let save: (String?, String?) -> Void
    @State private var style: NoviCoverStyle
    @State private var draftImage: String?
    @State private var sourcePreview: UIImage?

    init(title: String, kind: NoviLibraryCoverKind, initialStyle: String?, initialImageBase64: String?,
         previewLoader: (@MainActor () async -> UIImage?)? = nil,
         save: @escaping (String?, String?) -> Void) {
        self.title = title
        self.kind = kind
        self.initialStyle = initialStyle
        self.initialImageBase64 = initialImageBase64
        self.previewLoader = previewLoader
        self.save = save
        let existing = NoviCoverStyle(rawValue: initialStyle ?? "") ?? .auto
        _style = State(initialValue: existing == .none ? .transparent : existing)
        _draftImage = State(initialValue: initialImageBase64)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    NoviLibraryCover(title: title, kind: kind, styleRaw: style.rawValue,
                                     imageBase64: draftImage, previewImage: sourcePreview, contentPreview: true)
                        .frame(maxWidth: 420)
                        .frame(maxWidth: .infinity)
                    if draftImage != nil {
                        Button("Use content preview", systemImage: "doc.richtext") {
                            draftImage = nil
                            style = .transparent
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Cover style").font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 10)], spacing: 10) {
                            ForEach(NoviCoverStyle.allCases.filter { $0 != .none }) { option in
                                Button {
                                    var transaction = Transaction(animation: nil)
                                    transaction.disablesAnimations = true
                                    withTransaction(transaction) {
                                        style = option
                                        draftImage = nil
                                    }
                                } label: {
                                    Text(option.rawValue)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1).minimumScaleFactor(0.76)
                                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                                        .background(style == option && draftImage == nil ? Color.accentColor.opacity(0.15) : Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 11))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(24)
            }
            .navigationTitle("Change Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(style == .auto ? nil : style.rawValue, draftImage)
                        dismiss()
                    }
                }
            }
        }
        .task {
            sourcePreview = await previewLoader?()

        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .presentationDetents([.large])
    }
}

struct LessonLibrarySection: View {
    @EnvironmentObject private var store: NoviStore
    let lessons: [SavedLesson]
    let open: (SavedLesson) -> Void
    let onLibraryChanged: () -> Void
    var compact = false
    @State private var coverTarget: SavedLesson?
    @State private var moveTarget: SavedLesson?
    @State private var renameTarget: SavedLesson?
    @State private var renameDraft = ""
    @State private var targetedLessonID: UUID?

    private var visibleLessons: [SavedLesson] {
        lessons
    }

    var body: some View {
        if !visibleLessons.isEmpty {
            Group {
                if compact, let lesson = visibleLessons.first {
                    lessonCard(lesson)
                } else {
                    sectionContents
                }
            }

            .sheet(item: $coverTarget) { lesson in
                NoviCoverPickerSheet(
                    title: lesson.title,
                    kind: .lesson,
                    initialStyle: lesson.coverStyle,
                    initialImageBase64: lesson.coverImageBase64,
                    previewLoader: { await NoviContentCoverRenderer.lessonPreview(lesson) }
                ) { style, image in
                    SavedLessonLibrary.updateCover(lesson.id, style: style, imageBase64: image)
                    onLibraryChanged()
                }
            }
            .sheet(item: $moveTarget) { lesson in
                NoviMoveLibraryItemSheet(
                    payload: NoviLibraryDragPayload(kind: .lesson, id: lesson.id),
                    currentParentID: lesson.folderID,
                    onMoved: onLibraryChanged
                )
                .environmentObject(store)
            }
            .alert("Rename Lesson", isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField("Lesson name", text: $renameDraft)
                Button("Cancel", role: .cancel) { renameTarget = nil }
                Button("Rename") {
                    if let lesson = renameTarget {
                        SavedLessonLibrary.rename(lesson.id, to: renameDraft)
                        onLibraryChanged()
                    }
                    renameTarget = nil
                }
            }
        }
    }

    private var sectionContents: some View {
        VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Lessons")
                        .font(.title2.bold())
                    Spacer()
                    Text("\(visibleLessons.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 18)], spacing: 18) {
                    ForEach(visibleLessons) { lesson in
                        lessonCard(lesson)
                    }
                }
            }
    }

    private func lessonCard(_ lesson: SavedLesson) -> some View {
        let payload = NoviLibraryDragPayload(kind: .lesson, id: lesson.id)
        let coverKey = NoviContentCoverRenderer.key(for: lesson)
        return VStack(alignment: .leading, spacing: 10) {
            Button { open(lesson) } label: {
                NoviLibraryCover(
                    title: lesson.title,
                    kind: .lesson,
                    styleRaw: lesson.coverStyle,
                    imageBase64: lesson.coverImageBase64,
                    previewKey: coverKey,
                    previewLoader: { await NoviContentCoverRenderer.lessonPreview(lesson, cacheKey: coverKey) },
                    contentPreview: true,
                    contentLabel: lesson.kind == .presentation ? "PRESENTATION" : (lesson.kind == .video ? "VIDEO" : "LESSON")
                )
            }
            .buttonStyle(.plain)

            HStack(alignment: .firstTextBaseline) {
                Button { open(lesson) } label: {
                    Text(lesson.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                Menu {
                    Button("Change Cover", systemImage: "rectangle.on.rectangle.angled") { coverTarget = lesson }
                    Button("Rename", systemImage: "pencil") {
                        renameDraft = lesson.title
                        renameTarget = lesson
                    }
                    Button("Move…", systemImage: "folder") { moveTarget = lesson }
                    Button("Open", systemImage: "arrow.up.right.square") { open(lesson) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .buttonStyle(.borderless)
            }

            Text("\(lesson.kind.rawValue) · \(lesson.createdAt.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)

            HStack {
                Button {
                    SavedLessonLibrary.toggleFavorite(lesson.id)
                    onLibraryChanged()
                } label: {
                    Image(systemName: lesson.favoriteValue ? "star.fill" : "star")
                        .foregroundStyle(Color.blue)
                }
                .buttonStyle(.borderless)

                NoviLessonExportButton(lesson: lesson)
                Spacer()
                Button(role: .destructive) {
                    SavedLessonLibrary.moveToTrash(lesson.id)
                    onLibraryChanged()
                } label: {
                    Image(systemName: "trash").foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Move lesson to Trash")
            }
            .font(.caption.weight(.semibold))
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(targetedLessonID == lesson.id ? Color.accentColor : Color.clear, lineWidth: targetedLessonID == lesson.id ? 2 : 1)
        }
        .scaleEffect(targetedLessonID == lesson.id ? 1.015 : 1)
        .animation(.easeOut(duration: 0.14), value: targetedLessonID)
        .draggable(payload)
        .dropDestination(for: NoviLibraryDragPayload.self) { items, _ in
            var moved = false
            for item in items {
                moved = NoviLibraryMover.move(item, before: payload, parentID: lesson.folderID, store: store) || moved
            }
            if moved { onLibraryChanged() }
            return moved
        } isTargeted: { targeted in
            targetedLessonID = targeted ? lesson.id : (targetedLessonID == lesson.id ? nil : targetedLessonID)
        }
    }
}

struct SavedLessonViewer: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: NoviStore

    @State private var workingLesson: SavedLesson
    @State private var isSaved: Bool
    @State private var showDestination = false
    @State private var showNotebookPicker = false
    @State private var confirmDelete = false
    @State private var showRename = false
    @State private var renameTitle = ""

    init(lesson: SavedLesson) {
        _workingLesson = State(initialValue: lesson)
        _isSaved = State(initialValue: SavedLessonLibrary.contains(lesson.id))
    }

    var body: some View {
        NavigationStack {
            Group {
                switch workingLesson.kind {
                case .completeLesson:
                    if let package = NoviGeneratedLessonCodec.decode(workingLesson.rawContent) {
                        NoviCompleteLessonView(
                            package: package,
                            title: workingLesson.title,
                            audience: workingLesson.audience
                        )
                    } else {
                        ScrollView {
                            Text(workingLesson.rawContent)
                                .padding(28)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                case .presentation:
                    if let url = ImportedPresentationStore.url(from: workingLesson.rawContent) {
                        ImportedPresentationViewer(url: url, title: workingLesson.title)
                    } else {
                        PresentationViewer(
                            slides: LessonContentParser.slides(from: workingLesson.rawContent),
                            title: workingLesson.title
                        )
                    }
                case .video:
                    VideoLessonFinderView(
                        topic: workingLesson.title,
                        audience: workingLesson.audience
                    )
                case .lectureScript:
                    ScrollView {
                        Text(workingLesson.rawContent)
                            .padding(28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle(workingLesson.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(workingLesson.title).font(.headline).lineLimit(1)
                        Text([workingLesson.audience, workingLesson.duration].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }

                ToolbarItemGroup(placement: .confirmationAction) {
                    if workingLesson.kind == .presentation || workingLesson.kind == .completeLesson {
                        Button("Rename", systemImage: "pencil") {
                            renameTitle = workingLesson.title
                            showRename = true
                        }
                    }
                    NoviLessonExportButton(lesson: workingLesson)
                    Button {
                        showNotebookPicker = true
                    } label: {
                        Label("Add to Notebook", systemImage: "book.closed")
                    }

                    Button {
                        showDestination = true
                    } label: {
                        Label(isSaved ? "Move" : "Save Lesson",
                              systemImage: isSaved ? "folder" : "square.and.arrow.down")
                    }

                    if isSaved {
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("Delete Lesson", systemImage: "trash")
                        }
                    }
                }
            }
            .alert("Rename presentation", isPresented: $showRename) {
                TextField("Name", text: $renameTitle)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let name = renameTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    workingLesson.title = name
                    SavedLessonLibrary.save(workingLesson)
                    isSaved = true
                }
                .disabled(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .sheet(isPresented: $showDestination) {
                LessonDestinationSheet(
                    folders: store.flattenedFolders(),
                    selectedFolderID: workingLesson.folderID,
                    title: isSaved ? "Move Lesson" : "Save Lesson"
                ) { folderID in
                    workingLesson.folderID = folderID
                    SavedLessonLibrary.save(workingLesson)
                    isSaved = true
                    showDestination = false
                }
            }
            .sheet(isPresented: $showNotebookPicker) {
                AddLessonToNotebookSheet(
                    lesson: workingLesson,
                    notebooks: store.notebooks
                ) { notebookID in
                    store.addLessonTextToNotebook(
                        bookID: notebookID,
                        title: workingLesson.title,
                        text: notebookText
                    )
                    showNotebookPicker = false
                }
            }
            .confirmationDialog(
                "Delete this lesson?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Move to Trash", role: .destructive) {
                    SavedLessonLibrary.moveToTrash(workingLesson.id)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The lesson will move to Trash, where it can be restored or permanently deleted.")
            }
        }
    }

    private var notebookText: String {
        switch workingLesson.kind {
        case .completeLesson:
            if let package = NoviGeneratedLessonCodec.decode(workingLesson.rawContent) {
                return """
                Complete lesson: \(workingLesson.title)

                \(package.summary)

                Teaching script:
                \(package.teachingScript)
                """
            }
            return workingLesson.rawContent
        case .presentation:
            if ImportedPresentationStore.isImported(workingLesson.rawContent) {
                return "Imported presentation: \(workingLesson.title)\nSaved in Novi as an interactive lesson with temporary presentation annotations."
            }
            let slides = LessonContentParser.slides(from: workingLesson.rawContent)
            return slides.enumerated().map { index, slide in
                let bullets = slide.bullets.map { "• \($0)" }.joined(separator: "\n")
                let notes = slide.notes.isEmpty ? "" : "\nSpeaker notes: \(slide.notes)"
                return "Slide \(index + 1): \(slide.title)\n\(bullets)\(notes)"
            }.joined(separator: "\n\n")
        case .video:
            return "Video lesson search topic: \(workingLesson.title)\nAudience: \(workingLesson.audience)\nUse Novi's Find Video Lesson tool to open the current YouTube searches."
        case .lectureScript:
            return workingLesson.rawContent
        }
    }
}

struct LessonDestinationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let folders: [(folder: NoviFileContainer, depth: Int)]
    let selectedFolderID: UUID?
    let title: String
    let choose: (UUID?) -> Void

    var body: some View {
        NavigationStack {
            List {
                Button {
                    choose(nil)
                } label: {
                    HStack {
                        Image(systemName: "rectangle.grid.2x2")
                            .foregroundStyle(.blue)
                        Text("Main Library")
                        Spacer()
                        if selectedFolderID == nil {
                            Image(systemName: "checkmark").foregroundStyle(.blue)
                        }
                    }
                }

                Section("Folders") {
                    ForEach(folders.indices, id: \.self) { index in
                        let item = folders[index]
                        Button {
                            choose(item.folder.id)
                        } label: {
                            HStack {
                                Color.clear.frame(width: CGFloat(item.depth) * 18)
                                Image(systemName: "folder.fill").foregroundStyle(.blue)
                                Text(item.folder.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if selectedFolderID == item.folder.id {
                                    Image(systemName: "checkmark").foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

struct AddLessonToNotebookSheet: View {
    @Environment(\.dismiss) private var dismiss
    let lesson: SavedLesson
    let notebooks: [NoviNotebook]
    let choose: (UUID) -> Void

    var body: some View {
        NavigationStack {
            List {
                if notebooks.isEmpty {
                    ContentUnavailableView(
                        "No notebooks yet",
                        systemImage: "book.closed",
                        description: Text("Create a notebook first, then you can add lesson material to it.")
                    )
                } else {
                    ForEach(notebooks.sorted { $0.createdAt > $1.createdAt }) { notebook in
                        Button {
                            choose(notebook.id)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "book.closed.fill")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading) {
                                    Text(notebook.name).foregroundStyle(.primary)
                                    Text("\(notebook.pages.count) pages")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add to Notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

struct ImportedPresentationViewer: View {
    let url: URL
    let title: String

    @State private var document: PDFDocument?
    @State private var pageIndex = 0
    @AppStorage("novi.presentation.laserTrail") private var laserTrail = true
    @State private var laserReset = UUID()
    @StateObject private var slideImages = NoviPresentationImageCache()
    @State private var laserPoint: CGPoint?
    @State private var showPresentationMode = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.opacity(0.94).ignoresSafeArea()

                if let document, document.pageCount > 0,
                   let page = document.page(at: min(max(pageIndex, 0), document.pageCount - 1)) {
                    let image = slideImages.image(page: page, index: pageIndex)

                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        NoviPresentationLaserOverlay(
                            resetID: laserReset,
                            trailEnabled: laserTrail
                        )
                    }
                    .contentShape(Rectangle())
                    .padding(.bottom, 64)

                    VStack {
                        Spacer()
                        HStack(spacing: 14) {
                            Button {
                                pageIndex = max(0, pageIndex - 1)
                                clearTemporaryMarks()
                            } label: {
                                Image(systemName: "chevron.left")
                                    .frame(width: 44, height: 44)
                            }
                            .disabled(pageIndex == 0)

                            Text("\(pageIndex + 1) / \(document.pageCount)")
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(minWidth: 72)

                            Button {
                                pageIndex = min(document.pageCount - 1, pageIndex + 1)
                                clearTemporaryMarks()
                            } label: {
                                Image(systemName: "chevron.right")
                                    .frame(width: 44, height: 44)
                            }
                            .disabled(pageIndex + 1 >= document.pageCount)

                            Divider()
                                .frame(height: 28)
                                .overlay(Color.white.opacity(0.22))

                            Toggle("Laser trail", isOn: $laserTrail)
                                .toggleStyle(.button)
                                .accessibilityHint("A short red trail that fades automatically")

                            Spacer()

                            Button {
                                clearTemporaryMarks()
                            } label: {
                                Label("Clear", systemImage: "eraser")
                            }
                            .buttonStyle(.bordered)

                            Button {
                                clearTemporaryMarks()
                                showPresentationMode = true
                            } label: {
                                Label("Present", systemImage: "play.rectangle.fill")
                                    .fontWeight(.semibold)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial)
                    }
                } else {
                    ContentUnavailableView(
                        "Presentation unavailable",
                        systemImage: "doc.richtext",
                        description: Text("Novi could not open this imported PDF.")
                    )
                    .foregroundStyle(.white)
                }
            }
        }
        .onAppear {
            document = PDFDocument(url: url)
        }
        .fullScreenCover(isPresented: $showPresentationMode) {
            ImportedPresentationMode(
                url: url,
                title: title,
                initialPageIndex: pageIndex
            ) { finalPage in
                pageIndex = finalPage
                clearTemporaryMarks()
                showPresentationMode = false
            }
        }
    }

    private func clearTemporaryMarks() {
        laserReset = UUID()
        laserPoint = nil
    }
}

private enum NoviFolderArtwork {
    static let image: UIImage = {
        guard let url = NoviBuiltInLibraryNotebook.resource("NoviFolderReference", extension: "png"),
              let image = UIImage(contentsOfFile: url.path) else {
            return UIImage(systemName: "folder.fill") ?? UIImage()
        }
        return image
    }()
}
