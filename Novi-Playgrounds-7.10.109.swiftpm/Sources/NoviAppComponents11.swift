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
    @State private var showRecordingSidebar = false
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
            GeometryReader { geometry in
            let sidebarWidth: CGFloat = showRecordingSidebar ? min(360, geometry.size.width * 0.43) : 0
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

                canvas.padding(.leading, sidebarWidth)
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
                .padding(.leading, sidebarWidth)
                .zIndex(950)

                if showRecordingSidebar {
                    HStack(spacing: 0) {
                        NoviRecordingSidebar(recorder: recorder,
                            question: inlineLecturerQuestion,
                            generatingQuestion: generatingLecturerQuestion,
                            generatingSummary: generatingLectureConclusion,
                            onClose: { showRecordingSidebar = false },
                            onQuestion: generateRealLecturerQuestion,
                            onSummary: generateLiveConclusion,
                            onSaveQuestion: { if let q = inlineLecturerQuestion { recorder.saveLecturerQuestion(q) } })
                            .frame(width: sidebarWidth)
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 82)
                    .zIndex(960)
                }
            }
            .onChange(of: recorder.isRecording) { _, recording in
                if recording { showRecordingSidebar = true }
            }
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
                            recorder.isRecording ? "Recording" : "Record",
                            systemImage: "mic.fill",
                            width: usableWidth * 0.155,
                            highlight: recorder.isRecording ? .red : .blue
                        ) {
                            if recorder.isRecording {
                                showRecordingSidebar.toggle()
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
                HStack {
                    Spacer()
                    Button { showRecordingSidebar.toggle() } label: {
                        Image(systemName: "text.bubble")
                    }.accessibilityLabel("Show or hide live transcript")
                    Divider().frame(height: 24)
                    Button { toggleRecording() } label: {
                        Image(systemName: "stop.fill").foregroundStyle(.white)
                            .padding(10).background(.red, in: RoundedRectangle(cornerRadius: 10))
                    }.accessibilityLabel("Stop and save recording")
                    Text(recorder.elapsedText).monospacedDigit().foregroundStyle(.red)
                }
                .font(.headline).fixedSize(horizontal: true, vertical: false)
                .padding(12).background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 18))
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .zIndex(1000)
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

        // Recover from audio only when live speech has not supplied enough material.
        // A healthy live transcript can go straight to question generation.
        if NoviQuestionChecks.window(live).split(whereSeparator: { $0.isWhitespace }).count < 30,
           let snapshotName = recorder.makeAISnapshot() {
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
        guard NoviQuestionChecks.window(questionContext).split(whereSeparator: { $0.isWhitespace }).count >= 30 else {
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
                recorder.saveConclusion(conclusion)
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
