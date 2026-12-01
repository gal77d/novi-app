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

struct NotebookCard: View {
    @EnvironmentObject var store: NoviStore
    let book: NoviNotebook
    let open: () -> Void
    let export: () -> Void
    @State private var showCoverPicker = false
    @State private var showMoveSheet = false
    @State private var renaming = false
    @State private var renameDraft = ""
    @State private var dropTargeted = false

    private var payload: NoviLibraryDragPayload {
        NoviLibraryDragPayload(kind: .notebook, id: book.id)
    }

    var body: some View {
        let coverKey = (book.coverStyle == NoviCoverStyle.none.rawValue || book.coverStyle == NoviCoverStyle.transparent.rawValue || book.coverStyle == NoviCoverStyle.auto.rawValue || book.coverStyle == nil)
            ? NoviContentCoverRenderer.key(for: book)
            : nil
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                NoviLibraryCover(
                    title: book.name,
                    kind: book.effectiveKind == .whiteboard ? .whiteboard : .notebook,
                    styleRaw: book.coverStyle,
                    imageBase64: book.coverImageBase64,
                    previewKey: coverKey,
                    previewLoader: { await NoviContentCoverRenderer.notebookPreview(book, cacheKey: coverKey) },
                    contentPreview: book.coverStyle == nil
                )
            }
            .buttonStyle(.plain)

