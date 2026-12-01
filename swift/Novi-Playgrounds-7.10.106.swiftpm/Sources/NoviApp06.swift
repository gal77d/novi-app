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

struct NotebookView: View {
    @EnvironmentObject var store: NoviStore
    @Environment(\.dismiss) private var dismiss
    let notebookID: UUID
    @StateObject private var importJob = NoviImportJob()
    @State private var currentPageID: UUID?
    @State private var pagerSelection: UUID?
    @State private var newPageSentinel = UUID()
    @State private var showPages = false
    @State private var showLectures = false
    @State private var showStudy = false
    @State private var showTeacher = false
    @State private var teacherSelection: NoviTeacherSelection?
    @State private var showPageNotes = false
    @State private var showImportIntoNotebook = false
    @State private var notebookImportError: String?
    @State private var importFrameTarget: NoviImportFrameTarget?
    @State private var shareItem: ShareItem?
    @State private var lessonKind: LessonGeneratorKind?
    @State private var generatingLecturerQuestion = false
    @State private var generatingLectureConclusion = false
    @State private var lecturePreview: NoviLiveLecturePreview?
    @State private var inlineLecturerQuestion: String?
    @State private var lectureActionError: String?
    @State private var showAIConnection = false
    @State private var showGeneratedVisual = false
    @State private var showRecordPermissionSheet = false
    @State private var startLectureAfterDismissal = false
    @State private var smartVisualRequest: NoviSmartVisualRequest?
    @State private var imageEditRequest: NoviImageEditRequest?
    @StateObject private var recorder: LectureRecorder
    @StateObject private var notebookInkController = NoviInkController(profile: .notebook)
    @StateObject private var whiteboardInkController = NoviInkController(profile: .whiteboard)

    init(notebookID: UUID) {
        self.notebookID = notebookID
        _recorder = StateObject(wrappedValue: NoviLectureSessionRegistry.recorder(for: notebookID))
    }

    var book: NoviNotebook? { store.notebook(notebookID) }
    var page: NoviPage? {
        guard let book else { return nil }
        if let currentPageID, let p = book.pages.first(where: { $0.id == currentPageID }) { return p }
        return book.pages.first
    }
    var pageIndex: Int {
        guard let book, let page else { return 0 }
        return book.pages.firstIndex(where: { $0.id == page.id }) ?? 0
    }

    private var activeInkController: NoviInkController {
        book?.effectiveKind == .whiteboard ? whiteboardInkController : notebookInkController
    }

    private func beginImageEdit(pageID: UUID, visualID: UUID, whiteboard: Bool) {
        guard let targetPage = store.notebook(notebookID)?.pages.first(where: { $0.id == pageID }) else { return }
        if whiteboard {
            guard let visual = targetPage.whiteboardVisuals?.first(where: { $0.id == visualID }) else { return }
            imageEditRequest = NoviImageEditRequest(pageID: pageID, visualID: visualID, isWhiteboard: true, imageData: visual.imageData)
        } else {
            guard let visual = targetPage.pageVisuals?.first(where: { $0.id == visualID }),
                  visual.effectiveObjectKind != .text else { return }
            imageEditRequest = NoviImageEditRequest(pageID: pageID, visualID: visualID, isWhiteboard: false, imageData: visual.imageData)
        }
    }

    private func saveEditedImage(_ data: Data, request: NoviImageEditRequest) {
        guard let targetPage = store.notebook(notebookID)?.pages.first(where: { $0.id == request.pageID }) else { return }
        if request.isWhiteboard {
            var visuals = targetPage.whiteboardVisuals ?? []
            guard let index = visuals.firstIndex(where: { $0.id == request.visualID }) else { return }
            visuals[index].imageData = data
            store.updateWhiteboardVisuals(bookID: notebookID, pageID: request.pageID, visuals: visuals)
        } else {
            var visuals = targetPage.pageVisuals ?? []
            guard let index = visuals.firstIndex(where: { $0.id == request.visualID }) else { return }
            visuals[index].imageData = data
            if data != request.imageData { visuals[index].crop = nil }
            store.updatePageVisuals(bookID: notebookID, pageID: request.pageID, visuals: visuals)
        }
    }

