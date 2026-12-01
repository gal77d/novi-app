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

struct TalkWithNoviSheet: View {
    @EnvironmentObject var store: NoviStore
    let bookID: UUID

    @State private var messages: [NoviChatMessage] = []
    @State private var draft = ""
    @State private var preparedContext = ""
    @State private var isThinking = false
    @State private var status = ""
    @State private var showAIConnection = false
    @State private var voiceSetupInProgress = false
    @State private var isMuted = false
    @State private var showVoicePicker = false
    @State private var showTranscript = false
    @State private var responseTask: Task<Void, Never>?
    @StateObject private var voice = NoviStudyVoiceController()
    @StateObject private var voiceBrain = NoviLiveVoiceBrain()
    @Environment(\.dismiss) private var dismiss

    private var notebookName: String {
        store.notebook(bookID)?.name ?? "this notebook"
    }

    @State private var lastReaction: NoviVoiceReaction = .neutral

    private var mascotState: NoviVoiceMascotState {
        if isThinking { return .thinking }
        if voice.isSpeaking { return lastReaction == .happy ? .happy : .speaking }
        if voice.isListening { return .listening }
        if voice.callActive { return .ready }
        return .idle
    }

    private var voiceStatusText: String {
        if isThinking { return "Thinking…" }
        if voice.isSpeaking { return lastReaction == .happy ? "You got it!" : "Novi is talking…" }
        if voice.isListening { return "I'm listening…" }
        return voice.callActive ? "Ready for you" : "Tap Start talking"
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Button {
                        voice.endCall()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 48, height: 48)
                            .background(Color.primary.opacity(0.065), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        showTranscript = true
                    } label: {
                        Image(systemName: "text.bubble.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 48, height: 48)
                            .background(Color.primary.opacity(0.065), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(messages.isEmpty)
                    .opacity(messages.isEmpty ? 0.4 : 1)
                    .accessibilityLabel("Conversation transcript")
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)

                Spacer(minLength: 4)

                NoviVoiceMascotStage(state: mascotState, status: voiceStatusText)
                    .frame(maxWidth: 700, maxHeight: .infinity)
                    .padding(.horizontal, 24)

                VStack(spacing: 5) {
                    Text(voiceStatusText)
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)

                    Text(notebookName)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if voice.isListening && !voice.liveText.isEmpty {
                        Text(voice.liveText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 32)
                            .padding(.top, 8)
                            .transition(.opacity)
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, 22)

                HStack(spacing: 42) {
                    VoiceControlButton(
                        icon: voice.isSpeaking ? "stop.fill" : (isMuted ? "mic.slash.fill" : "mic.fill"),
                        title: voice.isSpeaking ? "Interrupt" : (isMuted ? "Unmute" : "Mute"),
                        destructive: false
                    ) {
                        if voice.isSpeaking {
                            voice.interruptSpeech()
                            return
                        }
                        isMuted.toggle()
                        if isMuted {
                            voice.pauseListeningForResponse()
                        } else if voice.callActive && !voice.isSpeaking && !isThinking {
                            voice.resumeCallListening(contextualStrings: speechContext(from: preparedContext))
                        }
                    }

                    VoiceControlButton(
                        icon: voice.callActive ? "phone.down.fill" : "waveform",
                        title: voice.callActive ? "End" : "Talk",
                        destructive: voice.callActive
                    ) {
                        isMuted = false
                        toggleVoiceCall()
                    }

                    VoiceControlButton(
                        icon: "waveform.badge.mic",
                        title: "Voice",
                        destructive: false
                    ) {
                        showVoicePicker = true
                    }
                }
                .padding(.bottom, 30)
            }
        }
        .sheet(isPresented: $showAIConnection) { AppleAIStatusSheet() }
        .sheet(isPresented: $showTranscript) {
            NavigationStack {
                Group {
                    if messages.isEmpty {
                        ContentUnavailableView(
                            "No conversation yet",
                            systemImage: "text.bubble",
                            description: Text("Your Study with Novi transcript will appear here.")
                        )
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ForEach(messages) { message in
                                    VStack(alignment: message.role == "user" ? .trailing : .leading, spacing: 5) {
                                        StudyChatBubble(message: message)
                                        if message.role == "assistant" {
                                            Button {
                                                voice.speak(message.content) { }
                                            } label: {
                                                Label("Replay", systemImage: "speaker.wave.2.fill")
                                                    .font(.caption.weight(.semibold))
                                            }
                                            .buttonStyle(.borderless)
                                            .padding(.leading, 8)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: message.role == "user" ? .trailing : .leading)
                                }
                            }
                            .padding()
                        }
                    }
                }
                .navigationTitle("Conversation")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showTranscript = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Novi voice", isPresented: $showVoicePicker, titleVisibility: .visible) {
            ForEach(voice.availableVoices) { option in
                Button(option.name) { voice.selectedVoiceIdentifier = option.id }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Choose a temporary on-device voice. The live voice provider stays modular so it can be replaced without changing this screen.")
        }
        .onAppear {
            voice.onUtteranceReady = { text in send(text) }
            if voice.selectedVoiceIdentifier.isEmpty, let best = voice.availableVoices.first {
                voice.selectedVoiceIdentifier = best.id
            }
        }
        .onDisappear {
            responseTask?.cancel()
            responseTask = nil
            voice.endCall()
        }
    }

    private var welcomeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "book.closed.fill")
                    .foregroundStyle(.blue)
                Text("I only use this notebook")
                    .font(.headline)
            }

            Text("Ask Novi to explain something, walk you through a confusing section, quiz you, or talk it through by voice. If the answer is not supported by this notebook, Novi will say so instead of filling it in from somewhere else.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                quickPrompt("Explain the main ideas")
                quickPrompt("Quiz me")
                quickPrompt("What should I review?")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func quickPrompt(_ text: String) -> some View {
        Button(text) { send(text) }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isThinking || voice.callActive)
    }

    private var voiceCallCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(voice.isListening ? Color.red.opacity(0.14) : Color.accentColor.opacity(0.12))
                    .frame(width: 48, height: 48)
                Image(systemName: voice.isSpeaking ? "waveform" : voice.isListening ? "mic.fill" : "phone.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(voice.isListening ? .red : Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(voice.isSpeaking ? "Novi is speaking" : voice.isListening ? "Listening…" : isThinking ? "Novi is thinking…" : "Voice call")
                    .font(.subheadline.weight(.semibold))

                Text(voice.liveText.isEmpty ? voice.status : voice.liveText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            Button(role: .destructive) {
                voice.endCall()
            } label: {
                Image(systemName: "phone.down.fill")
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if voice.isListening && !voice.callActive {
                HStack(spacing: 8) {
                    Circle().fill(.red).frame(width: 7, height: 7)
                    Text(voice.liveText.isEmpty ? "Listening… tap the microphone when you're done." : voice.liveText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 4)
            }

            HStack(alignment: .bottom, spacing: 9) {
                TextField("Ask about this notebook…", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .disabled(voice.callActive)
                    .onSubmit { send() }

                Button {
                    toggleOneShotVoice()
                } label: {
                    Image(systemName: voice.isListening && !voice.callActive ? "stop.fill" : "mic.fill")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.bordered)
                .tint(voice.isListening && !voice.callActive ? .red : .accentColor)
                .disabled(voice.callActive || voiceSetupInProgress || isThinking)
                .accessibilityLabel(voice.isListening ? "Stop voice question" : "Ask by voice")

                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.headline.weight(.bold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isThinking || voice.callActive)
                .accessibilityLabel("Send")
            }
        }
    }

    private func send(_ provided: String? = nil) {
        guard NoviAI.isAvailable else {
            showAIConnection = true
            return
        }

        let clean = (provided ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !isThinking else { return }

        draft = ""
        messages.append(NoviChatMessage(role: "user", content: clean))
        isThinking = true
        voice.markThinking()
        status = preparedContext.isEmpty ? "Reading your notebook…" : "Novi is thinking…"

        // Voice capture must be stopped while Novi answers and speaks.
        if voice.isListening {
            voice.pauseListeningForResponse()
        }

        responseTask?.cancel()
        responseTask = Task { @MainActor in
            do {
                let context = try await ensureContext()
                guard !Task.isCancelled else { return }
                status = "Novi is thinking…"

                // Keep one prewarmed Foundation Models session for the whole call.
                // This preserves conversational memory and avoids rebuilding/re-reading
                // the notebook on every single turn.
                voiceBrain.prepare(notebook: context)
                let answer = try await voiceBrain.reply(to: clean)
                guard !Task.isCancelled else { return }

                let parsed = NoviVoiceReaction.parse(answer)
                lastReaction = parsed.reaction
                let finalAnswer = parsed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "I couldn't find enough in this notebook to answer that."
                    : parsed.text

                messages.append(NoviChatMessage(role: "assistant", content: finalAnswer))
                status = ""
                isThinking = false

                if voice.callActive {
                    voice.speak(finalAnswer) {
                        guard voice.callActive else { return }
                        voice.resumeCallListening(contextualStrings: speechContext(from: preparedContext))
                    }
                }
            } catch {
                guard !Task.isCancelled else {
                    isThinking = false
                    status = ""
                    return
                }
                let errorText = "Novi couldn't answer from this notebook: \(error.localizedDescription)"
                messages.append(NoviChatMessage(role: "assistant", content: errorText))
                status = ""
                isThinking = false

                if voice.callActive {
                    voice.speak(errorText) {
                        guard voice.callActive else { return }
                        voice.resumeCallListening(contextualStrings: speechContext(from: preparedContext))
                    }
                }
            }
        }
    }

    private func ensureContext() async throws -> String {
        if !preparedContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return preparedContext
        }

        let scan = await NoviNotebookContextScanner.scan(
            store: store,
            bookID: bookID,
            maximumDuration: 10,
            progress: { newStatus in status = newStatus }
        )
        guard scan.hasMeaningfulContent else {
            throw NSError(
                domain: "NoviContext",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: NoviNotebookContextScanner.emptyMessage]
            )
        }
        preparedContext = scan.context
        return scan.context
    }

    private func toggleVoiceCall() {
        if voice.callActive {
            responseTask?.cancel()
            responseTask = nil
            isThinking = false
            status = ""
            voice.endCall()
            return
        }
        guard NoviAI.isAvailable else {
            showAIConnection = true
            return
        }
        guard !voiceSetupInProgress else { return }
        voiceSetupInProgress = true
        status = preparedContext.isEmpty ? "Preparing this notebook for voice study…" : "Starting voice call…"

        Task { @MainActor in
            do {
                let context = try await ensureContext()
                voiceBrain.prepare(notebook: context)
                voice.startCall(contextualStrings: speechContext(from: context))
            } catch {
                messages.append(NoviChatMessage(role: "assistant", content: "Novi couldn't start voice study: \(error.localizedDescription)"))
            }
            status = ""
            voiceSetupInProgress = false
        }
    }

    private func toggleOneShotVoice() {
        if voice.isListening {
            voice.finishOneShotAndDeliver()
            return
        }
        guard NoviAI.isAvailable else {
            showAIConnection = true
            return
        }
        guard !voiceSetupInProgress else { return }
        voiceSetupInProgress = true

        Task { @MainActor in
            do {
                let context = try await ensureContext()
                voice.startOneShot(contextualStrings: speechContext(from: context))
            } catch {
                messages.append(NoviChatMessage(role: "assistant", content: "Novi couldn't start the microphone: \(error.localizedDescription)"))
            }
            voiceSetupInProgress = false
        }
    }

    private func speechContext(from text: String) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []

        for raw in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }) {
            let word = String(raw).trimmingCharacters(in: .punctuationCharacters)
            guard word.count >= 4 else { continue }
            let key = word.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            terms.append(word)
            if terms.count >= 60 { break }
        }
        return terms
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