            HStack(alignment: .firstTextBaseline) {
                Button(action: open) {
                    Text(book.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                Menu {
                    Button("Change Cover", systemImage: "rectangle.on.rectangle.angled") { showCoverPicker = true }
                    Button("Rename", systemImage: "pencil") {
                        renameDraft = book.name
                        renaming = true
                    }
                    Button("Move…", systemImage: "folder") { showMoveSheet = true }
                    Button("Export", systemImage: "square.and.arrow.up") { export() }
                    Button(role: .destructive) { store.moveToTrash(book.id) } label: {
                        Label("Move to Trash", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .buttonStyle(.borderless)
            }

            Text(
                "\(book.effectiveKind.rawValue) · \(book.effectiveOrientation.rawValue) · " +
                "\(book.pages.count) page\(book.pages.count == 1 ? "" : "s") · " +
                "\(book.lectures.count) lecture\(book.lectures.count == 1 ? "" : "s")"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2, reservesSpace: true)

            HStack {
                Button { store.toggleFavorite(book.id) } label: {
                    Image(systemName: book.isFavorite ? "star.fill" : "star").foregroundStyle(Color.blue)
                }
                .buttonStyle(.borderless)
                Button(action: export) { Label("Export", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.borderless)
                Spacer()
                Button(role: .destructive) { store.moveToTrash(book.id) } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
            .font(.caption.weight(.semibold))
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(dropTargeted ? Color.accentColor : Color.clear, lineWidth: dropTargeted ? 2 : 1)
        }
        .scaleEffect(dropTargeted ? 1.015 : 1)
        .animation(.easeOut(duration: 0.14), value: dropTargeted)
        .draggable(payload)
        .dropDestination(for: NoviLibraryDragPayload.self) { items, _ in
            var moved = false
            for item in items {
                moved = NoviLibraryMover.move(item, before: payload, parentID: book.fileID, store: store) || moved
            }
            return moved
        } isTargeted: { dropTargeted = $0 }
        .sheet(isPresented: $showCoverPicker) {
            NoviCoverPickerSheet(
                title: book.name,
                kind: book.effectiveKind == .whiteboard ? .whiteboard : .notebook,
                initialStyle: book.coverStyle,
                initialImageBase64: book.coverImageBase64,
                    previewLoader: { await NoviContentCoverRenderer.notebookPreview(book) }
            ) { style, image in
                store.updateNotebookCover(book.id, style: style, imageBase64: image)
            }
        }
        .sheet(isPresented: $showMoveSheet) {
            NoviMoveLibraryItemSheet(payload: payload, currentParentID: book.fileID)
                .environmentObject(store)
        }
        .alert("Rename Notebook", isPresented: $renaming) {
            TextField("Notebook name", text: $renameDraft)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let clean = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { store.rename(book.id, to: clean) }
            }
        }
    }
}

struct FolderCard: View {
    @EnvironmentObject var store: NoviStore
    let folder: NoviFileContainer
    let count: Int
    let open: () -> Void
    let export: () -> Void
    @State private var showCoverPicker = false
    @State private var showMoveSheet = false
    @State private var renaming = false
    @State private var renameDraft = ""
    @State private var dropTargeted = false

    private var payload: NoviLibraryDragPayload {
        NoviLibraryDragPayload(kind: .folder, id: folder.id)
    }

    var body: some View {
        let coverKey = NoviContentCoverRenderer.folderKey(for: folder, store: store)
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                NoviLibraryCover(
                    title: folder.name,
                    kind: .folder,
                    styleRaw: folder.coverStyle,
                    imageBase64: folder.coverImageBase64,
                    previewKey: coverKey,
                    previewLoader: { await NoviContentCoverRenderer.folderPreview(for: folder, store: store, cacheKey: coverKey) }
                )
            }
            .buttonStyle(.plain)

            HStack(alignment: .firstTextBaseline) {
                Button(action: open) {
                    Text(folder.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                Menu {
                    Button("Change Cover", systemImage: "rectangle.on.rectangle.angled") { showCoverPicker = true }
                    Button("Rename", systemImage: "pencil") {
                        renameDraft = folder.name
                        renaming = true
                    }
                    Button("Move…", systemImage: "folder") { showMoveSheet = true }
                    Button("Export PDF", systemImage: "square.and.arrow.up") { export() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .buttonStyle(.borderless)
            }

            HStack {
                Label("\(count) item\(count == 1 ? "" : "s")", systemImage: "square.grid.2x2")
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: export) { Label("Export", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.borderless)
            }
            .font(.caption.weight(.semibold))
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(dropTargeted ? Color.accentColor : Color.clear, lineWidth: dropTargeted ? 2 : 1)
        }
        .scaleEffect(dropTargeted ? 1.025 : 1)
        .animation(.easeOut(duration: 0.14), value: dropTargeted)
        .draggable(payload)
        .dropDestination(for: NoviLibraryDragPayload.self) { items, _ in
            var moved = false
            for item in items where item.id != folder.id {
                moved = NoviLibraryMover.move(item, to: folder.id, store: store) || moved
            }
            return moved
        } isTargeted: { dropTargeted = $0 }
        .sheet(isPresented: $showCoverPicker) {
            NoviCoverPickerSheet(
                title: folder.name,
                kind: .folder,
                initialStyle: folder.coverStyle,
                initialImageBase64: folder.coverImageBase64,
                    previewLoader: { await NoviContentCoverRenderer.folderPreview(for: folder, store: store) }
            ) { style, image in
                store.updateFolderCover(folder.id, style: style, imageBase64: image)
            }
        }
        .sheet(isPresented: $showMoveSheet) {
            NoviMoveLibraryItemSheet(payload: payload, currentParentID: folder.parentFolderID)
                .environmentObject(store)
        }
        .alert("Rename Folder", isPresented: $renaming) {
            TextField("Folder name", text: $renameDraft)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let clean = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { store.renameFile(folder.id, to: clean) }
            }
        }
    }
}

struct NewFolderSheet: View {
    @Binding var name: String
    let create: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View { NavigationStack { Form { TextField("Folder name", text: $name) }.navigationTitle("New Folder").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Create") { create(); dismiss() } } } } }
}

struct NewNotebookSheet: View {
    @Binding var name: String
    @Binding var template: PaperTemplate
    @Binding var kind: NoviNotebookKind
    @Binding var orientation: NoviPageOrientation
    @Binding var paperSize: NoviPaperSize

    let create: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var availableTemplates: [PaperTemplate] {
        if kind == .whiteboard {
            return [.blank, .dotted, .grid, .ruled]
        }
        // Retain the legacy enum case so saved Cornell notebooks still decode.
        return [.blank, .ruled, .grid, .dotted]
    }

    private var titleText: String {
        "New " + kind.rawValue
    }

    private var placeholderText: String {
        if kind == .whiteboard {
            return "e.g. Physics Whiteboard"
        }
        return "e.g. Chemistry"
    }

    private var paperHeading: String {
        kind == .whiteboard
            ? "Whiteboard background"
            : "Paper"
    }

    private var paperDescription: String {
        if kind == .whiteboard {
            return "Blank, dotted, squared, or ruled. Every option uses the same zoomable PencilKit whiteboard."
        }
        return "Choose the paper used for every new page."
    }

    private var templateColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 14),
            GridItem(.flexible(), spacing: 14),
            GridItem(.flexible(), spacing: 14)
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(
                    alignment: .leading,
                    spacing: 20
                ) {
                    nameSection
                    typeSection
                    orientationSection
                    if kind == .notebook { paperSizeSection }
                    paperSection
                    templateGrid
                    createButton
                }
                .padding(24)
            }
            .navigationTitle(titleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(
                    placement: .cancellationAction
                ) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
            .onChange(of: kind) { _, newKind in
                handleKindChange(newKind)
            }
        }
    }

    private var nameSection: some View {
        VStack(
            alignment: .leading,
            spacing: 7
        ) {
            Text("Name")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField(
                placeholderText,
                text: $name
            )
            .textFieldStyle(.roundedBorder)
            .font(.title3.weight(.semibold))
        }
    }

    private var typeSection: some View {
        VStack(
            alignment: .leading,
            spacing: 9
        ) {
            Text("Type")
                .font(.headline)

            Picker(
                "Type",
                selection: $kind
            ) {
                ForEach(NoviNotebookKind.allCases) { option in
                    Text(option.rawValue)
                        .tag(option)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var orientationSection: some View {
        VStack(
            alignment: .leading,
            spacing: 9
        ) {
            Text("Orientation")
                .font(.headline)

            Picker(
                "Orientation",
                selection: $orientation
            ) {
                Text("Portrait")
                    .tag(NoviPageOrientation.portrait)

                Text("Landscape")
                    .tag(NoviPageOrientation.landscape)
            }
            .pickerStyle(.segmented)
        }
    }

    private var paperSection: some View {
        VStack(
            alignment: .leading,
            spacing: 8
        ) {
            Text(paperHeading)
                .font(.title3.bold())

            Text(paperDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var paperSizeSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Paper size").font(.headline)
            Picker("Paper size", selection: $paperSize) {
                ForEach(NoviPaperSize.allCases) { size in
                    Text(size.rawValue).tag(size)
                }
            }
            .pickerStyle(.segmented)
            Text("A4 is recommended for full study notes. Wide Study gives extra horizontal room without turning notebooks into infinite canvases.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var templateGrid: some View {
        LazyVGrid(
            columns: templateColumns,
            spacing: 14
        ) {
            ForEach(availableTemplates) { option in
                NotebookTemplateChoiceCard(
                    option: option,
                    selected: template == option,
                    orientation: orientation,
                    title: templateTitle(option)
                ) {
                    template = option
                }
            }
        }
    }

    private var createButton: some View {
        Button {
            create()
            dismiss()
        } label: {
            Text("Create " + kind.rawValue)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .padding(.top, 4)
    }

    private func handleKindChange(
        _ newKind: NoviNotebookKind
    ) {
        if newKind == .whiteboard,
           template == .cornell {
            template = .blank
        }
    }

    private func templateTitle(
        _ template: PaperTemplate
    ) -> String {
        switch template {
        case .blank:
            return "Blank"
        case .ruled:
            return "Ruled"
        case .grid:
            return "Squared"
        case .dotted:
            return "Dotted"
        case .cornell:
            return "Cornell"
        }
    }
}

struct NotebookTemplateChoiceCard: View {
    let option: PaperTemplate
    let selected: Bool
    let orientation: NoviPageOrientation
    let title: String
    let choose: () -> Void

    private var previewHeight: CGFloat {
        orientation == .landscape ? 92 : 126
    }

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 10) {
                PaperTemplatePreview(
                    template: option
                )
                .frame(height: previewHeight)

                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))

                    if selected {
                        Image(
                            systemName: "checkmark.circle.fill"
                        )
                        .foregroundStyle(.blue)
                    }
                }
                .foregroundStyle(.primary)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(cardBackground)
            .overlay(cardBorder)
        }
        .buttonStyle(.plain)
    }

    private var cardBackground: some View {
        RoundedRectangle(
            cornerRadius: 16,
            style: .continuous
        )
        .fill(
            Color(
                uiColor: .secondarySystemBackground
            )
        )
    }

    private var cardBorder: some View {
        RoundedRectangle(
            cornerRadius: 16,
            style: .continuous
        )
        .stroke(
            selected
                ? Color.blue
                : Color.secondary.opacity(0.16),
            lineWidth: selected ? 2.5 : 1
        )
    }
}

struct PaperTemplatePreview: View {
    let template: PaperTemplate

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(red: 1.0, green: 0.995, blue: 0.975))
                Canvas { context, size in
                    let line = Color.gray.opacity(0.23)
                    switch template {
                    case .blank:
                        break
                    case .ruled:
                        var y: CGFloat = 18
                        while y < size.height {
                            var path = Path()
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: size.width, y: y))
                            context.stroke(path, with: .color(line), lineWidth: 0.8)
                            y += 17
                        }
                    case .grid:
                        var y: CGFloat = 14
                        while y < size.height {
                            var path = Path()
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: size.width, y: y))
                            context.stroke(path, with: .color(line), lineWidth: 0.7)
                            y += 14
                        }
                        var x: CGFloat = 14
                        while x < size.width {
                            var path = Path()
                            path.move(to: CGPoint(x: x, y: 0))
                            path.addLine(to: CGPoint(x: x, y: size.height))
                            context.stroke(path, with: .color(line), lineWidth: 0.7)
                            x += 14
                        }
                    case .dotted:
                        var y: CGFloat = 14
                        while y < size.height {
                            var x: CGFloat = 14
                            while x < size.width {
                                let dot = Path(ellipseIn: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2))
                                context.fill(dot, with: .color(Color.gray.opacity(0.34)))
                                x += 14
                            }
                            y += 14
                        }
                    case .cornell:
                        let summaryY = size.height - 3 * 17
                        var y: CGFloat = 20
                        while y < summaryY {
                            var path = Path()
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: size.width, y: y))
                            context.stroke(path, with: .color(line), lineWidth: 0.8)
                            y += 17
                        }
                        var summary = Path()
                        summary.move(to: CGPoint(x: 0, y: summaryY))
                        summary.addLine(to: CGPoint(x: size.width, y: summaryY))
                        context.stroke(summary, with: .color(line), lineWidth: 1)
                        var divider = Path()
                        divider.move(to: CGPoint(x: size.width * 0.25, y: 0))
                        divider.addLine(to: CGPoint(x: size.width * 0.25, y: summaryY))
                        context.stroke(divider, with: .color(Color.red.opacity(0.24)), lineWidth: 1)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.secondary.opacity(0.16))
            )
        }
    }
}