    private var notebookActionDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 18)
    }

    private func notebookActionButton(
        _ title: String,
        systemImage: String,
        width: CGFloat,
        highlight: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 15.5, weight: .semibold))
                    .frame(width: 18, height: 18)

                Text(title)
                    .font(.system(size: 14.5, weight: highlight == nil ? .semibold : .bold))
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
                    .minimumScaleFactor(0.90)
                    .allowsTightening(true)
            }
            .foregroundStyle(Color.white.opacity(highlight == nil ? 0.95 : 1))
            .frame(width: max(1, width - 8), height: 34)
            .contentShape(Rectangle())
            .background {
                if let highlight {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(highlight)
                        .shadow(color: highlight.opacity(0.28), radius: 4, y: 1)
                }
            }
            .padding(.horizontal, 4)
        }
        .buttonStyle(.plain)
        .frame(width: width, height: 40)
    }

    var body: some View {
        Group {
            if let book, let page {
                notebookConfiguredScene(for: book, page: page)
            } else {
                Text("Notebook not found")
            }
        }
    }

    private func notebookCore(for book: NoviNotebook, page: NoviPage) -> AnyView {
        let smartHandler: (NoviSmartVisualRequest) -> Void = { request in
            smartVisualRequest = request
        }
        let pasteHandler: (NoviPage, CGPoint?) -> Void = { targetPage, logicalPoint in
            pasteClipboardContent(
                book: book,
                page: targetPage,
                preferredCenter: logicalPoint
            )
        }
        let dropHandler: (NoviPage, Data) -> Void = { targetPage, imageData in
            insertOrdinaryImageData(
                imageData,
                book: book,
                page: targetPage
            )
        }

        let canvas = NotebookCanvasSurface(
            notebookID: notebookID,
            book: book,
            page: page,
            currentPageID: currentPageID,
            pagerSelection: $pagerSelection,
            newPageSentinel: newPageSentinel,
            inkController: activeInkController,
            onSmartVisualAction: smartHandler,
            onPasteContent: pasteHandler,
            onDropImageData: dropHandler,
            onImageEditRequested: { pageID, visualID, whiteboard in
                beginImageEdit(pageID: pageID, visualID: visualID, whiteboard: whiteboard)
            }
        )

        return AnyView(
            ZStack {
                ZStack {
                    Color(red: 0.02, green: 0.03, blue: 0.05)
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.88),
                            Color(red: 0.03, green: 0.05, blue: 0.10)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [Color.blue.opacity(0.12), Color.clear],
                        center: .topLeading,
                        startRadius: 40,
                        endRadius: 520
                    )
                    RadialGradient(
                        colors: [Color.blue.opacity(0.08), Color.clear],
                        center: .bottomTrailing,
                        startRadius: 60,
                        endRadius: 560
                    )
                }
                .ignoresSafeArea()

                canvas
                notebookTopControls(for: book, page: page)

                VStack {
                    Spacer()
                    NoviInkToolbar(
                        controller: activeInkController,
                        lightSurface: false,
                        onAskSelection: { image in
                            teacherSelection = NoviTeacherSelection(image: image)
                            showTeacher = true
                        }
                    )
                    .padding(.bottom, 24)
                }
                .padding(.horizontal, 14)
                .zIndex(950)
            }
        )
    }

    private func notebookConfiguredScene(for book: NoviNotebook, page: NoviPage) -> AnyView {
        var scene = AnyView(
            notebookCore(for: book, page: page)
                .onAppear {
                    if currentPageID == nil { currentPageID = book.pages.first?.id }
                    if pagerSelection == nil { pagerSelection = currentPageID ?? book.pages.first?.id }
                }
                .onChange(of: currentPageID) { _, newValue in
                    guard let newValue, newValue != newPageSentinel else { return }
                    if pagerSelection != newValue { pagerSelection = newValue }
                }
                .onChange(of: pagerSelection) { _, newValue in
                    guard book.effectiveKind == .notebook else { return }
                    guard let newValue else { return }
                    if newValue == newPageSentinel {
                        guard let lastPage = book.pages.last else { return }
                        let afterID = lastPage.id
                        DispatchQueue.main.async {
                            let newID = store.addPage(bookID: notebookID, after: afterID, sameTemplate: true)
                            currentPageID = newID
                            pagerSelection = newID
                        }
                    } else if currentPageID != newValue {
                        currentPageID = newValue
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
        )

        scene = AnyView(
            scene
                .sheet(isPresented: $showPages) { PagesSheet(bookID: notebookID, currentPageID: $currentPageID) }
                .sheet(isPresented: $showLectures) { LecturesSheet(bookID: notebookID) }
                .sheet(isPresented: $showRecordPermissionSheet, onDismiss: {
                    guard startLectureAfterDismissal else { return }
                    startLectureAfterDismissal = false
                    recorder.start(contextHints: lectureSpeechHints())
                }) {
                    NoviRecordingMethodSheet(notebookID: notebookID) {
                        startLectureAfterDismissal = true
                        showRecordPermissionSheet = false
                    }
                    .environmentObject(store)
                }
                .sheet(isPresented: $showStudy) { StudySheet(bookID: notebookID) }
                .sheet(isPresented: $showTeacher, onDismiss: { teacherSelection = nil }) {
                    TeacherSheet(bookID: notebookID, selection: teacherSelection)
                }
        )

        scene = AnyView(
            scene
                .sheet(isPresented: $showPageNotes) { pageNotesSheet }
                .noviImportPresentation(
                    isPresented: $showImportIntoNotebook,
                    errorMessage: $notebookImportError,
                    onPick: handleNotebookImport
                )
                .noviGeneratedVisual(
                    isPresented: $showGeneratedVisual,
                    bookID: notebookID,
                    pageID: page.id
                )
        )

        scene = AnyView(
            scene
                .sheet(item: $imageEditRequest) { request in
                    NoviImageMarkupSheet(request: request) { editedData in
                        saveEditedImage(editedData, request: request)
                    }
                }
                .sheet(item: $smartVisualRequest) { request in
                    NoviGeneratedVisualSheet(
                        bookID: notebookID,
                        pageID: page.id,
                        initialRequest: request
                    )
                    .environmentObject(store)
                }
                .sheet(item: $shareItem) { item in ShareSheet(items: [item.url]) }
                .sheet(item: $lessonKind) { kind in
                    LessonGeneratorSheet(kind: kind)
                        .environmentObject(store)
                }
                .sheet(isPresented: $showAIConnection) {
                    AppleAIStatusSheet()
                }
        )

        scene = AnyView(
            scene
                .sheet(item: $lecturePreview) { preview in
                    NoviLiveLecturePreviewSheet(
                        preview: preview,
                        save: { text in
                            switch preview.kind {
                            case .question:
                                recorder.saveLecturerQuestion(text)
                            case .conclusion:
                                recorder.saveConclusion(text)
                            }
                        },
                        regenerate: {
                            switch preview.kind {
                            case .question:
                                return try await makeLecturerQuestionPreview()
                            case .conclusion:
                                return try await makeLectureConclusionPreview()
                            }
                        }
                    )
                }
        )

        scene = AnyView(
            scene
                .sheet(item: $importFrameTarget) { target in
                    NoviImportFrameEditor(target: target) { crop in
                        do { try store.setImportedPageFrame(bookID: notebookID, pageID: target.id, crop: crop) }
                        catch { lectureActionError = error.localizedDescription }
                    }
                }
                .overlay(alignment: .bottom) {
                if importJob.running { NoviImportProgressView(message: importJob.message, cancel: importJob.cancel) }
            }
                .alert("Recording couldn't start", isPresented: Binding(
                    get: { recorder.recordingError != nil },
                    set: { if !$0 { recorder.recordingError = nil } }
                )) {
                    if recorder.microphonePermissionDenied {
                        Button("Open Settings") { NoviPlatform.openAppSettings() }
                    }
                    Button("OK", role: .cancel) { recorder.recordingError = nil }
                } message: {
                    Text(recorder.recordingError ?? "Novi couldn't start the microphone.")
                }
                .alert("Novi couldn't complete that", isPresented: Binding(
                    get: { lectureActionError != nil },
                    set: { if !$0 { lectureActionError = nil } }
                )) {
                    Button("OK", role: .cancel) { lectureActionError = nil }
                } message: {
                    Text(lectureActionError ?? "Please try again after more of the lecture has been recorded.")
                }
        )

        return scene
    }

    @ViewBuilder
    private func notebookTopControls(for book: NoviNotebook, page: NoviPage) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.title3.weight(.semibold))
                        .frame(width: 52, height: 52)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(book.effectiveKind == .notebook ? Color.white : Color.black)
                .background {
                    if book.effectiveKind == .notebook {
                        Circle()
                            .fill(Color.white.opacity(0.08))
                            .overlay(Circle().stroke(Color.white.opacity(0.10), lineWidth: 1))
                            .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)
                    } else {
                        Circle()
                            .fill(Color.white.opacity(0.96))
                            .overlay(Circle().stroke(Color.black.opacity(0.08), lineWidth: 1))
                            .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
                    }
                }
                .accessibilityLabel("Back")

                GeometryReader { proxy in
                    let dividerWidth: CGFloat = 1
                    let usableWidth = max(1, proxy.size.width - (dividerWidth * 4) - 8)

                    HStack(spacing: 0) {
                        notebookActionButton(
                            recorder.isRecording ? "Finish" : "Record",
                            systemImage: recorder.isRecording ? "stop.fill" : "mic.fill",
                            width: usableWidth * 0.155,
                            highlight: recorder.isRecording ? .red : .blue
                        ) {
                            if recorder.isRecording {
                                toggleRecording()
                            } else {
                                showRecordPermissionSheet = true
                            }
                        }

                        notebookActionDivider

                        notebookActionButton(
                            "Lectures",
                            systemImage: "waveform",
                            width: usableWidth * 0.190
                        ) {
                            showLectures = true
                        }

                        notebookActionDivider

                        notebookActionButton(
                            "Study with Novi",
                            systemImage: "bubble.left.and.bubble.right.fill",
                            width: usableWidth * 0.285
                        ) {
                            showStudy = true
                        }

                        notebookActionDivider

                        notebookActionButton(
                            "Teacher",
                            systemImage: "sparkles",
                            width: usableWidth * 0.180
                        ) {
                            showTeacher = true
                        }

                        notebookActionDivider

                        notebookActionButton(
                            "Visual",
                            systemImage: "chart.xyaxis.line",
                            width: usableWidth * 0.190
                        ) {
                            showGeneratedVisual = true
                        }
                        .accessibilityLabel("Generate Visual")
                    }
                    .padding(4)
                    .frame(width: proxy.size.width, height: 46, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(Color(red: 0.05, green: 0.07, blue: 0.10).opacity(0.90))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.white.opacity(0.10), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.30), radius: 12, y: 4)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)

                Menu {
                    Button { showPages = true } label: {
                        Label("Pages", systemImage: "square.grid.2x2")
                    }
                    Button {
                        pasteClipboardContent(book: book, page: page, preferredCenter: nil)
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    .keyboardShortcut("v", modifiers: .command)
                    Menu("Images", systemImage: "photo") {
                        if book.effectiveKind == .whiteboard {
                            ForEach(page.whiteboardVisuals ?? []) { visual in
                                Button(visual.title) {
                                    beginImageEdit(pageID: page.id, visualID: visual.id, whiteboard: true)
                                }
                            }
                        } else {
                            ForEach((page.pageVisuals ?? []).filter { $0.effectiveObjectKind != .text }) { visual in
                                Button(visual.title) {
                                    beginImageEdit(pageID: page.id, visualID: visual.id, whiteboard: false)
                                }
                            }
                        }
                    }
                    Button { showPageNotes = true } label: {
                        Label("Typed page notes", systemImage: "text.alignleft")
                    }
                    Button { showImportIntoNotebook = true } label: {
                        Label("Import File to Notebook", systemImage: "square.and.arrow.down")
                    }
                    Button { showGeneratedVisual = true } label: {
                        Label("Generate Visual", systemImage: "chart.xyaxis.line")
                    }
                    Divider()
                    Button { export(book) } label: {
                        Label("Export PDF", systemImage: "square.and.arrow.up")
                    }
                    Button { exportEditable(book) } label: {
                        Label("Export Editable Novi", systemImage: "doc.badge.gearshape")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.headline.weight(.semibold))
                        .frame(width: 52, height: 52)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(book.effectiveKind == .notebook ? Color.white : Color.black)
                .background {
                    if book.effectiveKind == .notebook {
                        Circle()
                            .fill(Color.white.opacity(0.08))
                            .overlay(Circle().stroke(Color.white.opacity(0.10), lineWidth: 1))
                            .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)
                    } else {
                        Circle()
                            .fill(Color.white.opacity(0.96))
                            .overlay(Circle().stroke(Color.black.opacity(0.08), lineWidth: 1))
                            .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
                    }
                }
            }

            if recorder.isRecording {
                recordingOverlay
            }

            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .zIndex(1000)
    }

    @ViewBuilder
    private var recordingOverlay: some View {
        VStack(spacing: 10) {
            HStack(spacing: 11) {
                Circle()
                    .fill(.red)
                    .frame(width: 10, height: 10)

                Text(recorder.elapsedText)
                    .monospacedDigit()
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)

                HStack(alignment: .center, spacing: 3) {
                    Capsule().frame(width: 3, height: 8)
                    Capsule().frame(width: 3, height: 13)
                    Capsule().frame(width: 3, height: 20)
                    Capsule().frame(width: 3, height: 27)
                    Capsule().frame(width: 3, height: 18)
                    Capsule().frame(width: 3, height: 12)
                    Capsule().frame(width: 3, height: 7)
                }
                .foregroundStyle(.blue)
                .frame(width: 70)

                Rectangle()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 1, height: 26)

                Button {
                    generateRealLecturerQuestion()
                } label: {
                    HStack(spacing: 7) {
                        if generatingLecturerQuestion {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        } else {
                            Image(systemName: "questionmark.bubble")
                        }
                        Text(generatingLecturerQuestion ? "Thinking…" : "Question for Lecturer")
                            .lineLimit(1)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(Color.white.opacity(0.075), in: Capsule())
                    .overlay(Capsule().stroke(Color.blue.opacity(0.40), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!generatingLecturerQuestion && !generatingLectureConclusion)

                Button {
                    generateLiveConclusion()
                } label: {
                    HStack(spacing: 7) {
                        if generatingLectureConclusion {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(generatingLectureConclusion ? "Thinking…" : "Generate Conclusion")
                            .lineLimit(1)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(Color.blue.opacity(0.24), in: Capsule())
                    .overlay(Capsule().stroke(Color.blue.opacity(0.48), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!generatingLecturerQuestion && !generatingLectureConclusion)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                Color(red: 0.055, green: 0.065, blue: 0.080).opacity(0.97),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)

            if let question = inlineLecturerQuestion, !question.isEmpty {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.blue.opacity(0.18))
                        Image(systemName: "lightbulb.fill")
                            .foregroundStyle(.blue)
                    }
                    .frame(width: 42, height: 42)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Suggested question for lecturer")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.58))
                        Text(question)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(3)
                    }

                    Spacer(minLength: 8)

                    Button {
                        recorder.saveLecturerQuestion(question)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        Text(recorder.pendingLecturerQuestion == question ? "Saved" : "Ask")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .frame(minWidth: 66)
                            .frame(height: 38)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        inlineLecturerQuestion = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    Color(red: 0.055, green: 0.075, blue: 0.11).opacity(0.98),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.blue.opacity(0.48), lineWidth: 1)
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: inlineLecturerQuestion)
    }

    private func liveLectureSubjectContext() -> String {
        var parts: [String] = []
        if let name = book?.name, !name.isEmpty {
            parts.append("Notebook / subject: \(name)")
        }
        if let currentPage = page {
            let notes = currentPage.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty {
                parts.append("Current page notes:\n\(String(notes.prefix(1_800)))")
            }
            let aiText = (currentPage.aiText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !aiText.isEmpty {
                parts.append("Recognised current-page handwriting:\n\(String(aiText.prefix(1_800)))")
            }
        }
        return parts.joined(separator: "\n\n")
    }

    private func liveTranscriptHasUsefulMaterial(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let meaningfulWords = clean
            .split(whereSeparator: { $0.isWhitespace })
            .map { token in token.filter { $0.isLetter || $0.isNumber } }
            .filter { $0.count >= 2 }

        // Sufficiency is based on whether there is a usable thought, not an arbitrary
        // 20-word delay. A short but meaningful sentence is enough for Novi to reason from.
        return meaningfulWords.count >= 3 && clean.count >= 12
    }

    private func interpretedLiveLecture() async throws -> NoviTranscriptInterpretation {
        var transcript = recorder.synchronizedLiveTranscript()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // If Speech has not surfaced enough partial text yet, immediately re-check the
        // audio recorded SO FAR. This does not stop the lecture recording and does not
        // require the student to sit silently waiting for the live recognizer to catch up.
        if !liveTranscriptHasUsefulMaterial(transcript),
           let snapshotName = recorder.makeAISnapshot() {
            let previousStatus = recorder.transcriptStatus
            recorder.transcriptStatus = "Finishing the latest transcript…"
            defer {
                try? FileManager.default.removeItem(
                    at: LectureRecorder.documentsURL.appendingPathComponent(snapshotName)
                )
                if recorder.transcriptStatus == "Finishing the latest transcript…" {
                    recorder.transcriptStatus = previousStatus
                }
            }

            if let refreshed = try? await NoviAI.transcribe(fileName: snapshotName) {
                recorder.absorbTranscriptCandidate(refreshed)
                transcript = recorder.synchronizedLiveTranscript()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        guard liveTranscriptHasUsefulMaterial(transcript) else {
            throw NSError(
                domain: "NoviLectureAction",
                code: 23,
                userInfo: [NSLocalizedDescriptionKey: "Novi is still waiting for a few usable spoken words from this recording. Keep speaking briefly, then try again."]
            )
        }

        let interpretation = try await NoviTranscriptUnderstandingEngine.interpret(
            rawTranscript: transcript,
            subjectContext: liveLectureSubjectContext()
        )
        recorder.saveInterpretation(interpretation)
        return interpretation
    }

    private func makeLecturerQuestionPreview() async throws -> String {
        // Strictly current-recording only. We deliberately do not use notebook notes,
        // page OCR, earlier lectures, or general subject knowledge here.
        var candidates: [String] = []
        let live = recorder.synchronizedLiveTranscript()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !live.isEmpty { candidates.append(live) }

        // Always inspect an audio snapshot as well as the live Speech partial result.
        // This prevents a healthy 1-minute recording from looking "empty" simply because
        // Speech Recognition has not pushed its latest partial result to the UI yet.
        if let snapshotName = recorder.makeAISnapshot() {
            defer {
                try? FileManager.default.removeItem(
                    at: LectureRecorder.documentsURL.appendingPathComponent(snapshotName)
                )
            }
            if let refreshed = try? await NoviAI.transcribe(fileName: snapshotName) {
                let clean = refreshed.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    candidates.append(clean)
                    recorder.absorbTranscriptCandidate(clean)
                }
            }
        }

        let rawTranscript = candidates.max { lhs, rhs in
            let l = lhs.split(whereSeparator: { $0.isWhitespace }).count
            let r = rhs.split(whereSeparator: { $0.isWhitespace }).count
            return l == r ? lhs.count < rhs.count : l < r
        } ?? ""

        let questionContext = rawTranscript
        guard liveTranscriptHasUsefulMaterial(questionContext) else {
            throw NoviRecordingIssue("Keep recording until Novi has a complete spoken explanation to ask about.")
        }

        let question = try await NoviAI.lecturerQuestion(
            context: questionContext,
            time: recorder.elapsedText,
            previousQuestion: inlineLecturerQuestion ?? recorder.pendingLecturerQuestion ?? ""
        )
        let clean = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            throw NSError(
                domain: "NoviLectureAction",
                code: 24,
                userInfo: [NSLocalizedDescriptionKey: "Novi could not form a useful lecturer question yet."]
            )
        }
        return clean
    }

    private func makeLectureConclusionPreview() async throws -> String {
        let interpretation = try await interpretedLiveLecture()
        let conclusion = try await NoviLectureConclusionEngine.generate(
            interpretedTranscript: interpretation.interpretedText,
            subjectContext: liveLectureSubjectContext()
        )
        let clean = conclusion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            throw NSError(
                domain: "NoviLectureAction",
                code: 25,
                userInfo: [NSLocalizedDescriptionKey: "Novi could not form a useful conclusion yet."]
            )
        }
        return clean
    }

    private func generateRealLecturerQuestion() {
        guard !generatingLecturerQuestion, !generatingLectureConclusion else { return }
        guard NoviAI.isAvailable else {
            showAIConnection = true
            return
        }

        generatingLecturerQuestion = true
        lectureActionError = nil

        Task { @MainActor in
            defer { generatingLecturerQuestion = false }
            do {
                let question = try await makeLecturerQuestionPreview()
                inlineLecturerQuestion = question
            } catch {
                lectureActionError = error.localizedDescription
            }
        }
    }

    private func generateLiveConclusion() {
        guard !generatingLectureConclusion, !generatingLecturerQuestion else { return }
        guard NoviAI.isAvailable else {
            showAIConnection = true
            return
        }

        generatingLectureConclusion = true
        lectureActionError = nil

        Task { @MainActor in
            defer { generatingLectureConclusion = false }
            do {
                let conclusion = try await makeLectureConclusionPreview()
                lecturePreview = NoviLiveLecturePreview(
                    kind: .conclusion,
                    text: conclusion
                )
            } catch {
                lectureActionError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private var pageNotesSheet: some View {
        NavigationStack {
            if let page {
                TextEditor(text: Binding(
                    get: { page.notes },
                    set: { store.updateNotes(bookID: notebookID, pageID: page.id, notes: $0) }
                ))
                .padding()
                .navigationTitle("Page notes")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showPageNotes = false }
                    }
                }
            }
        }
    }

    private func previousPage() {
        guard let book, pageIndex > 0 else { return }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        currentPageID = book.pages[pageIndex - 1].id
    }

    private func nextPage() {
        guard let book, let page else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if pageIndex + 1 < book.pages.count {
            currentPageID = book.pages[pageIndex + 1].id
        } else {
            currentPageID = store.addPage(bookID: notebookID, after: page.id, sameTemplate: true)
        }
    }

    private func toggleRecording() {
        if recorder.isRecording {
            inlineLecturerQuestion = nil
            Task { @MainActor in
                guard let lecture = await recorder.stop() else { return }
                store.addLecture(bookID: notebookID, lecture: lecture)
                store.flushRecordingChanges()
                recorder.transcriptStatus = "Improving transcript…"

                // The finished audio file is the best source for the saved transcript.
                // Keep the live transcript if the refinement fails or is clearly worse.
                do {
                    let refined = try await NoviAI.transcribe(fileName: lecture.fileName)
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                    let refinedWords = refined.split(whereSeparator: { $0.isWhitespace }).count
                    let liveWords = (lecture.transcript ?? "")
                        .split(whereSeparator: { $0.isWhitespace }).count

                    if refinedWords >= max(4, liveWords / 2) {
                        recorder.latestAITranscript = refined
                        recorder.transcriptStatus = "Transcript saved."
                        store.updateLectureTranscript(
                            bookID: notebookID,
                            lectureID: lecture.id,
                            transcript: refined
                        )
                    } else if liveWords > 0 {
                        recorder.transcriptStatus = "Live transcript saved."
                    } else {
                        recorder.transcriptStatus = "Couldn’t transcribe this recording. You can retry it from Lectures."
                    }
                } catch {
                    recorder.transcriptStatus = (lecture.transcript?.isEmpty == false)
                        ? "Live transcript saved."
                        : "Transcription failed. The audio is safe; retry it from Lectures."
                    print("[NoviTranscript] final quality pass failed: \(error.localizedDescription)")
                }
            }
        } else {
            recorder.start(contextHints: lectureSpeechHints())
        }
    }

    private func handleNotebookImport(_ urls: [URL]) {
        importJob.start(urls, store: store, notebookID: notebookID) { _, error in
            notebookImportError = error
        }
    }

    private func pasteClipboardContent(
        book: NoviNotebook,
        page: NoviPage,
        preferredCenter: CGPoint?
    ) {
        // Explicit user paste only. Nothing is uploaded or converted into a Smart Visual.
        Task { @MainActor in
            do {
                let content = try await NoviClipboardImageImporter.loadContentFromUserPaste()
                switch content {
                case .image(let imageData):
                    insertOrdinaryImageData(
                        imageData,
                        book: book,
                        page: page,
                        preferredCenter: preferredCenter
                    )
                case .text(let text):
                    insertPastedText(
                        text,
                        book: book,
                        page: page,
                        preferredCenter: preferredCenter
                    )
                }
            } catch {
                lectureActionError = "There isn't a supported image or text item on the clipboard."
            }
        }
    }

    private func insertPastedText(
        _ text: String,
        book: NoviNotebook,
        page: NoviPage,
        preferredCenter: CGPoint?
    ) {
        guard let rendered = NoviPastedTextRenderer.imageData(
            for: text,
            maxWidth: min(CGFloat(680), book.canvasSize.width * CGFloat(0.70))
        ) else {
            lectureActionError = "Novi couldn't paste that text."
            return
        }

        let inserted: UUID?
        if book.effectiveKind == .whiteboard {
            inserted = store.addGeneratedVisualToWhiteboard(
                bookID: notebookID,
                pageID: page.id,
                title: "Pasted text",
                imageData: rendered.data,
                objectKind: .ordinaryImage,
                smartMetadata: nil,
                preferredCenter: preferredCenter
            )
        } else {
            inserted = store.addGeneratedVisualToPage(
                bookID: notebookID,
                pageID: page.id,
                title: "Pasted text",
                imageData: rendered.data,
                objectKind: .text,
                smartMetadata: nil,
                preferredCenter: preferredCenter,
                textContent: text
            )
        }

        if inserted == nil {
            lectureActionError = "Novi couldn't add that text onto the current page."
        } else {
            lectureActionError = nil
            activeInkController.choose(.lasso)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    private func insertOrdinaryImageData(
        _ imageData: Data,
        book: NoviNotebook,
        page: NoviPage,
        preferredCenter: CGPoint? = nil
    ) {
        let inserted: UUID?
        if book.effectiveKind == .whiteboard {
            inserted = store.addGeneratedVisualToWhiteboard(
                bookID: notebookID,
                pageID: page.id,
                title: "Pasted image",
                imageData: imageData,
                objectKind: .ordinaryImage,
                smartMetadata: nil,
                preferredCenter: preferredCenter
            )
        } else {
            inserted = store.addGeneratedVisualToPage(
                bookID: notebookID,
                pageID: page.id,
                title: "Pasted image",
                imageData: imageData,
                objectKind: .ordinaryImage,
                smartMetadata: nil,
                preferredCenter: preferredCenter
            )
        }

        if inserted == nil {
            lectureActionError = "Novi couldn't add that image onto the current page."
        } else {
            lectureActionError = nil
            activeInkController.choose(.lasso)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    private func lectureSpeechHints() -> [String] {
        var sourceParts: [String] = []
        if let name = book?.name { sourceParts.append(name) }
        if let notes = page?.notes, !notes.isEmpty { sourceParts.append(notes) }
        if let aiText = page?.aiText, !aiText.isEmpty { sourceParts.append(aiText) }

        let raw = sourceParts.joined(separator: " ")
        let words = raw
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 3 && $0.count <= 28 }

        var seen = Set<String>()
        var hints: [String] = []
        for word in words {
            let key = word.lowercased()
            if seen.insert(key).inserted {
                hints.append(word)
                if hints.count == 40 { break }
            }
        }
        return hints
    }

    private func export(_ book: NoviNotebook) {
        if let url = try? NoviPDFExporter.export(notebook: book) { shareItem = ShareItem(url: url) }
    }

    private func exportEditable(_ book: NoviNotebook) {
        if let url = try? NoviNativeDocumentExporter.export(notebook: book) {
            shareItem = ShareItem(url: url)
        } else {
            lectureActionError = "Novi couldn't prepare the editable document export."
        }
    }
}

enum NoviEraserMode: String, CaseIterable, Identifiable {
    case pixel = "Pixel"
    case stroke = "Stroke"

    var id: String { rawValue }
}

enum NoviInkTool: String, CaseIterable, Identifiable {
    case pen = "Pen"
    case pencil = "Pencil"
    case highlighter = "Highlighter"
    case eraser = "Eraser"
    case lasso = "Lasso"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .pencil: return "pencil"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        }
    }

    var isInking: Bool {
        self == .pen || self == .pencil || self == .highlighter
    }
}

enum NoviInkProfile: Equatable {
    case notebook
    case whiteboard

    var minimumWidth: Double {
        switch self {
        case .notebook: return 0.3
        case .whiteboard: return 1.0
        }
    }

    var maximumWidth: Double {
        switch self {
        case .notebook: return 1.5
        case .whiteboard: return 6.0
        }
    }

    var defaultWidth: Double {
        switch self {
        case .notebook: return 0.75
        case .whiteboard: return 3.8
        }
    }

    var presets: [Double] {
        switch self {
        case .notebook: return [0.3, 0.75, 1.0, 1.5]
        case .whiteboard: return [1.5, 3.0, 4.5, 6.0]
        }
    }
}

@MainActor
final class NoviInkController: ObservableObject {
    let profile: NoviInkProfile
    @Published var selectedTool: NoviInkTool = .pen { didSet { applyTool() } }
    @Published var color: Color = .black { didSet { applyTool() } }
    @Published var width: Double { didSet { applyTool() } }
    @Published var penBehavior: NoviInkBehavior { didSet {
        UserDefaults.standard.set(penBehavior.rawValue, forKey: settingsKey("behavior"))
        applyTool()
    } }
    @Published var stabilization: Double { didSet {
        let clamped = min(100, max(0, stabilization))
        if clamped != stabilization { stabilization = clamped; return }
        UserDefaults.standard.set(clamped, forKey: settingsKey("stabilization"))
        applyTool()
    } }
    @Published var eraserMode: NoviEraserMode = .pixel { didSet { applyTool() } }
    @Published var eraserWidth: Double = 24 { didSet { applyTool() } }
    @Published var drawWithFinger = false { didSet { applyDrawingPolicy() } }
    @Published var drawAndHoldEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "novi.pen.drawAndHold.enabled") == nil { return true }
        return UserDefaults.standard.bool(forKey: "novi.pen.drawAndHold.enabled")
    }() {
        didSet {
            UserDefaults.standard.set(drawAndHoldEnabled, forKey: "novi.pen.drawAndHold.enabled")
            paperHost?.syncTool()
        }
    }
    @Published var scribbleToEraseEnabled = UserDefaults.standard.object(forKey: "novi.pen.scribbleErase") as? Bool ?? true {
        didSet { UserDefaults.standard.set(scribbleToEraseEnabled, forKey: "novi.pen.scribbleErase") }
    }
    @Published var writingZoomEnabled = false {
        didSet {
            activeHost?.setWritingZoomVisible(writingZoomEnabled)
            paperHost?.setWritingZoomVisible(writingZoomEnabled)
        }
    }

    @Published var selectedTeacherImage: UIImage?
    private weak var activeCanvas: PKCanvasView?
    private weak var activeHost: ZoomablePencilHost?
    private weak var paperHost: NoviPaperHost?

    init(profile: NoviInkProfile = .notebook) {
        self.profile = profile
        self.width = profile.defaultWidth
        let prefix = profile == .whiteboard ? "whiteboard" : "notebook"
        let defaults = UserDefaults.standard

        // Migrate only the old high-latency 58% default. Preserve any value the
        // user deliberately chose. Eight percent gives slight jitter cleanup while
        // keeping fast handwriting visually attached to the Pencil tip.
        if !defaults.bool(forKey: "novi.ink.lowLatencyDefault.v2") {
            for profileName in ["notebook", "whiteboard"] {
                let key = "novi.ink.\(profileName).stabilization"
                let existing = defaults.object(forKey: key).map { _ in defaults.double(forKey: key) }
                if existing == nil || abs((existing ?? 58) - 58) < 0.001 {
                    defaults.set(8.0, forKey: key)
                }
            }
            defaults.set(true, forKey: "novi.ink.lowLatencyDefault.v2")
        }

        let behaviorKey = "novi.ink.\(prefix).behavior"
        let stabilizationKey = "novi.ink.\(prefix).stabilization"
        self.penBehavior = defaults.string(forKey: behaviorKey).flatMap(NoviInkBehavior.init(rawValue:)) ?? .ballpoint
        self.stabilization = defaults.object(forKey: stabilizationKey) == nil
            ? 8
            : min(100, max(0, defaults.double(forKey: stabilizationKey)))
    }

    private func settingsKey(_ leaf: String) -> String {
        let prefix = profile == .whiteboard ? "whiteboard" : "notebook"
        return "novi.ink.\(prefix).\(leaf)"
    }

    func attach(_ canvas: PKCanvasView) {
        let changedCanvas = activeCanvas !== canvas
        if changedCanvas { activeCanvas = canvas }
        activeHost = canvas.superview?.superview?.superview as? ZoomablePencilHost
        paperHost = canvas.superview as? NoviPaperHost
        // SwiftUI calls updateUIView after saves and state changes. Reassigning
        // a PKTool on every update can interrupt a live Pencil sequence; only
        // install it when this controller actually changes canvases. Tool and
        // colour changes still apply immediately through their property hooks.
        if changedCanvas {
            selectedTeacherImage = nil
            (canvas as? NoviPipelineCanvas)?.installTeacherSelectionCapture { [weak self] image in
                self?.selectedTeacherImage = image
            }
            applyDrawingPolicy()
            applyTool()
            activeHost?.setWritingZoomVisible(writingZoomEnabled)
            paperHost?.setWritingZoomVisible(writingZoomEnabled)
        }
        if !canvas.isFirstResponder { canvas.becomeFirstResponder() }
    }

    func detach(_ canvas: PKCanvasView) {
        if activeCanvas === canvas { activeCanvas = nil }
        (canvas as? NoviPipelineCanvas)?.configureInkingPipeline(.disabled)
        if canvas.isFirstResponder { canvas.resignFirstResponder() }
    }

    func choose(_ tool: NoviInkTool) { selectedTeacherImage = nil; selectedTool = tool }
    func setColor(_ newColor: Color) { color = newColor }
    func setEraserWidth(_ newWidth: Double) { eraserWidth = newWidth }

    func togglePenEraser() {
        selectedTool = selectedTool == .eraser ? .pen : .eraser
    }

    func undo() { activeCanvas?.undoManager?.undo() }
    func redo() { activeCanvas?.undoManager?.redo() }

    private func applyDrawingPolicy() {
        activeCanvas?.drawingPolicy = drawWithFinger ? .anyInput : .pencilOnly
    }

    private func applyTool() {
        guard let canvas = activeCanvas else { return }
        defer { paperHost?.syncTool() }

        // The experimental NoviMetal writer is permanently out of the production
        // handwriting path. Re-enable PencilKit defensively in case this canvas was
        // restored from one of those builds.
        (canvas as? NoviPipelineCanvas)?.configureInkingPipeline(.disabled)
        if #available(iOS 18.0, *) { canvas.isDrawingEnabled = true }
        canvas.drawingGestureRecognizer.isEnabled = true

        let uiColor = UIColor(color)
        let clampedWidth = max(profile.minimumWidth, min(profile.maximumWidth, width))
        switch selectedTool {
        case .pen:
            canvas.tool = PKInkingTool(penBehavior.inkType, color: uiColor, width: clampedWidth)
        case .pencil:
            canvas.tool = PKInkingTool(.pencil, color: uiColor, width: clampedWidth)
        case .highlighter:
            canvas.tool = PKInkingTool(.marker, color: uiColor.withAlphaComponent(0.45), width: max(8.0, width * 3.2))
        case .eraser:
            switch eraserMode {
            case .pixel:
                canvas.tool = PKEraserTool(.bitmap, width: CGFloat(max(6, min(80, eraserWidth))))
            case .stroke:
                canvas.tool = PKEraserTool(.vector)
            }
        case .lasso:
            canvas.tool = PKLassoTool()
        }
    }
}

struct NoviInkToolbar: View {
    @ObservedObject var controller: NoviInkController
    var lightSurface = false
    var onAskSelection: ((UIImage) -> Void)? = nil
    @State private var showSettings = false

    private let favorites: [Color] = [.black, .blue, .red, .green, .purple]
    private var toolbarBackground: Color { lightSurface ? .white : Color(red: 0.07, green: 0.08, blue: 0.10) }
    private var toolbarForeground: Color { lightSurface ? .black : .white }
    private var toolbarStroke: Color { lightSurface ? Color.black.opacity(0.10) : Color.white.opacity(0.12) }

    private func eraserSizeLabel(_ value: Double) -> String {
        switch value {
        case ..<16: return "S"
        case ..<30: return "M"
        case ..<52: return "L"
        default: return "XL"
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            ForEach(NoviInkTool.allCases) { tool in
                Button {
                    if controller.selectedTool == tool &&
                        (tool.isInking || tool == .eraser) {
                        showSettings = true
                    } else {
                        controller.choose(tool)
                    }
                } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .background(
                            controller.selectedTool == tool ? Color.accentColor.opacity(0.13) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .foregroundStyle(
                    controller.selectedTool == tool
                        ? Color.accentColor
                        : toolbarForeground
                )
                .accessibilityLabel(tool.rawValue)
            }

            if controller.selectedTool == .lasso, let image = controller.selectedTeacherImage {
                Button("Ask Novi", systemImage: "sparkles") { onAskSelection?(image) }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .foregroundStyle(.white)
                    .background(Color.accentColor, in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityHint("Ask about the selected notebook area")
            }
            Divider().frame(height: 22)

            Button { controller.undo() } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .foregroundStyle(toolbarForeground)
            .accessibilityLabel("Undo")

            Button { controller.redo() } label: {
                Image(systemName: "arrow.uturn.forward").frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .foregroundStyle(toolbarForeground)
            .accessibilityLabel("Redo")

            if controller.selectedTool.isInking || controller.selectedTool == .eraser {
                Divider().frame(height: 22)
                Button { showSettings = true } label: {
                    Group {
                        if controller.selectedTool == .eraser {
                            Image(systemName: "eraser")
                                .font(.system(size: 15, weight: .semibold))
                        } else {
                            Circle()
                                .fill(controller.color)
                                .frame(width: 18, height: 18)
                                .overlay(Circle().stroke(Color.primary.opacity(0.18), lineWidth: 1))
                        }
                    }
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .foregroundStyle(toolbarForeground)
                .accessibilityLabel(controller.selectedTool == .eraser ? "Eraser settings" : "Ink settings")
                .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(controller.selectedTool.rawValue).font(.headline)

                        if controller.selectedTool == .eraser {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Eraser type")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                Picker("Eraser type", selection: $controller.eraserMode) {
                                    ForEach(NoviEraserMode.allCases) { mode in
                                        Text(mode.rawValue).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 240)
                            }

                            if controller.eraserMode == .pixel {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text("Size")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("\(Int(controller.eraserWidth))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }

                                    HStack(spacing: 8) {
                                        ForEach([10.0, 22.0, 40.0, 64.0], id: \.self) { value in
                                            Button(eraserSizeLabel(value)) {
                                                controller.setEraserWidth(value)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .tint(
                                                abs(controller.eraserWidth - value) < 0.5
                                                    ? Color.accentColor
                                                    : Color.secondary
                                            )
                                        }
                                    }

                                    Slider(value: $controller.eraserWidth, in: 6...80, step: 1)
                                        .frame(width: 240)
                                }

                                Text("Pixel eraser removes only the part of a stroke you touch.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Stroke eraser removes a whole stroke when you touch it.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            if controller.selectedTool == .pen {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Pen behavior")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Picker("Pen behavior", selection: $controller.penBehavior) {
                                        ForEach(NoviInkBehavior.allCases) { behavior in
                                            Text(behavior.rawValue).tag(behavior)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .frame(width: 300)
                                    HStack {
                                        Text("Smoothing").font(.caption)
                                        Slider(value: $controller.stabilization, in: 0...100)
                                            .accessibilityLabel("Pen smoothing")
                                    }
                                    Text("Ballpoint is stable and even. Pressure Pen responds to Pencil pressure. Fountain Pen has a calligraphy edge.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Thickness")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 8) {
                                    ForEach(controller.profile.presets, id: \.self) { value in
                                        Button(widthLabel(value)) { controller.width = value }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                    }
                                }
                                Slider(
                                    value: $controller.width,
                                    in: controller.profile.minimumWidth...controller.profile.maximumWidth,
                                    step: controller.profile == .notebook ? 0.05 : 0.1
                                )
                                    .frame(width: 240)
                            }

                            VStack(alignment: .leading, spacing: 9) {
                                Text("Color")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 12) {
                                    ForEach(Array(favorites.enumerated()), id: \.offset) { _, color in
                                        Button { controller.setColor(color) } label: {
                                            Circle()
                                                .fill(color)
                                                .frame(width: 25, height: 25)
                                                .overlay(Circle().stroke(Color.primary.opacity(0.16), lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    ColorPicker("More", selection: $controller.color, supportsOpacity: false)
                                        .labelsHidden()
                                }
                            }
                        }

                        Toggle("Scribble to erase", isOn: $controller.scribbleToEraseEnabled)
                        Toggle("Draw & Hold to straighten", isOn: $controller.drawAndHoldEnabled)
                            .font(.subheadline)

                        Text("Draw a line normally, pause at the endpoint, then keep holding to snap it straight. Move the Pencil while holding to adjust the endpoint before release.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Toggle("Draw with finger", isOn: $controller.drawWithFinger)
                            .font(.subheadline)

                        Text("Apple Pencil pen strokes use native PencilKit; finger drawing remains optional so page navigation stays predictable.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(18)
                    .presentationCompactAdaptation(.popover)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            Capsule().fill(toolbarBackground)
        }
        .overlay(
            Capsule().stroke(
                toolbarStroke,
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        .fixedSize()
    }

    private func widthLabel(_ value: Double) -> String {
        if abs(value - 0.75) < 0.001 { return "0.75" }
        return String(format: "%.1f", value)
    }
}

struct PencilCanvas: UIViewRepresentable {
    let template: PaperTemplate
    let pageSize: CGSize
    let isWhiteboard: Bool
    let drawingData: Data
    let aiNote: NoviAINotePage?
    let aiNoteImageData: Data?
    let pageVisuals: [NoviPageVisual]
    let isActive: Bool
    @ObservedObject var inkController: NoviInkController
    let onDrawingChanged: (Data) -> Void
    let onPageVisualsChanged: ([NoviPageVisual]) -> Void
    let onSwipeNext: () -> Void
    let onSwipePrevious: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onDrawingChanged: onDrawingChanged
        )
    }

    func makeUIView(context: Context) -> ZoomablePencilHost {
        let host = ZoomablePencilHost()
        host.inkController = inkController
        host.canvas.delegate = context.coordinator
        host.onSwipeNext = onSwipeNext
        host.onSwipePrevious = onSwipePrevious
        host.setPageGeometry(size: pageSize, isWhiteboard: isWhiteboard)
        host.setTemplate(template)
        host.setAINote(aiNote, imageData: aiNoteImageData)
        host.onPageVisualsChanged = onPageVisualsChanged
        host.setPageVisuals(pageVisuals)
        if let drawing = try? PKDrawing(data: drawingData) { host.canvas.drawing = drawing }
        if isActive {
            DispatchQueue.main.async { inkController.attach(host.canvas) }
        }
        return host
    }

    func updateUIView(_ host: ZoomablePencilHost, context: Context) {
        context.coordinator.onDrawingChanged = onDrawingChanged
        host.inkController = inkController
        host.onSwipeNext = onSwipeNext
        host.onSwipePrevious = onSwipePrevious
        host.setPageGeometry(size: pageSize, isWhiteboard: isWhiteboard)
        host.setTemplate(template)
        host.setAINote(aiNote, imageData: aiNoteImageData)
        host.onPageVisualsChanged = onPageVisualsChanged
        host.setPageVisuals(pageVisuals)
        if isActive && host.window != nil {
            inkController.attach(host.canvas)
        } else {
            inkController.detach(host.canvas)
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var onDrawingChanged: (Data) -> Void
        private var saveWork: DispatchWorkItem?

        init(
            onDrawingChanged: @escaping (Data) -> Void
        ) {
            self.onDrawingChanged = onDrawingChanged
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            // Serialize only after ink has paused. Serializing the full PKDrawing on every
            // Pencil event was the main avoidable source of latency on longer notes.
            saveWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak canvasView] in
                guard let self, let canvasView else { return }
                self.onDrawingChanged(canvasView.drawing.dataRepresentation())
            }
            saveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }

        func flush(_ canvasView: PKCanvasView) {
            saveWork?.cancel()
            saveWork = nil
            onDrawingChanged(canvasView.drawing.dataRepresentation())
        }
    }

    static func dismantleUIView(_ host: ZoomablePencilHost, coordinator: Coordinator) {
        coordinator.flush(host.canvas)
    }
}

/// PencilKit must be visually above inserted images so ink is visible, while
/// finger touches must continue through it to image controls and page zoom.
/// A normal PKCanvasView consumes those finger hits even with `.pencilOnly`.
final class NoviPageInkCanvasView: PKCanvasView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let touches = event?.allTouches, !touches.isEmpty else {
            return super.hitTest(point, with: event)
        }

        if touches.contains(where: { $0.type == .pencil }) {
            return super.hitTest(point, with: event)
        }

        // "Draw with finger" must keep its literal meaning, including over an
        // inserted image. When it is off, one finger belongs to object controls.
        if drawingPolicy == .anyInput,
           touches.count == 1,
           touches.contains(where: { $0.type == .direct }) {
            return super.hitTest(point, with: event)
        }

        // Direct fingers and pointer/trackpad input belong to the object layer
        // beneath us. UIScrollView's ancestor recognizers still receive the
        // same touches for normal page pan and pinch-to-zoom.
        return nil
    }
}
