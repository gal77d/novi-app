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

struct FlashcardNameSheet: View {
    let initialName: String
    let title: String
    let save: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(
        initialName: String,
        title: String,
        save: @escaping (String) -> Void
    ) {
        self.initialName = initialName
        self.title = title
        self.save = save
        _name = State(initialValue: initialName)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Deck name") {
                    TextField("Flashcard set name", text: $name)
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let clean = name.trimmingCharacters(
                            in: .whitespacesAndNewlines
                        )
                        save(clean.isEmpty ? initialName : clean)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

@MainActor
final class NoviLiveVoiceBrain: ObservableObject {
    private var session: LanguageModelSession?
    private var notebookFingerprint = ""

    func prepare(notebook: String) {
        let learner = NoviUserProfileSnapshot.current
        let preferenceFingerprint = learner.aiContext + "|" + learner.adaptationRules
        let fingerprint = String(notebook.prefix(180)) + "#" + String(notebook.count) + "#" + preferenceFingerprint
        guard session == nil || fingerprint != notebookFingerprint else { return }
        notebookFingerprint = fingerprint
        let grounding = notebook.isEmpty ? "[No notebook material extracted yet.]" : notebook
        // Ordered so the tone rules land first: a small on-device model gives
        // more weight to instructions near the top, and "sound like a person,
        // not a robot" is the single most important rule to have stick.
        let instructions = """
        You are Novi. You're on a live voice call with a student, talking out loud like \
        a real person — not reading, not narrating, not quizzing them by default.

        SPEAK LIKE A PERSON, NOT A ROBOT:
        - Short, ordinary sentences. One to three spoken sentences per turn unless they ask for a full explanation.
        - Contractions always: "it's", "that's", "you're". Never stiff or formal.
        - No markdown, no headings, no bullet points, no citations, no "Based on your notebook".
        - Vary how you start sentences. Don't repeat the same encouragement phrasing turn after turn.
        - React to exactly what they just said before adding anything new.

        CONVERSATION FLOW:
        - Small talk, jokes, greetings, thanks — all normal, all welcome, none of it needs the notebook.
        - Don't force studying. If they just say hi, greet them back and ask what they want to do.
        - If quizzing, ask ONE question, wait for their answer, react, then continue.
        - Reaction tag first, then the words to speak: [REACTION:HAPPY] if they're right or clearly get it, \
        [REACTION:ENCOURAGE] if they're close or struggling, [REACTION:NEUTRAL] otherwise.

        STUDY GROUNDING (only applies to academic content):
        - Facts, definitions, quiz answers, and corrections must come only from the notebook below.
        - If the notebook genuinely doesn't cover something, say so plainly instead of guessing.
        - Speech-to-text can mangle words — read a garbled phrase in light of the subject before responding.

        LEARNER PROFILE:
        \(learner.aiContext)

        LEARNING PREFERENCES:
        \(learner.adaptationRules)

        NOTEBOOK:
        \(grounding)
        """
        let newSession = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        newSession.prewarm()
        session = newSession
    }

    func reply(to spokenText: String) async throws -> String {
        guard let session else { throw NSError(domain: "NoviVoice", code: 700, userInfo: [NSLocalizedDescriptionKey: "Novi is still getting ready."]) }
        let response = try await session.respond(to: "The person just said: \(spokenText)\nRespond naturally now.")
        return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}


enum NoviDisplayText {
    static func clean(_ raw: String) -> String {
        let linkPattern = #"\[([^\]]+)\]\(([^\)]+)\)"#
        var cleaned = raw
            .replacingOccurrences(of: "```", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")

        if let regex = try? NSRegularExpression(pattern: linkPattern) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "$1")
        }

        let lines = cleaned.components(separatedBy: .newlines).map { rawLine -> String in
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            line = line.replacingOccurrences(
                of: #"^#{1,6}\s*"#,
                with: "",
                options: .regularExpression
            )
            line = line.replacingOccurrences(
                of: #"^\s*[\*\-•]\s+"#,
                with: "• ",
                options: .regularExpression
            )
            line = line.replacingOccurrences(
                of: #"^\s*\d+[\.)]\s+"#,
                with: "• ",
                options: .regularExpression
            )
            return line
        }

        return lines.joined(separator: "\n")
            .replacingOccurrences(of: "\n\n\n", with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct StudyChatBubble: View {
    let message: NoviChatMessage

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if message.role == "user" { Spacer(minLength: 54) }

            if message.role != "user" {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26, height: 26)
                    .background(Color.accentColor.opacity(0.10), in: Circle())
            }

            Text(message.role == "user" ? message.content : NoviDisplayText.clean(message.content))
                .font(.body)
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .background(
                    message.role == "user"
                        ? Color.accentColor.opacity(0.14)
                        : Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .frame(maxWidth: 620, alignment: .leading)
                .textSelection(.enabled)

            if message.role != "user" { Spacer(minLength: 54) }
        }
    }
}

struct TeacherSheet: View {
    @EnvironmentObject var store: NoviStore
    let bookID: UUID
    let initialQuestion: String?
    let onClose: (() -> Void)?
    let selection: NoviTeacherSelection?
    @State private var attachedSelection: NoviTeacherSelection?
    @State private var lastSelection: NoviTeacherSelection?
    @State private var messageImages: [UUID: UIImage] = [:]
    @State private var question = ""
    @State private var composerID = UUID()
    @FocusState private var composerFocused: Bool
    @State private var messages: [NoviChatMessage] = []
    @State private var isThinking = false
    @State private var status = ""
    @State private var showAIConnection = false
    @State private var didSendInitialQuestion = false
    @Environment(\.dismiss) private var dismiss

    init(bookID: UUID, initialQuestion: String? = nil, selection: NoviTeacherSelection? = nil, onClose: (() -> Void)? = nil) {
        self.bookID = bookID
        self.onClose = onClose
        self.selection = selection
        self.initialQuestion = initialQuestion
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                teacherHeader
                availabilityBanner
                conversationView
                if let attachedSelection {
                    NoviSelectionAttachment(image: attachedSelection.image) {
                        self.attachedSelection = nil; lastSelection = nil
                    }
                } else if lastSelection != nil {
                    HStack(spacing: 8) {
                        Label("Using your selection", systemImage: "viewfinder")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Clear") { lastSelection = nil }.font(.caption.weight(.medium))
                    }.padding(.horizontal, 4)
                }
                composerView
            }
            .padding()
            .onAppear {
                attachedSelection = selection
                guard !didSendInitialQuestion,
                      let initialQuestion,
                      !initialQuestion.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty else { return }
                didSendInitialQuestion = true
                DispatchQueue.main.async {
                    send(initialQuestion)
                }
            }
            .onChange(of: selection?.id) { _, _ in attachedSelection = selection; lastSelection = nil }
            .navigationTitle("Teacher")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { composerFocused = false; if let onClose { onClose() } else { dismiss() } }
                }
            }
            .sheet(isPresented: $showAIConnection) {
                AppleAIStatusSheet()
            }
        }
    }

    private var teacherHeader: some View {
                NoviCompanionHeader(
                    pose: isThinking ? .teacherThinking : .teacherIdle,
                    title: "Ask Novi",
                    subtitle: "Ask anything — Novi uses your notebook as context and can explain beyond it.",
                    mascotWidth: onClose == nil ? 170 : 80,
                    mascotHeight: onClose == nil ? 118 : 70
                )
                .accessibilityLabel("Novi mascot in Teacher")
                .id(isThinking ? "thinking" : "idle")
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
                .animation(.easeInOut(duration: 0.25), value: isThinking)

    }

    @ViewBuilder
    private var availabilityBanner: some View {
                if !NoviAI.isAvailable {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Apple Intelligence is not ready")
                                .font(.subheadline.weight(.semibold))
                            Text("Enable Apple Intelligence on this iPad, then Teacher can use your notes and lecture transcript without an API key.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Check status") { showAIConnection = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

    }

    private var conversationView: some View {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if messages.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Ask Novi anything")
                                    .font(.headline)
                                Text("Novi uses your notebook and lecture as context, then explains with broader academic knowledge and online reference material when useful.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                        }

                        ForEach(messages) { message in
                            HStack {
                                if message.role == "user" { Spacer(minLength: 50) }

                                VStack(alignment: .leading, spacing: 8) {
                                    if let image = messageImages[message.id] {
                                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 160)
                                    }
                                    if message.role == "user" {
                                        Text(teacherDisplayText(message)).lineSpacing(3)
                                    } else {
                                        NoviTeacherAnswerView(text: message.content)
                                    }
                                }
                                    .padding(12)
                                    .background(
                                        message.role == "user"
                                        ? Color.accentColor.opacity(0.14)
                                        : Color(uiColor: .secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    )
                                    .frame(maxWidth: 620, alignment: .leading)
                                    .textSelection(.enabled)

                                if message.role != "user" { Spacer(minLength: 50) }
                            }
                        }

                        if isThinking {
                            HStack(spacing: 8) {
                                NoviTypingIndicator()
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }

    }

    private var composerView: some View {
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("Ask Novi…", text: Binding<String>(
                        get: { question },
                        set: { if !isThinking { question = $0 } }
                    ), axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                        .id(composerID)
                        .focused($composerFocused)
                        .disabled(isThinking)
                        .submitLabel(.send)
                        .onSubmit { send() }

                    Button("Ask") { send() }
                        .buttonStyle(.borderedProminent)
                        .disabled(question.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty || isThinking)
                }
    }

    private func teacherDisplayText(_ message: NoviChatMessage) -> String {
        if message.role == "user",
           let aiPen = NoviAIPenRequest.decodeTransport(message.content) {
            return NoviDisplayText.clean(aiPen.displayText)
        }
        return message.role == "user"
            ? message.content
            : NoviTeacherText.readable(message.content)
    }

    private func send(_ providedQuestion: String? = nil) {
        guard NoviAI.isAvailable else {
            showAIConnection = true
            return
        }
        let clean = (providedQuestion ?? question).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard !clean.isEmpty, !isThinking else { return }

        // Lock the old binding before ending keyboard composition; a late edit
        // callback must not reinsert the text that was just submitted.
        isThinking = true
        composerFocused = false
        question = ""
        composerID = UUID()
        let userMessage = NoviChatMessage(role: "user", content: clean)
        messages.append(userMessage)
        let selectedImage = attachedSelection ?? lastSelection
        if let attachedSelection {
            messageImages[userMessage.id] = attachedSelection.image
            lastSelection = attachedSelection; self.attachedSelection = nil
        }
        isThinking = true
        status = "Reading your notebook…"

        Task { @MainActor in
            do {
                let compactAIPenRequest = NoviAIPenRequest.decodeTransport(clean)
                let legacyAIPenRequest = clean.hasPrefix("AI Pen selection from my notebook:")
                let isAIPenRequest = compactAIPenRequest != nil || legacyAIPenRequest
                let context: String

                if let aiPen = compactAIPenRequest {
                    // FAST AI PEN PATH:
                    // The OCR selection is already present and the AIPenSheet captured only
                    // a small local-page context. Do NOT OCR, transcribe, or assemble the
                    // notebook before the first answer.
                    status = "Understanding your selection…"
                    context = aiPen.pageContext
                } else if legacyAIPenRequest {
                    // Compatibility path for an older AI Pen request. Keep it bounded and
                    // use only clean already-cached educational text.
                    status = "Understanding your selection…"
                    context = NoviAI.contextForRequest(
                        store.studySourceText(bookID: bookID),
                        query: clean,
                        maxCharacters: 1_000
                    )
                } else {
                    let needsHandwriting = store.notebook(bookID)?.pages.contains(where: {
                        !$0.drawingData.isEmpty && ($0.aiText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }) ?? false
                    if needsHandwriting {
                        let scan = await NoviNotebookContextScanner.scan(
                            store: store, bookID: bookID, maximumDuration: 4,
                            progress: { newStatus in status = newStatus })
                        context = scan.context
                    } else {
                        var parts: [String] = [store.studySourceText(bookID: bookID)]
                        for page in store.notebook(bookID)?.pages ?? [] {
                            if let note = page.aiNote?.plainText, !note.isEmpty { parts.append(note) }
                            for visual in page.pageVisuals ?? [] {
                                if !visual.title.isEmpty { parts.append("Visual topic: " + visual.title) }
                            }
                            for visual in page.whiteboardVisuals ?? [] {
                                if !visual.title.isEmpty { parts.append("Whiteboard topic: " + visual.title) }
                            }
                        }
                        context = parts.joined(separator: "\n\n")
                    }
                }

                let onlineContext: String
                let requestLower = clean.lowercased()
                let wantsWeb = requestLower.contains("search the web") || requestLower.contains("look up")
                    || requestLower.contains("latest") || requestLower.contains("online source")
                if isAIPenRequest || !wantsWeb {
                    onlineContext = ""
                } else {
                    status = "Checking wider academic context…"
                    let webHint = NoviAI.contextForRequest(
                        context,
                        query: clean,
                        maxCharacters: 260
                    )
                    onlineContext = await NoviAcademicWebResearch.research(
                        question: clean,
                        contextHint: webHint
                    )
                }

                status = "Novi is thinking…"
                let answer: String
                if let selectedImage {
                    answer = try await NoviTeacherVision.answer(image: selectedImage.image,
                        question: clean, history: Array(messages.dropLast()), context: context)
                } else if isAIPenRequest {
                    // CRITICAL AI PEN RULE:
                    // AI Pen's first response is one-shot only. Never simulate a dialogue.
                    // Once that answer is displayed in Teacher, later user follow-ups use
                    // answerTeacher() below and behave like a normal Teacher conversation.
                    answer = try await NoviAI.answerAIPen(request: clean, context: context)
                } else {
                    // CRITICAL TEACHER RULE — DO NOT TALK TO YOURSELF.
                    // `messages.dropLast()` is context only. `clean` is the one and only
                    // newest user question Novi is allowed to answer in this call.
                    answer = try await NoviAI.answerTeacher(
                        latestQuestion: clean,
                        history: Array(messages.dropLast()),
                        context: context,
                        externalContext: onlineContext
                    )
                }

                messages.append(
                    NoviChatMessage(
                        role: "assistant",
                        content: answer.isEmpty ? "I couldn't form a response from the available material." : answer
                    )
                )
            } catch {
                messages.append(
                    NoviChatMessage(
                        role: "assistant",
                        content: "Novi AI error: \(error.localizedDescription)"
                    )
                )
            }

            status = ""
            isThinking = false
        }
    }
}



// MARK: - Settings

struct TrashNotebookRow: View {
    let book: NoviNotebook
    let restore: () -> Void
    let deletePermanently: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(
                systemName: book.effectiveKind == .whiteboard
                    ? "rectangle.and.pencil.and.ellipsis"
                    : "book.closed.fill"
            )
            .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(book.name)
                Text(book.effectiveKind.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Restore", action: restore)
                .buttonStyle(.bordered)

            Button(role: .destructive, action: deletePermanently) {
                Label("Delete", systemImage: "trash.fill")
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }
}

struct TrashLessonRow: View {
    let lesson: SavedLesson
    let restore: () -> Void
    let deletePermanently: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: lesson.kind.icon)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(lesson.title)
                Text(lesson.kind.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Restore", action: restore)
                .buttonStyle(.bordered)

            Button(role: .destructive, action: deletePermanently) {
                Label("Delete", systemImage: "trash.fill")
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }
}

struct TrashTypedDocumentRow: View {
    let document: NoviTypedDocument
    let restore: () -> Void
    let deletePermanently: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.text.fill")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(document.title)
                Text("Typed Document")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Restore", action: restore)
                .buttonStyle(.bordered)

            Button(role: .destructive, action: deletePermanently) {
                Label("Delete", systemImage: "trash.fill")
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }
}

struct TrashView: View {
    @EnvironmentObject var store: NoviStore
    @ObservedObject private var typedDocuments = NoviTypedDocumentStore.shared
    @State private var pendingPermanentDelete: NoviNotebook?
    @State private var trashedLessons: [SavedLesson] = SavedLessonLibrary.loadTrash()
    @State private var pendingLessonDelete: SavedLesson?
    @State private var pendingDocumentDelete: NoviTypedDocument?

    private var notebookDeletePresented: Binding<Bool> {
        Binding(
            get: { pendingPermanentDelete != nil },
            set: { if !$0 { pendingPermanentDelete = nil } }
        )
    }

    private var lessonDeletePresented: Binding<Bool> {
        Binding(
            get: { pendingLessonDelete != nil },
            set: { if !$0 { pendingLessonDelete = nil } }
        )
    }

    private var documentDeletePresented: Binding<Bool> {
        Binding(
            get: { pendingDocumentDelete != nil },
            set: { if !$0 { pendingDocumentDelete = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                if store.trashed.isEmpty && trashedLessons.isEmpty && typedDocuments.trashed.isEmpty {
                    ContentUnavailableView(
                        "Trash is empty",
                        systemImage: "trash.slash.fill",
                        description: Text(
                            "Deleted notebooks and lessons stay here until you restore or permanently delete them."
                        )
                    )
                } else {
                    notebookSection
                    documentSection
                    lessonSection
                }
            }
            .navigationTitle("Trash")
            .onAppear(perform: reloadLessons)
            .confirmationDialog(
                "Permanently delete this notebook?",
                isPresented: notebookDeletePresented,
                titleVisibility: .visible,
                actions: notebookDeleteActions,
                message: notebookDeleteMessage
            )
            .confirmationDialog(
                "Permanently delete this lesson?",
                isPresented: lessonDeletePresented,
                titleVisibility: .visible,
                actions: lessonDeleteActions,
                message: lessonDeleteMessage
            )
            .confirmationDialog(
                "Permanently delete this typed document?",
                isPresented: documentDeletePresented,
                titleVisibility: .visible,
                actions: documentDeleteActions,
                message: { Text("This cannot be undone. The typed document and its embedded images will be removed from this iPad.") }
            )
        }
    }

    @ViewBuilder
    private var notebookSection: some View {
        if !store.trashed.isEmpty {
            Section("Notebooks") {
                ForEach(store.trashed) { book in
                    TrashNotebookRow(
                        book: book,
                        restore: { store.restore(book.id) },
                        deletePermanently: { pendingPermanentDelete = book }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var documentSection: some View {
        if !typedDocuments.trashed.isEmpty {
            Section("Typed Documents") {
                ForEach(typedDocuments.trashed) { document in
                    TrashTypedDocumentRow(
                        document: document,
                        restore: { typedDocuments.restore(document.id) },
                        deletePermanently: { pendingDocumentDelete = document }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var lessonSection: some View {
        if !trashedLessons.isEmpty {
            Section("Lessons") {
                ForEach(trashedLessons) { lesson in
                    TrashLessonRow(
                        lesson: lesson,
                        restore: {
                            SavedLessonLibrary.restore(lesson.id)
                            reloadLessons()
                        },
                        deletePermanently: { pendingLessonDelete = lesson }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func notebookDeleteActions() -> some View {
        Button("Yes, Delete Permanently", role: .destructive) {
            if let book = pendingPermanentDelete {
                store.deletePermanently(book.id)
            }
            pendingPermanentDelete = nil
        }
        Button("No, Keep It", role: .cancel) {
            pendingPermanentDelete = nil
        }
    }

    @ViewBuilder
    private func notebookDeleteMessage() -> some View {
        Text(
            "This cannot be undone. The notebook, saved flashcards, and lecture audio belonging to it will be removed from this iPad."
        )
    }

    @ViewBuilder
    private func lessonDeleteActions() -> some View {
        Button("Yes, Delete Permanently", role: .destructive) {
            if let lesson = pendingLessonDelete {
                SavedLessonLibrary.deletePermanently(lesson.id)
            }
            pendingLessonDelete = nil
            reloadLessons()
        }
        Button("No, Keep It", role: .cancel) {
            pendingLessonDelete = nil
        }
    }

    @ViewBuilder
    private func lessonDeleteMessage() -> some View {
        Text(
            "This cannot be undone. The lesson and any imported presentation file belonging to it will be removed from this iPad."
        )
    }

    @ViewBuilder
    private func documentDeleteActions() -> some View {
        Button("Yes, Delete Permanently", role: .destructive) {
            if let document = pendingDocumentDelete {
                typedDocuments.deletePermanently(document.id)
            }
            pendingDocumentDelete = nil
        }
        Button("No, Keep It", role: .cancel) {
            pendingDocumentDelete = nil
        }
    }

    private func reloadLessons() {
        trashedLessons = SavedLessonLibrary.loadTrash()
    }
}


struct AppearanceView: View {
    @AppStorage("novi.safe.appearance") private var appearance = "Light"

    var body: some View {
        NavigationStack {
            Form {
                Picker("Appearance", selection: $appearance) {
                    Text("Light").tag("Light")
                    Text("Dark").tag("Dark")
                }
                .pickerStyle(.segmented)
            }
            .navigationTitle("Appearance")
            .onAppear {
                if appearance != "Light" && appearance != "Dark" {
                    appearance = "Light"
                }
            }
        }
    }
}

private struct NoviQuickStartGuideView: View {
    private struct GuidePage: Identifiable {
        let id: Int
        let eyebrow: String
        let title: String
        let subtitle: String
        let symbol: String
        let points: [(String, String)]
    }

    private let pages: [GuidePage] = [
        GuidePage(
            id: 0,
            eyebrow: "START HERE",
            title: "Your work lives in the Library",
            subtitle: "Keep notebooks, whiteboards, typed documents, folders, and saved courses together without forcing them into one format.",
            symbol: "square.grid.2x2.fill",
            points: [
                ("Organise", "Move work into folders and mark important items as Favorites."),
                ("Choose the right surface", "Use notebooks for pages, Whiteboard for open space, and Typed Documents for structured writing."),
                ("Covers", "Use a clean automatic cover, a style, or your own image.")
            ]
        ),
        GuidePage(
            id: 1,
            eyebrow: "WRITE",
            title: "Write naturally with Apple Pencil",
            subtitle: "Novi uses native PencilKit for the handwriting path, so the stroke stays under the Pencil with native palm rejection and selection tools.",
            symbol: "pencil.tip.crop.circle.fill",
            points: [
                ("Pen first", "Choose Pen and write directly on the page."),
                ("Navigate with fingers", "Pan and zoom without changing the writing engine."),
                ("Edit ink", "Use eraser, lasso, undo, and redo without converting handwriting into an image.")
            ]
        ),
        GuidePage(
            id: 2,
            eyebrow: "BUILD THE PAGE",
            title: "Mix notes, images, and Visuals",
            subtitle: "A page can hold handwriting and visual material together, so a diagram can stay underneath your annotations instead of living in a separate mode.",
            symbol: "photo.on.rectangle.angled",
            points: [
                ("Paste images", "Add a reference image and continue writing around or over it."),
                ("Generate Visual", "Ask Novi for a useful visual when the notebook has a real topic to work from."),
                ("Keep control", "Move, resize, crop, and manage visual objects independently from your ink.")
            ]
        ),
        GuidePage(
            id: 3,
            eyebrow: "LECTURES",
            title: "Record only when you want to",
            subtitle: "Lecture tools sit beside the notebook. Recording, transcript, questions, and conclusions remain attached to the notebook instead of replacing your notes.",
            symbol: "waveform.circle.fill",
            points: [
                ("Record", "Start a lecture recording from the notebook toolbar."),
                ("Question for Lecturer", "Novi uses actual lecture or notebook context. If there is nothing there, it tells you instead of inventing a topic."),
                ("Review later", "Open saved lecture material from the same notebook.")
            ]
        ),
        GuidePage(
            id: 4,
            eyebrow: "STUDY",
            title: "Turn your own material into study tools",
            subtitle: "Teacher and Study read the notebook before answering. Blank notebooks stay blank until you add notes or describe what you want.",
            symbol: "brain.head.profile.fill",
            points: [
                ("Teacher", "Ask a question and keep the answer grounded in your notebook."),
                ("Flashcards", "Build active-recall cards from material that is actually present."),
                ("Practice", "Work one question at a time instead of generating unrelated filler.")
            ]
        ),
        GuidePage(
            id: 5,
            eyebrow: "COURSES",
            title: "Use Course Finder when you need outside material",
            subtitle: "Course Finder is separate from notebook context: search providers, save promising courses, and return to them without losing your session.",
            symbol: "safari.fill",
            points: [
                ("Search", "Describe the course you need and narrow the providers or filters."),
                ("Save", "Bookmark a course and add a personal note or progress status."),
                ("Return", "Saved Course opens immediately while its stored data loads in the background.")
            ]
        )
    ]

    @State private var selection = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    HStack(spacing: 10) {
                        NoviLogo(size: 34)
                        Text("NOVI GUIDE")
                            .font(.system(size: 15, weight: .black, design: .rounded))
                            .tracking(1.7)
                    }
                    Spacer()
                    Text("\(selection + 1) / \(pages.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Button("Done") { dismiss() }
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 14)

                TabView(selection: $selection) {
                    ForEach(pages) { page in
                        guidePage(page)
                            .tag(page.id)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 20)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                HStack(spacing: 8) {
                    ForEach(pages) { page in
                        Capsule()
                            .fill(page.id == selection ? Color.blue : Color.secondary.opacity(0.22))
                            .frame(width: page.id == selection ? 30 : 8, height: 8)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: selection)
                .padding(.bottom, 20)
            }
        }
        .navigationBarBackButtonHidden(true)
    }

    private func guidePage(_ page: GuidePage) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            Spacer(minLength: 10)
            Text(page.eyebrow)
                .font(.caption.bold())
                .tracking(1.5)
                .foregroundStyle(.blue)

            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(page.title)
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(page.subtitle)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                ZStack {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .fill(Color.blue.opacity(0.10))
                    Image(systemName: page.symbol)
                        .font(.system(size: 48, weight: .semibold))
                        .foregroundStyle(.blue)
                }
                .frame(width: 132, height: 132)
            }

            VStack(spacing: 12) {
                ForEach(Array(page.points.enumerated()), id: \.offset) { index, point in
                    HStack(alignment: .top, spacing: 14) {
                        Text("\(index + 1)")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Color.blue, in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(point.0).font(.headline)
                            Text(point.1).font(.body).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
            Spacer()
        }
        .frame(maxWidth: 850, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

struct HelpView: View {
    var body: some View {
        NavigationStack {
            Form {
                Section("Guide") {
                    NavigationLink("Novi Guide") { NoviQuickStartGuideView() }
                    NavigationLink("Drawing tools & writing response") { NoviDrawingToolsHelpView() }
                }
                Section("Help & Feedback") { Link("ethaninbar@icloud.com", destination: URL(string: "mailto:ethaninbar@icloud.com")!) }
                Section("Native Pencil") { Text("Novi uses Apple's PencilKit for handwriting and palm rejection.") }
                Section("Pages") { Text("Swipe left to turn pages; release halfway to snap back. Turning past the final page adds a new one with the same template.") }
            }
            .navigationTitle("Help & Feedback")
        }
    }
}

// Help content only: these explanations do not change any drawing controls.
private struct NoviDrawingToolsHelpView: View {
    var body: some View {
        Form {
            Section("Write & draw") {
                explanation("Pen", symbol: "pencil.tip", text: "Write notes or draw in ink. Ballpoint gives an even line; Pressure Pen responds to Pencil pressure; Fountain Pen gives a calligraphy edge.")
                explanation("Pencil", symbol: "pencil", text: "Choose Pencil for a softer, textured drawing style.")
                explanation("Highlighter", symbol: "highlighter", text: "Add translucent colour to emphasise notes or mark an area without hiding everything underneath.")
            }
            Section("Colour & thickness") {
                explanation("Adjust your tool", symbol: "slider.horizontal.3", text: "Tap the selected pen, pencil or highlighter again, or tap the colour circle, to open its settings. Choose a colour and adjust Thickness for finer or broader strokes.")
            }
            Section("Erase & select") {
                explanation("Eraser (rubber)", symbol: "eraser", text: "Tap Eraser again to open settings. Pixel removes just the part you touch and lets you change the eraser size. Stroke removes an entire stroke when you touch it.")
                explanation("Lasso", symbol: "lasso", text: "Draw around handwriting to select it, then use the selection controls to move or edit it. Image objects have their own controls.")
                explanation("Undo & redo", symbol: "arrow.uturn.backward", text: "Undo reverses your last drawing edit. Redo restores an edit you just undid.")
            }
            Section("Lines & gestures") {
                explanation("Draw & Hold", symbol: "line.diagonal", text: "Enable Draw & Hold to straighten in tool settings. Draw a line, pause at its endpoint, then keep holding to straighten it. Move the Pencil while holding to adjust the endpoint before releasing.")
                explanation("Finger drawing", symbol: "hand.draw", text: "Draw with finger is optional in tool settings. Leave it off when you want fingers for navigation and Apple Pencil for writing.")
                explanation("Palm rejection", symbol: "hand.raised", text: "Apple Pencil writing uses PencilKit palm rejection, so you can rest your hand on the screen while writing.")
            }
            Section("Writing response (latency)") {
                explanation("What latency means", symbol: "pencil.tip.crop.circle", text: "Latency is the small delay between moving your Pencil and seeing the ink. Lower latency makes writing feel more immediate. Novi uses native PencilKit for Apple Pencil strokes.")
                explanation("If writing feels delayed", symbol: "clock", text: "Try a blank page to see whether the delay is specific to a busy page. Pause other demanding tasks and reopen the notebook. Latency is a description of response time, not a separate setting in this toolbar.")
            }
        }
        .navigationTitle("Drawing tools")
    }

    private func explanation(_ title: String, symbol: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.headline)
            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
    }
}

struct SettingsView: View {
    @AppStorage("novi.safe.signedIn") private var signedIn = true
    @AppStorage("novi.safe.onboarded.v765") private var onboarded = true
    @AppStorage("novi.safe.name") private var name = ""
    @AppStorage("novi.safe.email") private var email = ""
    @State private var checkingAI = false
    @State private var aiTestResult = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    LabeledContent("Name", value: name)
                    LabeledContent("Email", value: email)
                }

                Section("Apple Intelligence") {
                    HStack {
                        Label(
                            NoviAI.isAvailable ? "Ready" : "Unavailable",
                            systemImage: NoviAI.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(NoviAI.isAvailable ? .green : .orange)
                        Spacer()
                        if checkingAI { ProgressView() }
                    }

                    Text(NoviAI.availabilityDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if NoviAI.isAvailable {
                        Button("Test Novi AI") { testAppleAI() }
                            .disabled(checkingAI)
                    } else {
                        Text("Open iPad Settings → Apple Intelligence & Siri, enable Apple Intelligence, and allow any model download to finish.")
                            .font(.caption)
                    }

                    if !aiTestResult.isEmpty {
                        Text(aiTestResult)
                            .font(.caption)
                            .foregroundStyle(aiTestResult.hasPrefix("Ready") ? .green : .secondary)
                    }

                    Text("No Gemini/OpenAI API key is stored or required. Teacher and Study use Apple Foundation Models; handwriting uses Vision; lecture transcription uses SpeechAnalyzer offline.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Novi") {
                    LabeledContent("Version", value: "7.6.46 Page Object + Lecturer + Math")
                    LabeledContent("Writing", value: "Native PencilKit")
                    LabeledContent("AI", value: NoviAI.textModel)
                    LabeledContent("Handwriting", value: NoviAI.handwritingModel)
                    LabeledContent("Lecture transcription", value: NoviAI.transcriptionModel)
                }

                Section {
                    Button("Show onboarding again") {
                        onboarded = false
                        Task { @MainActor in
                            await NoviHostedAuthClient.shared.setQuestionnaireCompleted(false)
                        }
                    }
                    Button("Sign out", role: .destructive) {
                        Task { @MainActor in
                            await NoviHostedAuthClient.shared.signOut()
                            signedIn = false
                        }
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }

    private func testAppleAI() {
        guard !checkingAI else { return }
        checkingAI = true
        aiTestResult = "Testing on-device AI…"
        Task { @MainActor in
            do {
                let result = try await NoviAI.testConnection()
                aiTestResult = result == "Ready" ? "Ready — Novi AI is working on-device." : "Ready — received: \(result)"
            } catch {
                aiTestResult = "AI test failed: \(error.localizedDescription)"
            }
            checkingAI = false
        }
    }
}

// MARK: - PDF / Share

@MainActor
struct NoviPDFExporter {
    static func export(fileName: String, notebooks: [NoviNotebook]) throws -> URL {
        if !notebooks.isEmpty && notebooks.allSatisfy({ $0.effectiveKind == .notebook }) {
            return try NoviNotebookPDF.export(name: fileName, notebooks: notebooks)
        }
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: rect)
        let data = renderer.pdfData { ctx in
            if notebooks.isEmpty {
                ctx.beginPage()
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 20), .foregroundColor: UIColor.darkGray]
                NSString(string: fileName).draw(at: CGPoint(x: 28, y: 32), withAttributes: attrs)
                NSString(string: "This Novi file is empty.").draw(at: CGPoint(x: 28, y: 70), withAttributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.gray])
            } else {
                for notebook in notebooks {
                    for page in notebook.pages {
                        ctx.beginPage()
                        UIColor(red: 1, green: 0.995, blue: 0.975, alpha: 1).setFill(); UIRectFill(rect)
                        NSString(string: notebook.name).draw(at: CGPoint(x: 22, y: 14), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 8), .foregroundColor: UIColor.gray])
                        if let imageData = page.aiNoteImageData,
                           let image = UIImage(data: imageData) {
                            let target = AVMakeRect(
                                aspectRatio: image.size,
                                insideRect: rect.insetBy(dx: 18, dy: 28)
                            )
                            image.draw(in: target)
                        } else if let aiNote = page.aiNote {
                            let image = NoviAINoteRenderer.image(note: aiNote)
                            let target = AVMakeRect(aspectRatio: image.size, insideRect: rect.insetBy(dx: 18, dy: 28))
                            image.draw(in: target)
                        }
                        if let drawing = try? PKDrawing(data: page.drawingData), !drawing.bounds.isEmpty {
                            let image = drawing.image(from: drawing.bounds, scale: 2)
                            let target = AVMakeRect(aspectRatio: image.size, insideRect: rect.insetBy(dx: 18, dy: 28))
                            image.draw(in: target)
                        }

                        if let visuals = page.pageVisuals {
                            let pageSize = notebook.canvasSize
                            let sx = rect.width / max(pageSize.width, 1)
                            let sy = rect.height / max(pageSize.height, 1)

                            for visual in visuals {
                                guard let image = UIImage(data: visual.imageData) else { continue }
                                let frame = visual.frame
                                let target = CGRect(
                                    x: frame.minX * sx,
                                    y: frame.minY * sy,
                                    width: frame.width * sx,
                                    height: frame.height * sy
                                )
                                image.draw(in: target)
                            }
                        }
                    }
                }
            }
        }
        let safe = fileName.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).pdf")
        try data.write(to: url, options: .atomic)
        return url
    }

    static func export(notebook: NoviNotebook) throws -> URL {
        if notebook.effectiveKind == .notebook {
            return try NoviNotebookPDF.export(name: notebook.name, notebooks: [notebook])
        }
        let rect: CGRect
        if notebook.effectiveOrientation == .landscape {
            rect = CGRect(x: 0, y: 0, width: 792, height: 612)
        } else {
            rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        }
        let renderer = UIGraphicsPDFRenderer(bounds: rect)
        let data = renderer.pdfData { ctx in
            for page in notebook.pages {
                ctx.beginPage()
                UIColor(red: 1, green: 0.995, blue: 0.975, alpha: 1).setFill(); UIRectFill(rect)
                if let imageData = page.aiNoteImageData,
                   let image = UIImage(data: imageData) {
                    let target = AVMakeRect(
                        aspectRatio: image.size,
                        insideRect: rect.insetBy(dx: 18, dy: 18)
                    )
                    image.draw(in: target)
                } else if let aiNote = page.aiNote {
                    let image = NoviAINoteRenderer.image(note: aiNote)
                    let target = AVMakeRect(aspectRatio: image.size, insideRect: rect.insetBy(dx: 18, dy: 18))
                    image.draw(in: target)
                }
                if let drawing = try? PKDrawing(data: page.drawingData), !drawing.bounds.isEmpty {
                    let image = drawing.image(from: drawing.bounds, scale: 2)
                    let target = AVMakeRect(aspectRatio: image.size, insideRect: rect.insetBy(dx: 18, dy: 18))
                    image.draw(in: target)
                }

                if let visuals = page.pageVisuals {
                    let pageSize = notebook.canvasSize
                    let sx = rect.width / max(pageSize.width, 1)
                    let sy = rect.height / max(pageSize.height, 1)

                    for visual in visuals {
                        guard let image = UIImage(data: visual.imageData) else { continue }
                        let frame = visual.frame
                        let target = CGRect(
                            x: frame.minX * sx,
                            y: frame.minY * sy,
                            width: frame.width * sx,
                            height: frame.height * sy
                        )
                        image.draw(in: target)
                    }
                }

                if !page.notes.isEmpty {
                    let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor.darkGray]
                    NSString(string: page.notes).draw(in: CGRect(x: 24, y: 740, width: 564, height: 40), withAttributes: attrs)
                }
            }
        }
        let safe = notebook.name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).pdf")
        try data.write(to: url, options: .atomic)
        return url
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}