struct FolderDetailView: View {
    @EnvironmentObject var store: NoviStore
    let folderID: UUID

    @StateObject private var importJob = NoviImportJob()
    @State private var showNewNotebook = false
    @State private var showNewFolder = false
    @State private var showAddExisting = false
    @State private var showImportFile = false
    @State private var importError: String?
    @State private var newName = ""
    @State private var newTemplate: PaperTemplate = .blank
    @State private var newNotebookKind: NoviNotebookKind = .notebook
    @State private var newOrientation: NoviPageOrientation = .portrait
    @State private var newPaperSize: NoviPaperSize = .a4
    @ObservedObject private var typedDocuments = NoviTypedDocumentStore.shared
    @State private var openTypedDocument: UUID?
    @State private var openBook: UUID?
    @State private var openChildFolder: UUID?
    @State private var openLesson: SavedLesson?
    @State private var shareItem: ShareItem?
    @State private var savedLessons: [SavedLesson] = SavedLessonLibrary.load()
    @State private var lessonKind: LessonGeneratorKind?
    @State private var libraryPlacementRevision = UUID()

    var folder: NoviFileContainer? { store.file(folderID) }
    var childFolders: [NoviFileContainer] {
        NoviLibraryPlacementStore.sortedFolders(store.folders(in: folderID), parentID: folderID)
    }
    var books: [NoviNotebook] {
        NoviLibraryPlacementStore.sortedNotebooks(store.notebooks(in: folderID), parentID: folderID)
    }
    var lessons: [SavedLesson] {
        NoviLibraryPlacementStore.sortedLessons(
            savedLessons.filter { $0.folderID == folderID },
            parentID: folderID
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                NoviLibraryRootDropTarget()
                    .environmentObject(store)

                if !childFolders.isEmpty {
                    Text("Folders").font(.title2.bold())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 18)], spacing: 18) {
                        ForEach(childFolders) { child in
                            FolderCard(
                                folder: child,
                                count: itemCount(child.id),
                                open: { openChildFolder = child.id },
                                export: { exportFolder(child) }
                            )
                        }
                    }
                }

                NoviUnifiedLibraryGrid(
                    books: books, lessons: lessons,
                    documents: typedDocuments.documents.filter { $0.folderID == folderID },
                    parentID: folderID, recent: false,
                    openBook: { openBook = $0.id },
                    exportBook: { book in
                        if let url = NoviBuiltInLibraryNotebook.exportURL(for: book) { shareItem = ShareItem(url: url) }
                    },
                    openLesson: { openLesson = $0 }, openDocument: { openTypedDocument = $0.id },
                    lessonsChanged: { savedLessons = SavedLessonLibrary.load() }
                )

                if childFolders.isEmpty && books.isEmpty && lessons.isEmpty && typedDocuments.documents.allSatisfy({ $0.folderID != folderID }) {
                    ContentUnavailableView(
                        "Empty Folder",
                        systemImage: "folder",
                        description: Text("Add a notebook, lesson, or another folder.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                }
            }
            .padding(24)
        }
        .overlay(alignment: .bottom) {
                if importJob.running { NoviImportProgressView(message: importJob.message, cancel: importJob.cancel) }
            }
        .navigationTitle(folder?.name ?? "Folder")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    if let folder {
                        exportFolder(folder)
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }

                Menu {
                    Button("New Typed Document", systemImage: "doc.text") {
                        openTypedDocument = typedDocuments.create(folderID: folderID)
                    }
                    Button("New Notebook", systemImage: "book.closed") {
                        newNotebookKind = .notebook
                        showNewNotebook = true
                    }
                    Button("New Whiteboard", systemImage: "rectangle.and.pencil.and.ellipsis") {
                        newNotebookKind = .whiteboard
                        if newTemplate == .cornell { newTemplate = .blank }
                        showNewNotebook = true
                    }
                    Button("New Folder", systemImage: "folder.badge.plus") {
                        showNewFolder = true
                    }
                    Button("Import File", systemImage: "square.and.arrow.down") {
                        showImportFile = true
                    }
                    Menu("New Lesson", systemImage: "rectangle.stack.badge.plus") {
                        Button("Generate Lesson", systemImage: "sparkles.rectangle.stack") {
                            lessonKind = .completeLesson
                        }
                        Button("Import Presentation", systemImage: "doc.richtext") {
                            lessonKind = .presentation
                        }
                        Button("Find Video Lesson", systemImage: "play.rectangle") {
                            lessonKind = .video
                        }
                    }
                    Button("Add Existing Items", systemImage: "tray.and.arrow.down") {
                        showAddExisting = true
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $showNewFolder) {
            NewFolderSheet(name: $newName) {
                _ = store.addFile(
                    name: newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "Untitled Folder" : newName,
                    parentFolderID: folderID
                )
                newName = ""
                showNewFolder = false
            }
        }
        .sheet(isPresented: $showNewNotebook) {
            NewNotebookSheet(
                name: $newName,
                template: $newTemplate,
                kind: $newNotebookKind,
                orientation: $newOrientation,
                paperSize: $newPaperSize
            ) {
                let fallbackName = newNotebookKind == .whiteboard ? "Untitled Whiteboard" : "Untitled Notebook"
                let id = store.addNotebook(
                    name: newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? fallbackName : newName,
                    template: newTemplate,
                    kind: newNotebookKind,
                    orientation: newOrientation,
                    paperSize: newPaperSize,
                    fileID: folderID
                )
                newName = ""
                showNewNotebook = false
                openBook = id
            }
        }
        .noviImportPresentation(
            isPresented: $showImportFile,
            errorMessage: $importError,
            onPick: handleFolderImport
        )
        .sheet(item: $lessonKind, onDismiss: {
            savedLessons = SavedLessonLibrary.load()
        }) { kind in
            LessonGeneratorSheet(kind: kind, preferredFolderID: folderID) {
                savedLessons = SavedLessonLibrary.load()
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showAddExisting, onDismiss: {
            savedLessons = SavedLessonLibrary.load()
        }) {
            AddExistingItemsToFolderSheet(folderID: folderID)
                .environmentObject(store)
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .fullScreenCover(item: $openLesson, onDismiss: {
            savedLessons = SavedLessonLibrary.load()
        }) { lesson in
            SavedLessonViewer(lesson: lesson)
                .environmentObject(store)
        }
        .navigationDestination(isPresented: Binding(
            get: { openTypedDocument != nil },
            set: { if !$0 { openTypedDocument = nil } }
        )) {
            if let id = openTypedDocument { NoviTypedDocumentView(documentID: id) }
        }
        .navigationDestination(isPresented: Binding(
            get: { openBook != nil },
            set: { if !$0 { openBook = nil } }
        )) {
            if let id = openBook {
                NoviLibraryNotebookDestination(notebookID: id)
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { openChildFolder != nil },
            set: { if !$0 { openChildFolder = nil } }
        )) {
            if let id = openChildFolder {
                FolderDetailView(folderID: id)
            }
        }
        .onAppear {
            savedLessons = SavedLessonLibrary.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .noviLibraryPlacementDidChange)) { _ in
            savedLessons = SavedLessonLibrary.load()
            libraryPlacementRevision = UUID()
        }
    }

    private func handleFolderImport(_ urls: [URL]) {
        importJob.start(urls, store: store, folderID: folderID) { ids, error in
            importError = error
            if ids.count == 1 && error == nil { openBook = ids.first }
        }
    }

    private func itemCount(_ id: UUID) -> Int {
        store.folders(in: id).count
        + store.notebooks(in: id).count
        + typedDocuments.documents.filter { $0.folderID == id }.count
        + savedLessons.filter { $0.folderID == id }.count
    }

    private func exportFolder(_ folder: NoviFileContainer) {
        let nestedBooks = store.notebooksRecursively(in: folder.id)
        if let url = try? NoviPDFExporter.export(fileName: folder.name, notebooks: nestedBooks) {
            shareItem = ShareItem(url: url)
        }
    }
}

struct AddExistingItemsToFolderSheet: View {
    @EnvironmentObject private var store: NoviStore
    @Environment(\.dismiss) private var dismiss
    let folderID: UUID
    @State private var lessons = SavedLessonLibrary.load()

    var availableLessons: [SavedLesson] {
        lessons.filter { $0.folderID != folderID }
    }

    var availableNotebooks: [NoviNotebook] {
        store.notebooks.filter { $0.fileID != folderID }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Lessons") {
                    if availableLessons.isEmpty {
                        Text("No other lessons to add.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(availableLessons) { lesson in
                            Button {
                                SavedLessonLibrary.move(lesson.id, to: folderID)
                                lessons = SavedLessonLibrary.load()
                            } label: {
                                Label(lesson.title, systemImage: lesson.kind.icon)
                            }
                        }
                    }
                }

                Section("Notebooks") {
                    if availableNotebooks.isEmpty {
                        Text("No other notebooks to add.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(availableNotebooks) { notebook in
                            Button {
                                store.moveNotebook(notebook.id, to: folderID)
                            } label: {
                                Label(notebook.name, systemImage: "book.closed")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add Existing Items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

enum NoviLiveLecturePreviewKind: String {
    case question
    case conclusion

    var title: String {
        switch self {
        case .question: return "Question for Lecturer"
        case .conclusion: return "Lecture Conclusion"
        }
    }

    var icon: String {
        switch self {
        case .question: return "questionmark.bubble.fill"
        case .conclusion: return "checkmark.seal.fill"
        }
    }
}

struct NoviLiveLecturePreview: Identifiable {
    let id = UUID()
    let kind: NoviLiveLecturePreviewKind
    let text: String
}

struct NoviLiveLecturePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss

    let preview: NoviLiveLecturePreview
    let save: (String) -> Void
    let regenerate: () async throws -> String

    @State private var text: String
    @State private var regenerating = false
    @State private var errorMessage = ""

    init(
        preview: NoviLiveLecturePreview,
        save: @escaping (String) -> Void,
        regenerate: @escaping () async throws -> String
    ) {
        self.preview = preview
        self.save = save
        self.regenerate = regenerate
        _text = State(initialValue: preview.text)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: preview.kind.icon)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.blue)

                        Text(preview.kind.title)
                            .font(.title2.bold())
                    }

                    Text(text)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(
                            Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )

                    if !errorMessage.isEmpty {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    HStack(spacing: 10) {
                        Button {
                            guard !regenerating else { return }
                            regenerating = true
                            errorMessage = ""
                            Task { @MainActor in
                                defer { regenerating = false }
                                do {
                                    let replacement = try await regenerate()
                                        .trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !replacement.isEmpty else {
                                        throw NSError(
                                            domain: "NoviLecturePreview",
                                            code: 31,
                                            userInfo: [NSLocalizedDescriptionKey: "Novi returned an empty result. Please try again."]
                                        )
                                    }
                                    text = replacement
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                        } label: {
                            HStack(spacing: 7) {
                                if regenerating {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(regenerating ? "Regenerating…" : "Regenerate")
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                        .background(
                            Color.blue.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.blue.opacity(0.18), lineWidth: 1)
                        )
                        .allowsHitTesting(!regenerating)

                        Button {
                            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return }
                            save(clean)
                            dismiss()
                        } label: {
                            Label("Save", systemImage: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .background(
                            Color.blue,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .allowsHitTesting(!regenerating)
                    }
                }
                .padding(20)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .navigationTitle(preview.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
