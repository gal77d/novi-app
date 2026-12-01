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

struct AppleAIStatusSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(
                        NoviAI.isAvailable ? "Novi AI is ready" : "Apple Intelligence is unavailable",
                        systemImage: NoviAI.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(NoviAI.isAvailable ? .green : .orange)

                    Text(NoviAI.availabilityDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("No API key required") {
                    LabeledContent("Teacher & Study", value: NoviAI.textModel)
                    LabeledContent("Handwriting", value: NoviAI.handwritingModel)
                    LabeledContent("Lecture audio", value: NoviAI.transcriptionModel)
                    Text("Novi no longer asks for Gemini or OpenAI credentials. The AI model, handwriting recognition, and lecture transcription use Apple's frameworks on the iPad.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !NoviAI.isAvailable {
                    Section("What to do") {
                        Text("Open iPad Settings → Apple Intelligence & Siri, turn Apple Intelligence on, and let any required model download finish. Then return to Novi and try again.")
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("Novi AI")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

@MainActor
final class LectureRecorder: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var elapsedText = "0:00"
    @Published var latestAITranscript = ""
    @Published var transcriptStatus = "Transcript will appear here while you record."
    @Published var recordingError: String?
    @Published var microphonePermissionDenied = false
    @Published private(set) var pendingLecturerQuestion: String?
    @Published private(set) var pendingConclusion: String?
    @Published private(set) var pendingInterpretation: NoviTranscriptInterpretation?
    private var engineRecorder: NoviEngineRecorder?
    private var reportedCaptureError: String?
    private var isStarting = false
    private var isStopping = false
    private var startedAt: Date?
    private var timer: Timer?
    private var markers: [String] = []
    private var fileName = ""

    func start(contextHints: [String] = []) {
        guard !isStarting, !isStopping, !isRecording else { return }
        isStarting = true
        reportedCaptureError = nil
        recordingError = nil
        microphonePermissionDenied = false
        transcriptStatus = "Preparing microphone and speech recognition…"
        print("[NoviRecorder] Record tapped")

        AVAudioApplication.requestRecordPermission { [weak self] granted in
            Task { @MainActor [weak self] in
                guard let self else { return }
                print("[NoviRecorder] microphone permission = \(granted)")
                guard granted else {
                    self.isStarting = false
                    self.microphonePermissionDenied = true
                    self.transcriptStatus = "Microphone permission is off."
                    self.recordingError = "Novi needs microphone permission to record a lecture. Open iPad Settings → Privacy & Security → Microphone and allow Novi, then tap Record again."
                    return
                }

                // Microphone capture must not wait for Speech authorization.
                let speechReady = SFSpeechRecognizer.authorizationStatus() == .authorized
                await self.beginRecording(speechEnabled: speechReady, contextHints: contextHints)
                guard self.isRecording, let capture = self.engineRecorder, !speechReady else { return }
                NoviLiveTranscript.requestAuthorization { [weak self, weak capture] speechGranted in
                    Task { @MainActor [weak self, weak capture] in
                        guard let self, let capture, self.isRecording,
                              self.engineRecorder === capture else { return }
                        if speechGranted {
                            capture.enableTranscription(contextualStrings: contextHints,
                                onTranscriptUpdate: { [weak self] text in
                                    Task { @MainActor in self?.latestAITranscript = text }
                                }, onTranscriptStatus: { [weak self] status in
                                    Task { @MainActor in self?.transcriptStatus = status }
                                })
                        } else {
                            self.transcriptStatus = "Recording continues. Speech Recognition permission is off."
                        }
                    }
                }
            }
        }
    }

    private func beginRecording(speechEnabled: Bool, contextHints: [String]) async {
        defer { isStarting = false }
        let capture = NoviEngineRecorder()

        do {
            print("[NoviRecorder] starting resilient microphone capture")

            let newFileName = "lecture-\(UUID().uuidString).caf"
            let url = Self.documentsURL.appendingPathComponent(newFileName)

            // Clear the previous lecture BEFORE microphone/transcription starts.
            // Do not clear it after the readiness wait, because Speech may already
            // have delivered valid partial text during microphone warm-up.
            latestAITranscript = ""
            transcriptStatus = speechEnabled ? "Listening and transcribing…" : "Recording without transcript permission."

            try await capture.start(
                to: url,
                speechEnabled: speechEnabled,
                contextualStrings: contextHints,
                onTranscriptUpdate: { [weak self] text in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.latestAITranscript = text
                        self.transcriptStatus = "Live transcript"
                    }
                },
                onTranscriptStatus: { [weak self] status in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.transcriptStatus = status
                    }
                }
            )

            engineRecorder = capture
            fileName = newFileName
            print("[NoviRecorder] recording started: \(newFileName)")
            elapsedText = "0:00"
            startedAt = Date()
            markers = []
            pendingLecturerQuestion = nil
            pendingConclusion = nil
            pendingInterpretation = nil
            isRecording = true

            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let startedAt = self.startedAt else { return }
                    self.elapsedText = Self.format(self.engineRecorder?.recordedDuration ?? Date().timeIntervalSince(startedAt))
                    if self.engineRecorder?.isInterrupted == true {
                        self.transcriptStatus = "Microphone interrupted — waiting to resume. Captured audio is kept; Finish saves it."
                    } else if self.transcriptStatus.hasPrefix("Microphone interrupted") {
                        self.transcriptStatus = "Recording resumed. Audio during the interruption was not captured."
                    }
                    if let issue = self.engineRecorder?.lastWriteErrorDescription, self.reportedCaptureError != issue {
                        self.reportedCaptureError = issue
                        self.transcriptStatus = "Recording interrupted. Tap Finish to preserve captured audio."
                        self.recordingError = issue
                    }
                }
            }
        } catch {
            let nsError = error as NSError
            print("[NoviRecorder] failed: domain=\(nsError.domain) code=\(nsError.code) description=\(nsError.localizedDescription)")
            _ = await capture.stop()
            engineRecorder = nil
            startedAt = nil
            timer?.invalidate()
            timer = nil
            isRecording = false
            transcriptStatus = "Transcript stopped."
            recordingError = NoviRecordingStartupPolicy.userMessage(nsError)
        }
    }

    func saveLecturerQuestion(_ text: String) {
        guard isRecording else { return }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingLecturerQuestion = clean.isEmpty ? nil : clean
    }

    func saveConclusion(_ text: String) {
        guard isRecording else { return }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingConclusion = clean.isEmpty ? nil : clean
    }

    func saveInterpretation(_ interpretation: NoviTranscriptInterpretation) {
        guard isRecording else { return }
        pendingInterpretation = interpretation
    }

    func addMarker(_ text: String) { if isRecording { markers.append(text) } }

    var questionContext: String { markers.suffix(6).joined(separator: "\n") }
    var elapsedSeconds: TimeInterval {
        guard let startedAt else { return 0 }
        return max(0, Date().timeIntervalSince(startedAt))
    }

    /// Pull the recognizer's newest partial result directly from its private queue.
    /// This avoids waiting for a queued MainActor UI callback before Novi can use speech
    /// that the recognizer has already decoded.
    func synchronizedLiveTranscript() -> String {
        guard isRecording else { return latestAITranscript }

        let live = engineRecorder?.currentTranscriptText()
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let liveWords = live.split(whereSeparator: { $0.isWhitespace }).count
        let cachedWords = latestAITranscript.split(whereSeparator: { $0.isWhitespace }).count

        if liveWords > cachedWords || (liveWords == cachedWords && live.count > latestAITranscript.count) {
            latestAITranscript = live
            if !live.isEmpty { transcriptStatus = "Live transcript" }
        }
        return latestAITranscript
    }

    func absorbTranscriptCandidate(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        let newWords = clean.split(whereSeparator: { $0.isWhitespace }).count
        let oldWords = latestAITranscript.split(whereSeparator: { $0.isWhitespace }).count
        if newWords > oldWords || (newWords == oldWords && clean.count > latestAITranscript.count) {
            latestAITranscript = clean
            transcriptStatus = "Live transcript"
        }
    }

    /// Creates a best-effort readable snapshot of the audio recorded so far.
    func makeAISnapshot() -> String? {
        engineRecorder?.makeSnapshot(in: Self.documentsURL)
    }

    func stop() async -> NoviLecture? {
        guard isRecording, !isStopping, let startedAt else { return nil }
        isStopping = true
        defer { isStopping = false }
        let capturedDuration = engineRecorder?.recordedDuration ?? 0
        timer?.invalidate(); timer = nil
        isRecording = false
        transcriptStatus = "Finishing the last transcript section…"

        let finalLiveTranscript: String
        var finalWriteIssue: String?
        var transcriptNeedsRecovery = false
        if let engineRecorder {
            finalLiveTranscript = await engineRecorder.stop()
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            finalWriteIssue = engineRecorder.lastWriteErrorDescription
            transcriptNeedsRecovery = engineRecorder.transcriptNeedsRecovery
        } else {
            finalLiveTranscript = ""
        }
        engineRecorder = nil
        timer?.invalidate()
        timer = nil
        isRecording = false

        if !finalLiveTranscript.isEmpty { latestAITranscript = finalLiveTranscript }

        let recordedFileName = fileName
        let recordedURL = Self.documentsURL.appendingPathComponent(recordedFileName)
        let fileExists = FileManager.default.fileExists(atPath: recordedURL.path)
        let fileSize = ((try? recordedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let readableAudioFrames: AVAudioFramePosition = {
            guard fileExists, let file = try? AVAudioFile(forReading: recordedURL) else { return 0 }
            return file.length
        }()

        // Persist the lecture before any full-file recognition or cloud request.
        // toggleRecording performs refinement only after addLecture + flush.
        transcriptNeedsRecovery = transcriptNeedsRecovery || latestAITranscript.isEmpty

        let duration = capturedDuration > 0 ? capturedDuration : Date().timeIntervalSince(startedAt)
        self.startedAt = nil
        elapsedText = "0:00"

        guard fileExists, fileSize > 512, readableAudioFrames > 0 else {
            transcriptStatus = "Recording could not be saved."
            let technical = finalWriteIssue.map { " Details: \($0)" } ?? ""
            recordingError = "Novi couldn't save a readable lecture audio file. The recording was not added to Lectures.\(technical)"
            return nil
        }

        transcriptStatus = transcriptNeedsRecovery
            ? "Audio saved. Transcript is incomplete; use Retry Transcript in Lectures."
            : (latestAITranscript.isEmpty ? "Audio saved. Transcript is still unavailable." : "Transcript saved.")

        return NoviLecture(
            fileName: recordedFileName,
            duration: duration,
            markers: markers,
            transcript: latestAITranscript.isEmpty ? nil : latestAITranscript,
            transcriptIsPartial: transcriptNeedsRecovery,
            interpretedTranscript: pendingInterpretation?.interpretedText,
            transcriptInterpretationNotes: pendingInterpretation?.uncertaintyNotes,
            lecturerQuestion: pendingLecturerQuestion,
            conclusion: pendingConclusion
        )
    }

    static var documentsURL: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static func format(_ time: TimeInterval) -> String { let s = max(0, Int(time)); return "\(s / 60):\(String(format: "%02d", s % 60))" }
}

@MainActor
final class LecturePlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playing = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var activeFileName: String? = nil
    @Published var playbackError: String? = nil

    private var player: AVAudioPlayer?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: .noviWillStartLectureRecording,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self, self.player != nil else { return }
            self.player?.stop()
            self.player = nil
            self.playing = false
            self.activeFileName = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    @discardableResult
    private func prepare(fileName: String, force: Bool = false) -> Bool {
        guard !NoviEngineRecorder.isBusy else {
            playbackError = "Finish the lecture recording before playing another lecture."
            return false
        }
        if !force, activeFileName == fileName, player != nil { return true }

        player?.pause()
        player = nil
        playing = false
        playbackError = nil
        activeFileName = fileName
        currentTime = 0
        duration = 0

        let url = LectureRecorder.documentsURL.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            playbackError = "This lecture's audio file is missing from the iPad."
            return false
        }

        do {
            let newPlayer = try AVAudioPlayer(contentsOf: url)
            newPlayer.delegate = self
            guard newPlayer.duration.isFinite, newPlayer.duration > 0 else {
                playbackError = "This lecture recording contains no playable audio."
                return false
            }

            player = newPlayer
            currentTime = 0
            duration = newPlayer.duration
            return true
        } catch {
            playbackError = "Novi could not open this lecture recording. \(error.localizedDescription)"
            return false
        }
    }

    func toggle(fileName: String) {
        if activeFileName == fileName, let player, player.isPlaying {
            player.pause()
            playing = false
            refresh()
        } else {
            startPlayback(fileName: fileName, allowRecovery: true)
        }
    }

    func seek(fileName: String, to time: TimeInterval) {
        guard prepare(fileName: fileName) else { return }
        guard let player else { return }
        let clamped = min(max(0, time), player.duration)
        player.currentTime = clamped
        currentTime = clamped
        duration = player.duration
    }

    func skip(fileName: String, seconds: TimeInterval) {
        guard prepare(fileName: fileName) else { return }
        seek(fileName: fileName, to: (player?.currentTime ?? 0) + seconds)
    }

    func refresh() {
        guard let player else { return }
        let expectedPlayback = playing
        currentTime = player.currentTime
        duration = player.duration
        playing = player.isPlaying

        if expectedPlayback,
           !player.isPlaying,
           currentTime < max(0, duration - 0.15),
           playbackError == nil {
            playbackError = "Playback was interrupted. Tap Play to continue."
        } else if currentTime >= max(0, duration - 0.1) {
            playing = false
        }
    }

    func stopIfPlaying(fileName: String) {
        guard activeFileName == fileName else { return }
        player?.stop()
        player = nil
        activeFileName = nil
        currentTime = 0
        duration = 0
        playing = false
        playbackError = nil
        deactivatePlaybackSession()
    }

    func isPlaying(fileName: String) -> Bool {
        activeFileName == fileName && player?.isPlaying == true
    }

    func shutdown() {
        player?.stop()
        player = nil
        activeFileName = nil
        currentTime = 0
        duration = 0
        playing = false
        playbackError = nil
        deactivatePlaybackSession()
    }

    private func startPlayback(fileName: String, allowRecovery: Bool) {
        // Guard BEFORE changing category: prepare() alone was too late.
        guard !NoviEngineRecorder.isBusy else {
            playbackError = "Finish the lecture recording before playing another lecture."
            return
        }
        if activeFileName != fileName {
            player?.pause()
            player = nil
            currentTime = 0
            duration = 0
        }
        activeFileName = fileName
        playing = false
        playbackError = nil

        // Playgrounds may own the host audio session. A failed explicit session
        // activation must not prevent AVAudioPlayer from trying its own activation.
        let sessionIssue = configurePlaybackSession()
        guard prepare(fileName: fileName), let player else {
            return
        }

        if player.currentTime >= max(0, player.duration - 0.05) {
            player.currentTime = 0
            currentTime = 0
        }

        if player.play() {
            playing = true
            playbackError = nil
            refresh()
            return
        }

        playing = false
        if allowRecovery, prepare(fileName: fileName, force: true) {
            startPlayback(fileName: fileName, allowRecovery: false)
        } else {
            playbackError = sessionIssue.map { "Lecture audio could not start (\($0)). Tap Play to retry." }
                ?? "Lecture audio could not start. Tap Play to retry."
        }
    }

    private func configurePlaybackSession() -> String? {
        let session = AVAudioSession.sharedInstance()
        do {
            // The recorder owns input; saved lecture playback only needs an
            // output-capable category. AVAudioPlayer activates on prepare/play.
            try session.setCategory(.playback, mode: .default, options: [])
            return nil
        } catch {
            return (error as NSError).localizedDescription
        }
    }

    private func deactivatePlaybackSession() {
        guard !NoviEngineRecorder.isBusy else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedDuration = player.duration
        Task { @MainActor [weak self] in
            self?.playing = false
            self?.currentTime = finishedDuration
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            self?.playing = false
            self?.playbackError = error.map { "Lecture playback failed: \($0.localizedDescription)" }
                ?? "Lecture playback stopped because the audio could not be decoded."
        }
    }

    nonisolated func audioPlayerBeginInterruption(_ player: AVAudioPlayer) {
        Task { @MainActor [weak self] in
            self?.playing = false
            self?.playbackError = "Playback was interrupted. Tap Play to continue."
        }
    }

    nonisolated func audioPlayerEndInterruption(_ player: AVAudioPlayer, withOptions flags: Int) {
        Task { @MainActor [weak self] in
            self?.playing = false
        }
    }
}

struct LecturesSheet: View {
    @EnvironmentObject var store: NoviStore
    @ObservedObject private var importedProcessing = NoviRecordingImports.shared
    let bookID: UUID
    @StateObject private var player = LecturePlayer()
    @State private var renameID: UUID?
    @State private var renameTitle = ""
    @State private var showRename = false
    @State private var expandedLectureID: UUID? = nil
    @State private var lecturePendingDelete: NoviLecture? = nil
    @State private var retryingLectureIDs: Set<UUID> = []
    @State private var transcriptRetryErrors: [UUID: String] = [:]
    @State private var concludingLectureIDs: Set<UUID> = []
    @State private var conclusionErrors: [UUID: String] = [:]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let book = store.notebook(bookID), !book.lectures.isEmpty {
                        ForEach(book.lectures) { lecture in
                            lectureCard(lecture)
                        }
                    } else {
                        ContentUnavailableView(
                            "No lectures yet",
                            systemImage: "waveform",
                            description: Text("Tap Record inside a notebook to create your first lecture.")
                        )
                        .padding(.top, 80)
                    }
                }
                .padding(18)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Lectures")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Rename lecture", isPresented: $showRename) {
                TextField("Lecture name", text: $renameTitle)
                Button("Cancel", role: .cancel) { renameID = nil }
                Button("Save") {
                    if let renameID { store.renameLecture(bookID: bookID, lectureID: renameID, title: renameTitle) }
                    renameID = nil
                }.disabled(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
                player.refresh()
            }
            .onDisappear {
                player.shutdown()
            }
            .confirmationDialog(
                "Delete this lecture?",
                isPresented: Binding(
                    get: { lecturePendingDelete != nil },
                    set: { if !$0 { lecturePendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete Lecture", role: .destructive) {
                    if let lecture = lecturePendingDelete {
                        player.stopIfPlaying(fileName: lecture.fileName)
                        store.deleteLecture(bookID: bookID, lectureID: lecture.id)
                    }
                    lecturePendingDelete = nil
                }
                Button("Cancel", role: .cancel) { lecturePendingDelete = nil }
            } message: {
                Text("This removes the recording from this notebook and from the iPad.")
            }
        }
    }

    private func retryTranscript(for lecture: NoviLecture) {
        guard !retryingLectureIDs.contains(lecture.id) else { return }
        retryingLectureIDs.insert(lecture.id)
        transcriptRetryErrors[lecture.id] = nil

        Task { @MainActor in
            defer { retryingLectureIDs.remove(lecture.id) }
            do {
                let text = try await NoviAI.transcribe(fileName: lecture.fileName)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                guard !text.isEmpty else {
                    throw NSError(
                        domain: "NoviTranscript",
                        code: 130,
                        userInfo: [NSLocalizedDescriptionKey: "Novi could not detect speech in this recording."]
                    )
                }
                store.updateLectureTranscript(
                    bookID: bookID,
                    lectureID: lecture.id,
                    transcript: text
                )
                transcriptRetryErrors[lecture.id] = nil
            } catch {
                transcriptRetryErrors[lecture.id] = error.localizedDescription
            }
        }
    }

    private func generateConclusion(for lecture: NoviLecture) {
        guard !concludingLectureIDs.contains(lecture.id) else { return }
        concludingLectureIDs.insert(lecture.id)
        conclusionErrors[lecture.id] = nil

        Task { @MainActor in
            defer { concludingLectureIDs.remove(lecture.id) }

            do {
                var rawTranscript = lecture.transcript?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                if rawTranscript.isEmpty || lecture.transcriptIsPartial == true {
                    rawTranscript = try await NoviAI.transcribe(fileName: lecture.fileName)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rawTranscript.isEmpty else {
                        throw NSError(
                            domain: "NoviConclusion",
                            code: 170,
                            userInfo: [NSLocalizedDescriptionKey: "Novi could not detect enough speech to create a conclusion."]
                        )
                    }
                    store.updateLectureTranscript(
                        bookID: bookID,
                        lectureID: lecture.id,
                        transcript: rawTranscript
                    )
                }

                let notebookName = store.notebook(bookID)?.name ?? ""
                let subjectContext = notebookName.isEmpty ? "" : "Notebook / subject: \(notebookName)"

                let interpretedText: String
                if let cached = lecture.interpretedTranscript?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !cached.isEmpty,
                   lecture.transcript?.trimmingCharacters(in: .whitespacesAndNewlines) == rawTranscript {
                    interpretedText = cached
                } else {
                    let interpretation = try await NoviTranscriptUnderstandingEngine.interpret(
                        rawTranscript: rawTranscript,
                        subjectContext: subjectContext
                    )
                    interpretedText = interpretation.interpretedText
                    store.updateLectureInterpretation(
                        bookID: bookID,
                        lectureID: lecture.id,
                        interpretedTranscript: interpretation.interpretedText,
                        notes: interpretation.uncertaintyNotes
                    )
                }

                let clean = try await NoviLectureConclusionEngine.generate(
                    interpretedTranscript: interpretedText,
                    subjectContext: subjectContext
                )
                guard !clean.isEmpty else {
                    throw NSError(
                        domain: "NoviConclusion",
                        code: 171,
                        userInfo: [NSLocalizedDescriptionKey: "Novi could not create a conclusion from this lecture."]
                    )
                }

                store.updateLectureConclusion(
                    bookID: bookID,
                    lectureID: lecture.id,
                    conclusion: clean
                )
                conclusionErrors[lecture.id] = nil
            } catch {
                conclusionErrors[lecture.id] = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func lectureCard(_ lecture: NoviLecture) -> some View {
        let active = player.activeFileName == lecture.fileName
        let timelineDuration = active && player.duration > 0 ? player.duration : max(lecture.duration, 0.1)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle().fill(Color.accentColor.opacity(0.12))
                    Image(systemName: "waveform")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 3) {
                    Text(lecture.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                         ? (lecture.sourceTitle ?? "Lecture")
                         : lecture.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.headline)
                    Button("Rename lecture") {
                        renameID = lecture.id
                        renameTitle = lecture.sourceTitle ?? "Lecture"
                        showRename = true
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .padding(.vertical, 6)
                    .accessibilityLabel("Rename lecture")
                    Text("\(lecture.sourceKind ?? "Live lecture") · \(LectureRecorder.format(lecture.duration))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if lecture.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                        Text(lecture.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer()

                Button {
                    expandedLectureID = expandedLectureID == lecture.id ? nil : lecture.id
                } label: {
                    Image(systemName: expandedLectureID == lecture.id ? "chevron.up.circle.fill" : "chevron.down.circle")
                        .font(.title3)
                }
                .buttonStyle(.plain)

                Button(role: .destructive) {
                    lecturePendingDelete = lecture
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
            }

            if !lecture.fileName.isEmpty {
            HStack(spacing: 12) {
                Button {
                    player.skip(fileName: lecture.fileName, seconds: -10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.title3)
                }
                .buttonStyle(.plain)

                Button {
                    player.toggle(fileName: lecture.fileName)
                } label: {
                    Image(systemName: player.isPlaying(fileName: lecture.fileName) ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.accentColor))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    player.skip(fileName: lecture.fileName, seconds: 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.title3)
                }
                .buttonStyle(.plain)

                Text(active ? LectureRecorder.format(player.currentTime) : "0:00")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 42, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { active ? player.currentTime : 0 },
                        set: { player.seek(fileName: lecture.fileName, to: $0) }
                    ),
                    in: 0...timelineDuration
                )

                Text(LectureRecorder.format(timelineDuration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 42, alignment: .leading)
            }

            } else {
                Label(lecture.sourceKind == "Pasted transcript" ? "Saved transcript text" : "Saved source transcript. Open the original link for media.",
                      systemImage: "captions.bubble")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if active, let playbackError = player.playbackError {
                Label(playbackError, systemImage: "speaker.slash.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if expandedLectureID == lecture.id {
                Divider()

                if let rawURL = lecture.sourceURL, let url = URL(string: rawURL) {
                    Link(destination: url) {
                        Label("Open original lesson", systemImage: "arrow.up.right.square")
                    }
                    .font(.subheadline.weight(.semibold))
                }

                if lecture.sourceKind != nil, lecture.sourceKind?.lowercased() != "live lecture",
                   let job = importedProcessing.jobs.first(where: { ($0.lectureID ?? $0.id) == lecture.id }), job.state == .interrupted {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("This recording couldn’t be processed.").font(.callout).foregroundStyle(.secondary)
                        Button("Continue") {
                            do { try importedProcessing.discardFailed(job.id, store: store) }
                            catch { transcriptRetryErrors[lecture.id] = "Novi couldn’t remove this item. Please close and reopen Novi." }
                        }.buttonStyle(.borderedProminent)
                        if let message = transcriptRetryErrors[lecture.id] { Text(message).font(.caption) }
                    }
                }

                if let transcript = lecture.transcript?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines), !transcript.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(lecture.transcriptIsPartial == true ? "Partial transcript" : "Transcript", systemImage: "text.quote")
                            .font(.subheadline.weight(.semibold))
                        Text(transcript)
                            .font(.callout)
                            .textSelection(.enabled)
                        if lecture.transcriptIsPartial == true {
                            if retryingLectureIDs.contains(lecture.id) {
                                ProgressView("Recovering full transcript…")
                            } else {
                                Button("Retry Transcript") { retryTranscript(for: lecture) }
                                    .buttonStyle(.bordered)
                            }
                            if let message = transcriptRetryErrors[lecture.id] {
                                Text(message).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else if lecture.sourceKind != nil && lecture.sourceKind?.lowercased() != "live lecture" {
                    if importedProcessing.jobs.contains(where: { ($0.lectureID ?? $0.id) == lecture.id && ($0.state == .processing || $0.state == .queued) }) {
                        ProgressView("Preparing transcript…")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        if retryingLectureIDs.contains(lecture.id) {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Improving transcript…")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Label("No transcript saved yet", systemImage: "text.badge.xmark")
                                .font(.callout)
                                .foregroundStyle(.secondary)

                            Button {
                                retryTranscript(for: lecture)
                            } label: {
                                Label("Retry Transcript", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                        }

                        if let message = transcriptRetryErrors[lecture.id] {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let notes = lecture.transcriptInterpretationNotes, !notes.isEmpty {
                    DisclosureGroup("Possible transcript uncertainty") {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(notes, id: \.self) { note in
                                Text("• \(note)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption.weight(.semibold))
                }

                if lecture.sourceKind == nil || lecture.sourceKind?.lowercased() == "live lecture" {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Question for Lecturer", systemImage: "questionmark.bubble")
                        .font(.subheadline.weight(.semibold))

                    if let question = lecture.lecturerQuestion?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !question.isEmpty {
                        Text(question)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        Text("No lecturer question was generated during this recording.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Conclusion", systemImage: "checkmark.seal")
                            .font(.subheadline.weight(.semibold))
                        Spacer()

                        if concludingLectureIDs.contains(lecture.id) {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Button {
                                generateConclusion(for: lecture)
                            } label: {
                                Label(
                                    lecture.conclusion?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                                        ? "Regenerate" : "Generate Conclusion",
                                    systemImage: "sparkles"
                                )
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    if let conclusion = lecture.conclusion?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !conclusion.isEmpty {
                        Text(conclusion)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    } else if !concludingLectureIDs.contains(lecture.id) {
                        Text("Generate a short final takeaway from this recording.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let message = conclusionErrors[lecture.id] {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if !lecture.markers.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Label("Lecture moments", systemImage: "bookmark")
                            .font(.subheadline.weight(.semibold))
                        ForEach(lecture.markers, id: \.self) { marker in
                            Text(marker)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

enum NoviVoiceReaction {
    case neutral, happy, encourage

    static func parse(_ raw: String) -> (reaction: NoviVoiceReaction, text: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs: [(String, NoviVoiceReaction)] = [
            ("[REACTION:HAPPY]", .happy),
            ("[REACTION:ENCOURAGE]", .encourage),
            ("[REACTION:NEUTRAL]", .neutral)
        ]
        for (marker, reaction) in pairs where trimmed.uppercased().hasPrefix(marker) {
            return (reaction, String(trimmed.dropFirst(marker.count)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (.neutral, trimmed)
    }
}

enum NoviVoiceMascotState { case idle, ready, listening, thinking, speaking, happy }

let noviFullBodyTransparentFallbackJPEG: String = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAYEBAUEBAYFBQUGBgYHCQ4JCQgICRINDQoOFRIWFhUSFBQXGiEcFxgfGRQUHScdHyIjJSUlFhwpLCgkKyEkJST/2wBDAQYGBgkICREJCREkGBQYJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCT/wAARCAKUAnEDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD6pooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAqX+pR2DRK6lmlJCgcdOtMg1m2uJ0gjLeY2cqRgrgZ5rnfG140N5Aqn7sTHHuTj+lZHw+uZru88+aRn/eyIM9gBxTmrRTJi7yaPR6KKKRQUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRSFgvUgUALRUTXAHCgsaiaRyeW/BahzSKUWyyWC9TTfOX1quWLcUKMnnHpUOr2K5C0rq+dpBwcGlrD0ufZrd3b7mIdBIAeg5I4/KtytjMKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigDzvxwSdXuDzhYkA/WqPw7kwIScAm7lH61d8Zv/AMTS65z8oH6CsfwcdtlE+eBePn/vunWdqaIo/wARnroorL3TROTFKQB/C/I/+tU8eoEACeIr/tL8y1mqiZq4tF2imxzRyjKOrD2NOqyQooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiio5J1TgfM3oKTdgsSU15VTqcn0FQM7v1O0egpOB0FZuouhaj3HtK7Dj5RUePUkn1NKOvNHtWbk2WkkFIQKR5EQfM2Pam7pG+6m33bj9KQXHEUwSrnauWPtQIcnMjs59Og/KpMDG0KB9BQGpj2OR4qkB/59//AGdq6OudtOPFb/8AXAj/AMeroq6I/CjJ7sKKKKoQUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAeXeJ3J1LUCc/fYfyFZXhWb/AIlRP925kP8A48DV/XZjc3F7IOMu/H0fFZnhUg6RcKe1xKP5GjFfw0Th/jZ6ueefWgjnNMtn860gl/vRqf0qXiuNI6rjDEudwGG9VOD+lSx3E8fG4SD0bg/nUfFKD2/rTU2hctyyl9H0lBiP+10/PpVgMrcgg/Ss/JHrisoEx+JAiMyI1mWwpwMh609tbcn2d9jpqKorczp2WUfkasR3cUhCklG/utxWqkmZtNE1FFFUIKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKRmCjJOBQAtMklWPqefQVBJcsx2xjA7k0xcA55JPU9zWcqlti1DuSPI8nfaPQdaaAAMAYpaQkKMsQB6msW2y7JC0VH5jP/q0yP7x6UCLJzIxf26AfhRYLjvMGcKCx9v8AGq168sYhbftBmUEL6E+tWsYGAMVV1UhbNnP8Do/0wwodgW5ZRFT7qgH1p1KcUmaNQQUh70E0hPcDpSGZNqc+KW/65MP1FdFXO2g/4qYn/Yf/ANlroq6KfwoxluFFFFWIKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKD0ooPQ0AeQXLb3uT/eab9Hqr4WX/QtQUH7t236qKsSfMsp9ZZwfxOar+G2CLqyd/MR8f8BNViV+7Iw/xnpelXCHTLXe2392Bk9OOKuNxz1B/Wsvw7MJdJRSFIVmXBH4/wBaui2Vc+Q7Q57A5X8q4Vax1vRmb4i1C4soIUt22PMTlwOVA9PzrP0rV7m3kzPO8seRuRznj1B9a1dY0+e9tAuxZJIzuR04z7Ee/wDSsCz0u5urkQyRmBM/OZBt47geprirRqRqpo3puLhqduSvr1rJkiY+IYZdp2/ZXXdjjO4HFaePYis26Zl1ywGSFeOUYzxniutszgaajAwTTioYYYAj3pAKXNWiBBvi/wBVIR/styKljvGHE0e3/aXkUwClzVqbRLiW1dXGVYEe1LVERgHcpKN6rUi3EsX+sXev95eo+orRVEzNxLVFNjlSVcowIp1aEhRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRVWW6ySsfQdW/wpOSW40rk006xcdWPQCqrOznk5P6CmfTOT3PU0uAPWsJTbNVFIXjtTgQoJzx6ntUJm3ExxL5jDrjoPqacluWO6dt57Doo/CpsO4olaT/AFS5Hd26fh604QgNudjI/qe34VJmgUXFYWiiigBKqasobTrgN0EZP5c1aJCgk8fWquoS+ZYzrGpfMbDPQDih7AnqWIjmNDg8qDSSTxxnaX+b0HWoIEea3i3SkKUHypxnjuamjijhGERR9ByaOgO9xC8r/cQIPV/8KBHx87F/r0/KnkkmjGKLhYzbXnxCDjHySfzWt+uesznxEPTZIf8Ax4D+ldDW9P4UZy3YUUUVZIUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUHoaKKAPHoxl7lf7ty4/PNVNEG2/1GPu8cbfqRWndxiDVtViUcJcBsfUn/ABrK0thH4jnQ9JLc4/BhV19aZnRdpndeE5C1jIn91lOPqP8A61b4JxXN+FDieeLtt/k3/wBeulAxx09K85HcxeTQVSRSsihh/tCjdRnNUiWhn2Ur/qJXi9j8yn8DWfemWPVdMaVEb5pADGevy+hrVB56YrL1l1jvdKlJAAudv5qRRJjgtTTjuIpTtVwG/ung/lUuPTtULxxzjbLGr/UUiwPGMQzHH9yT5h/9aq0Jd0TjGKcCKriZkP76IqP7yncP8RUyOrjKsGHqDRYVxwx2paOlLSAZ5YzuXKt6jrT47lk4mwR/fHT8fSiiqjJolxLIIYZBBFFUwjxHdAR6lD0P+FTwXCzDHKuOqnqK3jJMhqxLRRRVCCiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACgkAZJwKGIUEk4ArPmuTK3Q7ey+vuamUlEqMbj57kyfKpwv6moeuAOlNyTyT789TTWlw3loN8mOmenuT/SudvmepqkkSl1RdzHA/nTFjln5fMUfZR95vrTootvzOd8nr2HsKm/WjRBuCKsahUUKvYCnZpPrS9KBC5xS0xpFQfMevQdSab+8kP8AzzX9TRYTY95Fj5Y4/nTQ8j/dXYvq3X8qVIkTkDn1PWn5xTuFmRiFc5f5z7/4VHec2kwH9xv5VOahu2EdtK5HCoSfypMpLUjsR/oVv/1zX+VWOtQ2bbrSE8DKKcfhU3vUobDFHVhwetMklSMfOyrnsTzSBmIBVTjOTu4qiTI01y/iNfTyXP8A5EaunrlNGYt4m24+5aKT9WZjXV10Q+FGUt2FFFFUIKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKAPOPENqsXia/VBgTRBvqcVyMrm38Q6ex481niP/AAJTj9a9E8X25TWrKfA2yxshPuP/AKxrz3xPEbKeK4/59p45gf8AZ3D/AOvWr96DRltK52nhmQJqm3P38j81B/mK6lrmNX2uTGT03AgH6GuFt5zZ6jFKp4GD9drf4E13JdW6gFT2IzXmxaO9p7jiOcjkUdqiNrEcNEXhb1jbj8ulI32pBwI5x/3w3+Bqrdibsn3Y6nFZviAsILOUAZju4z07ZxVv7SoAEgaE+kgwPzqp4hwdHlcEHY0bgj2YVLWhUWnJGvgUDg9RTQ+8Zx15pwPHvTuSOB9vxpj20TncBsb+8nBp4pw9qabE0mRZuIuwnX24b/A0+OeOXhSQw6qwwRT8/jTJESYfOqnHTPUVVybEn86T6VDtnh+43mr/AHWPzfgadHOkpKglWHVWGCKVgJOaa6BsHncOjL1H+fSnAgUZ5ovYe4sV3tISbAJ6N2b/AOvVmqTqrqQ65U9Qe9EEzW2EkJaLOAx6r7H/ABrWM+5DiXaKAc80VqQFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABQSAMngUVm3t2JSYkyUB5I7n0qZSUVccVd2FubvzWKr9wdP9o1AMnrzmmA8e54HsKiDNdMUjJEQ4ZweW9h/U1zNuTub25diTe0zlImwBw0nYew9T/KrEaJCuxAfU9yT7mmoFRQqLgDoAKeDgc0egWJBx16mlA4pgP60wzGQlIAGPdz90f4/ShCZLJKsa75GCrTFaaflQYk/vMOT9BSpAqHzGJkk/vHt9PSpck1QtWJHEkWSBlu7E5NP4pAM0uQP/AK1IBaQ0Z+tNeVIx8zYPoOTQA4HnpVe/INjPnujAZ+lOLzSfdURj1fk/kKqamix6fcu5LsIzgt9PSh6IcdWTwSbbaJERpGCDOOg49acElfPmSBR/dT/GnxZESg9gKVhkd6SemgNajFREOVUZ9e9Nmk2RSP8A3VJ/SnnFVr19tu2TgEqPwzz+gpasdip4aRpNU1OYqNqMkAP+6oz+pNdJWJ4QAk0o3O3BuJHlPvkmtuutbHOFFFFMAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAwPGNr5thDcquWt5lY/7p4P868+8VWv2ixc9SUaNvrXrN/B9qsp4MZ8xCv6V5jqcbSWkikfOV3EH+8OCP0q4voRJdSlYz/a9NsLrOdyIG+pG0/qK7/T5jcWMD55KDP16GvMfCshk0+7sWILW0zqv0Pzr+ua9E8PyiayZc52tuHsGGf8a8+cbSZ2RleKNNSckdPY1IrDvioz0OeaXGPcelK4ybcCNpGRWVr9pH/Y968KlCIWbCcBsc9K0Qc9ODSSxieJ42GQ6lT+Ipt6AlqQafJdNaQS4SdXjVhg7W5H5Gra3Uedr7omPaQbf/rfrWf4cm8zRLQ9NqeWc9ivH9K0icghgGU9iM001YUk7kuP/wBdKBz6VWW2QHMLvCfReR+R4pweeP70aygd04P5Gqsib9ywPxzRmo4p45eFOCOqsMEfhUuaQhB+tJJEkoG5ckdCDgj8acTTeh4pgQs0sA+YGWPuyj5l+o71IkiyIGjYMD3FOyexqF4QXMkTeXIepxw31H9aL3CxNnIxnNNPQ8ZHeokn3N5ci+XL2B6EeoPepCcHrg/zpFCwz/ZjtY/uTwCf4Pb6Vezms1iCCMDnqPWltLgwSCFzmNjhG/un+6f6VrCfRmcomjRRRWxmFFFFABRRRQAUUUUAFFFFABRRRQAUUVHcTrbwtI3QfrQBX1G7EEflqxDsOo6getZIPGMYHTFI8ryyF3PJOT7f/qqNiZG8hDhiMu39wf4+lck5czOiK5UPy125iQ4iU4dh3/2R/WragRgKoAAHAHaokVYUCINqrwBTl9SevIqGxkqknk8055EjUu5AHT/61QvOEwqgvI33VU8//WHvT4YsN5srB5O2Oiew/wAapeYN9hyxyTnMuY4+oTPJ/wB7/CpxtRQFAAHQCmg7unAp3AFO5IvXqKXPYU3PHPFNedIzt5Z+yKMk/wCFAyUdKa06q20As/8AdXk/j6VEEml5lby1/uIefxP+FSqqRjCqFHsKehO43bLJyzCMf3V5P5/4U+ONIvuKAe570uc0ZOKLhYUnNUdWUNZsnXe6IPxYVbJ9eKrXZ3y2seOsu78gT/PFSyoosE49KM0MUjG5iqj1NQmVnB8pGb/abgU7BdEvXp09ayfE8zW2lyMMb9rYHuRtH6tV9VkP+slx7JwPz61h66Rd6lY6cgyJJlyvoqfM36laqKu0iZPRnT6PbGz0u2gOMpGoOPpVykVQqhR0AxS10mIUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABXBeIbDydQuUI4P71R6q3X9Qfzrva47xJvN1HcOR/o8pglH+w/3Sfxpp2dxNXR5tpjHTPFM0JGEu4sr/vIc/wDoJNd54ZuCk81sCoIyBu6HHI/Q/pXDeL4m06eDUIx81pKGI9V7/pmuhsbz7NfwXKHdG4Xn1x0P4qa5sQrS5jag7qx27XATmVHT/a+8v5j/AAqSN0lXKMrr6qc0xJcHIPB6c9aVre3kO4xhWP8AEpKn9KyumaaokIwf609HCsDwOeah8uZPuTLIP7so5/76FRvOU/10MkXbI+ZfzH+FO3YV+5U8Mvttru1K4a2upUOfQnI/nWxgjnj8aw9JkUa7qKIwZZkinG3nnG0/yrcBz/8AXqY7Gk1qPAzz0+tKCw/wpvGPSnDI+ntVEMGCTDDqG+vUUwxzR8xSeYP7sh/ketOOM880A8/KadyeXsMF0uQkgMT/AN1+/wBDU3P0qNisi7HUMvoRUflPCP3D8f8APNzkfgeooDUnJOM4FIaiS4DNsYGJz/C3f6HvUmefehjQ2RFmXY49wRwQfUGofOeBgkxyp4WT19m9D/OpWPcZGP0pu4OpVgCDwQehFK4WAnnHNNYAgqRkHr71Fk2pCscw9FY87PY+3vUjHjkn8KWw9y5YXJceTIcuvRv7wq5WExYMrocOpypHTP8Aga1rW7S5hWT7p6EHsfSumnO6MZRsT0UgYHoQaWtCAooooAKKKKACiiigAooooAKw9VvTJOYlbCR9fc1q31yLW2eTvjCj1NcuTuYgnIHU+9Y1paWRrTj1ZLJJ5SjaNzMdqL6n/PNSQJ5KYLZYnczepNUrdzNIbjGV+7Fn07t+NXVbH+e9c5qtScMCM0ySZtwijUNKwyAeij1Pt/OoZZyu2OMBpX5APT6n2qaCMQoRlmdjlnPVjQtBb6EsESwqTuLuxyznq3/1vap8jqahGSOKcpxznNFx2Jgx6+vGBSvIsa7nYAevaqrXRLmKAeZIOvYL9T/TrUkMOxw8jebL/eI4H0HaqXmS32HjzZzxmKPsT95vw7VLGkcK4Udep7n603cWPNOHHOKdwsOz+H+fSlx9fqaZnnpRuA5Y8D3pASAj60hJ+tV/tO/iBDJ/tHhR+PejyS/M8hb/AGF4Uf40xDnuF3bUDSt/dQZx9arETzahGGYRCOItheSMkDr07GrqbVG1FCj0AwKrW433FzOecuI1+ij/ABJobQ0iwkUaHdje395zk0rvu4ppYgGmg46d6TkCSFYhAWbhVGSfYc1zWgI2p+Mrq5dcpZRCPPYSP8zflkD8K2tXvI7Owllk+6FJb3AGSP5D8aj8EadJZ6Ubm4H+kXbmeQ98sc1pRWtyKj6HRUUUV0GQUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABXL+KYI4bpZZc+ReRm3lP90/wt+BrqKoa5p66lpssJA3YyufWgDyzxFAbizPnIC+DHIOxdev4Hr+NZ3hWdrrRjbNzNZMYhnqQOUP4jj8K27tDPEYmBLOu056+Yo4/Mfyrl9OlbR/EqKTtivR5RHYOOUP55H40qsOaAqc+WR6lo9x9q0+JwckfKf6f59qvhhgiua8OXqwXLWpOEk+6PT0/qK6Pjd1xjoa4Edo9ZSDgmpEk5xkiodgVixJyfypykjjr9aaYrGffxQxa5YTsg2zq8DEcfMOV/rWmsUqf6uckf3ZBn9etZHiQsulvcxgmS0dLhP+Ann9Ca2Ipg6q4+6wBBHuM0RlrYco3SYG4eLPmwuB/eT5x/jUsU8c4/dyK30PSm7/THHcUySGGbl4xu7MvBH5Vd0Z2ZZyQeTnNAHpVUpcxD93KJR/dk/wAaT7aqkCdHhb1ccZ+o/rRbsFy317UnQ+n1pocYzn8etBfIweaQxHVZF2OoI9CKhPnQfdJmj/uk/Ov0PepN3bqPbtSHOORn3ouHKEcyyruRsgcH2PoR2pSe/SoZIg7CRGMcw43jnI9CO4pI59zeVKvlyjt2YeqmgLku7IKtgqeCD0NVgTbMEYkxE4RjyU/2T7elSsSDkf8A66jkIdCGAZSMEHvSuOw5jwcfTFQMzRSb1YgSfe9m7H8abE5jfyJWLHB8tz/EPQ+4p7hSCrH5TkfSgLFizuTDcDcx2k45PSt3rXHpMzRsrn95Gdrf4/iK6XS7g3FopP3l4Nb0pdDKoupbooorcyCiiigAooooAKKKZNKsMTyN0UEmgDE1663XCxBuIhkgep/z+tYlxucJbqcGTJf2Udf8Pzp007TztIx5dt1Q2Uwm33GP9Zwmeyjp+vP41xyld3OlKysX4/lwBgAD8qJZ/JUYBZmO1VHVj6VGzBUJdgFAyT/WmWm53NzINu4YQH+Ff8TWa7sryLltH5QLO2+V+XbHX2HsKsD1NQhuevNI8qxgs7YA5JPancLFjcACScAcnNRq73Y/dsY4f7+Pmf8A3fQe9RohuMPOCI+qx9z7t/hVrP0qtidx8SRwRiONQoHb/GpAwHPSowePelH60rjSJQ2OR3ozwSxAA/Sq7XWDsiUyydwDwv1PQUCEuQ1w4kPZRwg/DvVepPoSCcynECBwOrnhR/jTxbL96ZjK3YH7o+gpd+MAcfpQWNF+wWH5/AUnbP8AOmls9OTRnA55NK4xZpxBC8jdEUsR9Kis0aK2jRzhsZb/AHjyf1NQX8yfuoWZVDtuYnso5/nipPOkk5jibB/ifgUatjbSRYbn/CojIucKSxHZeab5JfmaQuP7o4Wku7mOxtHmZljVFLZ6BQByadiUznfEF8l5rNhpAO5ZZN0i+iKe/wBWx/3zXeRqqIqr0A4ry3wzaS6zqc+rTKUWU4TPVIh0H1PU/WvSLW5O0B+MnAHp6V0QtFJGLu22XKKKK0JCiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKD0NFFAHmviGy8m+leElVY+Ynsc/0Oa5bxTpn2y0+0xfJ5i70Yf8s3/wDrGvTPFOkkqbiFMgtuP+y3+BrjJIhte0YHy5jmPP8AC/dfbNXB9GRJdShomqnUbG11D7kyMYpl/wCecg4YfTOCPY13tlNLcWqSq4fd1VhjB7j8D/SvIIZz4d114p8rYX+I5D0Ecg4V/wChr0Pw7qXlyG1mbAc4z6P2P0IH51w1YOEjrpz54nRm6VBtlVo/94ZH51JG6yDKkMPUHP60zfg7SBjpimfZog29AY2PdDioVitSeSFJ43ikyUdSjfQjFUfDskjaVHHKR5tuWgf1ypx/IVOzXUf3WSYejDa351nWt2bPVrmOaKSJLpRMoxnDDhvw6H8aTWt0VF+60ze4xzRnsTUMc0cq5jdWH+yakBJpslEqsR9PSl3A8EcHt2qPOaM8YPFCYWI/s4QkwP5JPUDlT+Hb8KQ3Lxf6+LaP+eifMv8A9ansSAME0qyZ60+buKwodXG5WBU9x0oPXg1BJbLnzIHMTnrj7p+o6VGt2ysEnTym6Bh9xvoaT8h3LW78KZIqyptYZHUHuD7UFz3PNRM4B5BzSvYdrkfnFGEcx5P3ZOz/AF9DTi/0PYUknlyqUYAq3BBqssrQuIZjuz9xz/F7H3FD1BOxNKomhKklSMEMOqsOhqFLsyoVddsikq6+jD+lOd9pyO/aqlw6pIJxkcYceo7H8P5UXBofMSkokz975GP8j+f861tAudspiPAYcD3rFdlmQrnhhjIpLS8ICMG2ycj6MP8AP61pC97kS2O6zR1rjh4juGspE5ctkKwPIPoabaeIrmKAKSzAdOOox0/z6V12OZs7LcucZFLXFrqMzRtLktuyDk9f/ritjRdYDxvHcOSy8gnuKbQXNppFT7zAd+aRJo5OVcHjNc1q2pmeR9mdm4RjHf1qqJriJAkbENLgE+3/AOqpGdXPexQOkZYF3IAAqj4jmMen7VON7AH6dawpJZIpPtDMWZCCCf0qO6nnvpUWWRhGi4JI7nrj1/8ArVnOWhcVqUJnJi2g4MmIwfr1P5VZjAChFAAUdPSpP7LeWVJnPlRRghF6sSeppjxurgQxSSPnAAGefc+tczRuu4p/0ibyD/qoyDJ/tHsv9T+FWyRkEn8qjW0+xW6rNKqyMSzcZLE9aiE+zqQAOeT0+tS2Uu5aeQRqzMwCjk5ogTzWWaZcAfcjPb/aI9f5VTgY3jiWVSIwcxoe/wDtEfyq8r45z70XsLcslwQDzn0pykk8YqqHwO/NI10dwijBd+u309zTWoPQtSSrENztgf57U1UmuRh8wxHsD8zfX0psUQUiSQ+ZJ69l+lT+Znrx/WndIVmyRFSBAkahQOwoXOc4qPf3waUN3J/AUr3CxLnvnNJk461We6AbZGplk/ur2+ppwhkmH798L/zzjOB+J6mqt3C5I1ygby03SP8A3U5/P0o8m4l++4hX0T5m/OpECQqFRQq+ijFQ3EjlRGhw8h2jHb1P5UXSQkm9xtnDH5stwEGM7EZuSQOp/OrZfPeoQNiBFHAGBS8gUrsdkSbs9ePeuK8T30uvanHodpuMWVe5YdAmflT23Hk+wrX8S66um2/kQDzbmU7EjB5ZvT6evtUPhnQxp9uZbhvMupiZJn9Sev8AgK0gurIm+iNXTbFLeJIYxheh9/8A9fWtS0i+0XfmZ/dwkge7VXaQ28YKjM0nCKO/v9K07G2FpbrH1bqx9TW0Vd3M27aE9FFFaEBRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFADZI1ljaNxlWGCK8/8AEOitZXLKwYxSfdYHt2P1FehVjavCt5myucIWO6CU9CfQ/wCeRRewWueUa9piatZSiVVaQDD44z6OPr+lUvDeqPIhsLtj9stFxuJ5miHAb/eHQ/Suu1bSLiwlDleejD69j7GuH8R6ZPZ3EWp6c2yaI+YhPOPUN6jHB9QaJxVSOm5MJcktT1TSNQ+32wL485MBx6/7Q+v+NXj3Nee+G/EkdxBHfWvyEfJLCeTG3dD/AEPcfjXd294l3Es0J3K3X2rz2raM7U76onUnPHNVNV3JHDeQj97Zv5hHrGeHX8ufwqxnac9qGIYEMoKkYI9R6UnsUtx7xwTfNtBzyGXg/mKAs0fMcocf3ZP8azNFzb+dpjMS1qf3ZY8tE3Kn8On4Vq7ivU9e9VGTsKUUmNN4EOJ0aL3PKn8amEiMoIIZfrmow2frUTW0RO6MmJj3Q4z+HSnoTqiyTg8N19aaDk57+lVHmuIQdyeco6tGPmH1B6/hSw3cdwm6KQEA8+oPuO1Kw0y1uKnpx6U1mDAhsEHqD0P4VC8p6k4pjSE9f0qbjHlHtx+6y8Y/g7r9D/SmfaFlTcp3DP4g+nsaQTkDrntVa5QSMZIiI5uh9H9j/jTvcWqJmk4yORUcrpLEVfkH0OCPp6VDGZZ0yIpVYcMNucGpIoYgcSLIp68ggUr2K3II5JCGilb5l5V/7w9f8anezndCwEUikdmxmrsWm28wDAK3of8A9VSCxEDFo2ZT6Mev41a7mb7GEtr9nxHPFJARwJAcj8ae9hJECzAtGx3B07H1rdQA9Rx3GKlSBYlOwAIeq9qtTJcDmYrXY5Ixtk6r0BPt6GraQlCA3GeM4wc1bu7IREugyh6ilSMLEHBLJ056j2NdcZpo53GzKywbAeMf3wP0Yf1psP7icJj/AHT6qav+VuQMvJXp9O4qC5h2qrj+E7l+ncU+a5LQ+K2DqUOP9Zmp2twzRnHCliR60tuMDeO7Kfw6VYVTuSspM0SKz2ykBG5I+ZvqakjgQHO3pwKmZQMuO3NPiiO4dOnX0rORcRqxBTg5ZiOg9P6ClMOcKp2IBjC1PgIpIB9h600Iz8k/U1kakEkNuv8Ayy3NjoBlj+NVJbRphjybeOPuu3cx/GtXaEGAM00bT1J49OKLBcyHs5Y/uqMDvjB/Ko2jaM89++a3RHFjJVfxprwxbflQfgtLkHzHPSu8knkw8Efebsn+J9qngjSBCsf1JPVj6mrE1pDbrtSOSMA5JyDz/OqizAEqDmk9BpFndk8ZPvTge+AKh3ZXJbgfpUH2iSc7YOFHWUjj8PWklcb0Lc1ykeATlm6KOSaVIZpuZj5Sf3EPP4n+lRwJHBkry5+87ck/j/Sp/MyM9qq6WxNm9yVFSJQkahV9BxTs+n61AGz1b8KUzALy2BS3HZImLAZORUMZ3O0p78D2X/6/+FQtJLO6xomxT8xZvT6e9SC1BbLlnPv0/IUtx7En2iIfxbj/ALIzWbruvQ6RaNKx2MAMA9R7Y9T2HWm65r1poNo7u6qyjAHofTHc+1cxpWnXXiC8XVNTDLEuWhhY/d/2j/tevp2rSEL+hnKfKW9AsLnUbv8AtS+X52GIo/8AnmvXH19TXXI0cEYkkOU/hUdZT7e1VVlhtolVU+XHyqON+P5LU2n2sur3XnS5MC8E9Af9kD0reML+hi5W9TQ0iCS4kN9P1PCDHGPb2rWpFUKoVRgDgClrUkKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACq2oWMeo2rwSEjP3WHVT2IqzRQByTXGyRdN1XEdwnEVwR8sg9D9a5/XtGaJ3xGdvVlHOPf3Fd/rGj2+sWxhmGGH3HA5U1xxurnRp/7O1WMzQg/u3zkqPVT/Si1tULpaR5dfabd+H9RbU9Pj8xGGJ4M4Ei9cex7g/ge9dboGs2txFDeQu01qWw6klWjbuCB0YVranpttKu+N0aOXhHH3X9j6NXn2pWeoeGr573T1zv/wBdA33ZR7+/owqKlNT1juVCo4aPY9hRkliWW3nZo25GcNTWkkT76ZH95Dkfj3rhfC3i6K4iMtsWMYOJ7Zz88LfT+veu6tp47qFZoXDo3Q5/SuO9nZnUl1TKt9KImi1GHDeR8koHeMnn8jz+daAmBGRyDz14NRy28M4O9OTxkcH6Vn2RntGeyZvNWPmItwSnpn1FLYparU1j27ZprHacHJNQLexL8jHyyeNrjH5HvUhkBGM8jpjmholO4GQZ5PFRvHG77iMN2ccGkkO4c4+o6VEJGHDdDSuVYc80kQO798o/iAww/Dv+FMSeOZdyNkeoPSmTTFW9RVCVh5paPKyHuozu+o7/AIUXuK1i/LKy/N1+g/pSRLK7Z2sR7MBTLWG7nXMlk+R3ZsA/1rShhZR89vCoHpzSsO42LzkKn7OTjv5uf5VbjlLctG4H1zQsAcZ2pj/ZNO4Xg7gf73INVYVx6wIcvFgE+nGakUsBhhu9jUUYA5DZz3HWrCJkYB3fzFUhMgYKrAgnk/dPapE3LyMkelSGESDBH41KiFRhuv8AOmSQyRh4zxweo9KqQQSQMQRuXuMfeFaXljPHQ0eXggZ+hq02ibJlGWHyQSgyjcjHY/4VGqiRDGQOmRWkI12lCBj37D0qq0BiJH9z9RWkJGcokNov7vb3B24+lTdVBHqRTYgVlcds5qzEm4RZHGSaJOwooRoSUVfU5P8ASptoAxTyBnAoK5b2rN3NEM2bjz17ClxgcdqeO5/ClxRZDuyHys9aUxY6/wD6ql6D60mCaLCuRbSMHOKMZ6kn8aeyGmsvPBJpWGRmGJumM+o61VmsIpOfNAb3xVoxspznj0pfJhkOWVT9RSsVcwp7WUSYmUrEOgHIf6n09qM9NowBxx2rTm08qD5Ejxg/w5yPyNZFxHLA/wA5yM9R0qJdil3JwSTzUnPXPP1qp9pSPDMTnsByWpV33A3THYh6Ivf6n+lJIGyXzWkYpCASPvMfur/iamijCD5mLt6n+lMQpGNqAKB0A7U2a6itozLM4RPUnGfpRfoFu5ZBCliTy3P4en+fWua8S+OLbSQLe1JmupDhFj5Zj/sj+ZNYes+NLnWpH0/QVDDO17g8op/9mP6Uug+F47N2urlzNM/Lyynk/j7enauinQctXsY1KyWiJdG0O41SddT1oh2TlIc/JF7+59TXRtMhQGMhYV4MhGA3+6O9UZLxWZYolM3PCkfLn2Hc10Gl+G5rp1udSJAH3Yu+Pf0HtXS4JaGCk2VdL0u41efzHDx2oPzO33pPauwiiSCNY41CoowAKVEWNQiKFUDAA7UtIYUUUUDCiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKo6vo9vrNq0E68/wALgcqavUUAeV6jpupaBO8MieZC3qMpIP8AH9RVYT2lxGIpwWTphh88f49xXrNzbQ3cLQzxrJGwwQa4HxF4LntQ81oGuIBzgffT/EfrVxae5DTWxweteD2tZl1DTJWikA+WaPrj0b1H1o0Tx1LplyLfUAlpcMcbif3E/wD8Savpc3tg22JxNEesT/09Kr3+k6b4gRoyghlYcwyjGfp2P4UToKaCFVxZ3ena3bamNsbeXMBloWPzfUeo96uMCecDI6HH6V40lnrPhZ1VBJe2cZysbMRLD/uN6exrvPDXjqz1ODbLNu2HDMRiSP2df6jivPqUXHc7IVVLY6aRElTa4GD2qqqPA21ZML2D5Kn8e1TvKrAMrAhuVYHg+4qNn3LlsehFZp9C2ritOU4lQofUcg1G8isuRg+hzxUbT+UdjklT90n+R96pzjaSYiY2/Q/UUOwIszS7VzkkHse1LbybMs8vlA9h1IqG0gnuhiWMqB3XkH6elakOmLHyFRSe7fMaVh3ES4Q48uJ3P95iatw3EwGWj/A0iWjY/wBZkfTApwjjj4eFSPUGmgHPPzhVkUnqO1WYdzAFZMjH+eKjiELfcY49atxQoem3PtwatEjQgUZxt9SBU6AEDP4EU9QRw+CPWnCML93AB7djTsS2AHTPX19aDjOT/wDqoX06EdqcDn3/AK1SJA8c/mKb1+h6fWl7dSMfpVae7W0UFlOCcYHY+lAX6ljtuoKhmHbsfpVWLUI5Gw4Kbqtr0BHOO/tTaa3EmmVni8uQH14q1GoVFHoDTZlyAR2INPxgD8KbYrCjrRnC59abJIIkLNwBVKCRrm4Bc/KOQueBTt1ByRezkgUo65NA5JP4ClH6UgF680fSge1LzQIbjNG2ncYpO2KLDuMYH+HH41EyOP4yfqKnximtz2J+lS0UmV3G4Y3EH1HSs29hv8N5XlzKR90jmtGRXQ7gDjuKbKscq5bAJ75xioaKTscxGCsxEoO8feJHP0A7Cru7OCBxT76GaKTdIfNQ/dY9R7Z7/Q1Q1PV7TQ9Om1C9kEcEI5Pdj2A96mzehWi1DWtbs9AsJb/UJljijHGerH0FeX3Wqaz44vC06y2mnMfktxw8o/2vQe1SA33jbVRqmprsgXJtbRj8sK/3m966OIwWkW22bAbgzY5c+i+3vXdQw6XvSOStXb0iO0y3t9IiWFVXcAB5a/1rUt0m1OeONQzMeFUD+Q/qag0jSJ9TuRBbIB3Y9Qo9WNekaVo9tpMISFcuR88jfeat5StojGMb6sqaF4fj0tfNkRTOw69SPx/wrZoorI2SsFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAYmu+E7DWI2cQpHcdRIBjJ96821PSLnTJmhuo5Ex0yNyn6HrXslVtQ0221S2a3uow6N+Y9waqMrEyjc8XN+PL8uf97F0B7r+P+Nc5rehM0wvtPmaKYfcmi459D/ga7nxZ4Kn0iVp7Z99uTw/932Yf1rmI55bWTa6hGPBRvuSCtdJIxd4sq+F/HtzY3K6brSCGRmwrjiOQ+390+3Q16THOs8QkjO5D/P396851nQ7TVbSR0jLAD54z96P/Ee9VvCfi650S9XSdRcyoTsgmY/fHZGPr6GuGth7ao7KVa+jPTJwGQgjIPUdx9KpmbI2E/MOMnoR6057tJ4llifKsMj/AANVoS0k24KnH8UnQfQd65DpNWzkkAHkxgr/AM9HPX6VoIzcbphVKGYYAebefZcCrETyMcKnHr1pgXAZSeNjD0qeKGN+XhKn1U5qKFXyOOKuxowOQV/EYqkTcWKJR8vBHuOatIoBxjFMUH+IH6ipVHuGHqKpEtkmT+HpSg57g00HI5Ofelzjrge9VcQpAzntSEHGaXOeD9aUdwaBDD7daZNAlxE0bgHcMVKRnkdRTcbhxTTsD1OfRmCbGPzLkc+oq9bXjwquRmMnBHcfSoruEJdydNrnJA/z/nNQMskVsXJBTJBI/hI9f0rq0a1OW7T0OhVlkTKnINHt2xWHDqD284I5jk5I7Z/xrYt5kuEDo2RyD7VhODRtCaaK98zZUZ45YinWKgF2xz0qO8+adx/dAGP1qezG1G4703pES1ZZAAH0oFHWlFQWLikoJpN1FwsLRmmGZF/iFOVg3Q5oELSYpelLQO5GVDdRTHgRgVK8VMRTGUMOaVhpmXNprIWMEuFPVG6V5N48stX1TxFFa3dpNBptq2YFY5SVu7k9/QCvZpkcj5GwfRuhrB1NHRWW4hAibqzLvjPsw6r9adOylcVRNxPN0lWG38qNSwJ6dDKf6CtLSNMury4jV8tK5AGOiD2q42l2SXpeEOp/ijbkL/ut3Fdr4V0dEX7ZKg3Zwg/rXc56aHJGGupsaRpcOlWaQRIAcZYjqx+tXaKKyNgooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKAMzW9IXU4CQzLKqkAg8MPQjvXkGt2ktvLJBMicE9OA3uK9yJwCT2rgvHen2c6G7XchPWRRujY+jf3T71UXZkyjdHlJ1G4sZV3k7R92YdR7H2qpr+mx6tAzxLsc8lV4wevH8xWlfW68jv3H+etV9P5327xOyj7qrnI9h71s7WMFe5c+H2uzX9pJYXrn7ZbHa4PWQdnH1713FtaHOZflXsOlc1oNlLZT/uFtbZn6l/31w/9FFdeisoy2N3qx5ryqkUpaHpU5XWpYjhj44Zj7VcjAxwCCPeqseTj7mO/Jq1GsfTaR+NRYsuRBjggt+Iq5HvA5/XmqUQQYw5B+tW0KpyDz7cU0xMtK3qB+FOGMev161WEkhPCmnAuSQTVEkks6xLkk/nzUAv+cADFKYkkOHQE1DLYp1UlT2/wqkS0y9FMkg+Xr6VITkA+/5Viy+da4c/d/vDoPrWjZ3H2iIN370PyEtdywWKk/pRnBB7H9KOq4JpoOOv0NBRn6v8rRzAf7JxTdMcTrIrcg4JHqOhp2sKwhU5+62D7giq+jNtnYEdVNbrWBzvSYl/pptY2kiyY1OSvdP/AK1Ps5mhdnjOehKnowNa7fMHHqKz5rERHzoV+TA3L6e4pQqXVmOdNp3Q6KUT3EzjJyVPP0q7ajCHH941nWr/ALsEHPJ/nWja/wCqHvmlMcCfPFA/nTSRkLTulZmlhe1Z97dEv5SHAHXHf2q8TngfWqlvaBXeaTlmPAppiaZDBbSy/M3yjt9KvxRLGuFyaAfTilzQ5Aoj80fiKbuFLmkFhTmkNGaX60AiJ17io3G5c+o7jP4VOwOD0PtURwBjGPY0ikYE+n2qv5qhYFJ6Z+UH29D7VsaJd7824A2IPlK9MfWoLu1Mh3KxXdweMq31HrRpata3O1wcHpjpW0JGco2N2iiitSAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACuK8Ym0jLPBOYpWGJFC5V/qO9do/wBxvpXm2tIDPKrF4pAT8hPB9xnpQBxUsTLIYwqGPOQSuQvtjripLOGRFzJKiRdxGmM1fmtZd4bCKPfirFrA4I2lST/ERkj6U5S0JjHUl01BGCy23lqe7ffP1rYhDHoMfUZqtHHjCjPHUmrcIA5GT+tcMzsirIuRBwAMA/WrcfHVVNVodxA3KB9RVxNwXhVH1FQUToi44UD61KqjsRUIcgDJHTtSmQYHIz9aYiyGbpk8ehpRIAOpz71TaXH8XP8As1G1yO5z7mi4WNAyKeD19B3oEm4dSw6e4rMe6C4pyXQJB3AMe/8Aeo5gsaStkYIBzxn19qWBEgGUAUE8gVSW4w2ecHqKmily2fb9KdxWL2QenT+VIDubntUaOFJz09Ke3DAjn19xTuKxHfW/2i2aNT838JrO0uOQXDb1IKg7q1eSpHcdP605AM/7wzWiqWVjNw1uAPIPfkGnRnKrTAMgjvwaS0YsnPUEioWhbIprXy2LxD5c5K+nuKsWwKxID1xUmeKU8D6VdyEtQFFIvSl60rlC+1NNKTionkwMcUmwSFL/AEFN8wH3qtLME5PQVRk1IBtoOT6KKhyLUTWEgB6mnJLk4waxhev1Kso75HSrMd4CO2fzo5gcTWB4pfxFUUuww+8PxqdJCRz09RVpktExGfY1FJyP8kVIST0/SmkN7fShsRVIdc4BINQrJMjKViYc9hzVzG1iD3pCOP4cerURbBq5INQcgfutv1NXI5BIuRWS7hVznPqat6aw2sN2SecVtCbb1M5RVi7RRRWpAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAVl66ZYIVuoXKOh6g1qVX1CBbmzliY4BXrSewHMjxlMi7ZbdX7FgcZrmtSu1uH3KJirHO1wDs+h9KdOrrM64wQcfWhCkgIPykdQayUylqZ8EW9smL5l/v8YH0/wqcz+WdoYMSekY/rVl7ZXX7ivj0IpgeKHjykRvU9/pQ5XQ1Gw1beWZgXbaP7oOK1bWIRgYPFVELFhwFA7HkmrceD95j+Nc8n0N4otIVHQgVOJQBjr+FV0bA7/984p+7PQH88VJROJB/ex+ApjTKueT+NQNJjqwH+7WfqF9HbxO7MqKoJLMcAD1J7UgRduNQSIfM4H41ly6lPISIomI9TXjPjb4+2ulXUlp4dt49QmX5Tdyn90p/wBkD7314FeeSeN/HvjqQxRX+pXK55isl8uMfUrx+ZqvZsHJH1RHNdtzsT6FsVK9/NCo822cL6jB/lXysPh/47uBvVZlf0e++YfgCatWUXxf8KsHtH1KWNOTGJBcLj/dPNNU/MXP5H1PaakswBR8/jWpFcHhs+1fO/hL47281ytl4rs/7KvAdrXcSsI8/wDTSM8r9Rn6V7JpmsJPsZJEkR1DKysGVlPQgjgj3qGnHcpWZ2Uc2/DDOR2q1C+9Oevp71i2kwLgZOD0IrSglx1HsapMloubuA/407IH4ciohICxBPH+NKrcjPb5TVXJHEEPjsSR+dLCMM2P72aQHI5HTH6U6Phm/CmA9TlfzpW5X60hI29KVj/OmIXOPypN3NJnp9abnihgKzDr+VZ97dCBM9T2HrViaTb16CvI/jL8Wk8E2aWWmBLnX7xcW0ZAKwL3lYfyFQ9dEVotzb8afE3w94GiV9evT9pkG6KxgG+eUeu3svucCvHda/am1Wecx6Do1hZxDgCdjNKfchcKP1rzuA6El5LqniSS/wDFOqXB3yokvlwBv9uU/NIR6KNv1rq9H+LVho4WK18EWVtAONttcKrfrHz+Naqi+xDqpEkP7TfjmFgJDpeM/dktiP8A2YV1/h/9pu2uTHF4j0hInbhp7FsEe+xuv4GpdE8deB/GxXT7uNLG6l+VbfVIU2SE9lkOUJ+u01m+Mv2ftPuw82jqdJuxyI1DGEn0KnJX6jp6VDhbRopSvse3eG/Euna9brc6ZepdQkZ3Lwy+zKeVNdNDLx7+1fGPhLxNrnwq8Rrp+rRywBPvKDkFCfvIf4l9v619XeFfE9n4l0uK9s5o5FYYO09D7+hrPWLK3OqRtw6/nS5xVeF8/wB78RVgEgdCPpWlyBr4cdjUAR8nJUD1NWCvqPxxUbIM/eWgDNumU9yVHU+pq/ZTJbxgcszDcxHr2FLJHHjlQfc1GBnkcD0FVzmUtC/Del2CuACemKtVjW7GS7UYOFP61s1tTk2tSAooorQAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKAOW1DVb7T9UlXcCueFPRh/jVm18TgqVuU256OBkD6j/AAp3iqwElv8Aak4dBg+4rkEvOfLkOD0BPf2rJtpkSk0yxr6W2WuLd0Ac/Omfun29qyTKQ+clXHQ45P1qW+iFwpBTd7ZwfwqG0lds2837zaOCw5A9KzbsODuyQTlx/Dkdfl6U9VDMCSv4AU19O3EPFIY2HSpEhZT+9jG7+8o4NZuXY6ox7kyCPPJGfc81ciYjgH86qxkLgKoH4VZifH8TH3xUXNLFkDAzyaQtn0/E0zccdSaieQrxgD6UrjsQaldpaQNLI4UAE5NfMvxU+J8/iq/k0iw/5B0Mm3Kgl53HGOO3YDvXpfxw8UDS9B+zrM4nuD5aRo2N3qTjsK4X4LeATMV8T30RcklbFCPugcNLj1zwPxNXDuyZdkT+Cfgkk8Sah4mRmdsMmnqcBf8ArqR1P+yOPU9q6Txf4y0X4ex/2RY2kFzqSKCLGD5IrZT0MpHT/dHJ9q3fiL4x/wCEB8Px/Y/LOs6gTFZBhkRAffmI7hR0Hc4r54vJFgikuLiSSSR2LPJI255XJ5JPUk9a6aVLn957HNVq8nurc09Z8eeJNb3fadVlhhP/ACwtD5Ma+2F5P4msBb3y5Q66hMr9mE7A/mDWXK8l026UkL2jHRamj2quMAcVvZLZGOr3ZqXuuXmoxCG/l/tONfumdsyx/wC5J94fQ5HtXU/Cr4hy+DdRh02/uXl0K4farydbKQ+o7A9x0PUc8V6r8IP2aPDviLwhZ+IPEst3JPqMfnQwW8vlLDGemSOSx61578bfhE3wy1OIQSyXWlXqt9nmcfNxyY3xwWHUHuM+hrOUVJWNIycdT6Z0i8WeAbSCR0wc57/5+tbcMmRjuR1r59/Z+8eSappkmg3kpN5pwCxsx5kg/h+pXp9MV7zaOZIxg+9cLXK7HYndXL6P8w9xj8uRVjOcH1xVWI/MMjnrUsZ+Qr6U0xMsKf3n1p4PJ+lRA8g04nDjHoRVCJd3b3pSfTpmoQ2fzp4OevrRcVhxP54ppbaPp0pckLUT5C5HcZoegJGR4n1e10LRL7VL19ttZQtPKc9lHT8Tx+NfBniHxPeeKPEF5r+pszz3khZIc/dT+FfoBX0v+1T4nbSPAtvo8blX1e6CPjvFH8zfqVr5TjwzFzyx7egrehHqzKq+heiubiY/NJ5Y7KgHT6123w4+HusfEfX10rTLhUWNPNuLidcpDHnGTjkkngDv7YrhISRyDzXsf7PHxH0rwF4muhrMvlWepwrE9xjIhZWJUsOu07jk/Q1u20YpJnSeM/2a9T8NaVPqFlfxaxbQpumjMPlyBe5C5II+mDVn4QfEg2Nxa+FPEsxuNOnIisbyY5Ns56RMx6xn+E9jx06ey+Ofib4U0Xwfe6hJrVjcJNbukEcEyyPMzKQAoB5618fWGopqtkEkUKceW+OqsO4/Qg+1NJT0ZMm4e8j6N+LnwptvEekvF9yVMva3OBuhl9D6qeh/OvKfgT4ln8OeKZfDGqiW3ldzCAp+5Kv8JHQg9Qa9u+D/AIvk8d+AkTU2Emo2DGwvCerso+V/+BLg/UV4x8cPC0/hXxlpviazBQSSrFK4/wCei8o34jiuKpGzaOynLmSZ9O2rrJGpDEgjqOKuoRjiuf8ADV3/AGhplrfIWUXMKzY7cgE/rmt2NtwxyPcVnFlSJs4FITxwv40Y+v4U0kjoMH9askjlBZuTgCopGKDIHsKk8sbiXII64H9aqXc6xgsTjPT2FSjGaLulxbpWkzwvT8a1Kr2bRrbIQNgIzg9amWRHOFYE+xrrgrKxI6iiirAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigBsqCSNlZQwIxg968y1uza2uH2g7cnGf5GvTg6nowOK5zxXo7XELXECbzjLIo5z/AHh6+4qJomSujiIbgOvLe2e49jT8jOR1H5isx12TAtnI/u1eSRXUBj24daxkZJmhDL5i8D6gilclfVR7ciq9u5bgsNw6MOQRVoMGBU/KfSuVuzsejTldAm5uoB9xVmMFMZ6Gq4QHsR7ipVIBwSeKdzQlLNjjk9eagmJ2ljj8aezkZwePp0qhePhCzMWpNiPnb4qxTeJviVa6HDM8rOyQk44Uty2B2wtfQPhrRYbWzt7W2jVI40WKJRxgDgf4/jXkfh3TF1H403N0y58iCaUfUgKP6171p1uYAhUZCDd+QrVa2Jeh8v8AxW1Q+IviJqkqMXtdOI0+2HYKn3z9S38q8v1q9L6iYMkpANuP9rua9BtYpLtri4cL+9uJZHY9cmRjXlt2Wa6nfPLSMT+Zr0mlGKSPMg+ebLCv6mrERLH/ADzWWsxBXipobx1JGRioubNH038F/wBojTfC3hyHw74niufIs1K2t1Am8hM52svXjsRniuY/aC+M1j8Rf7PstEt5l0+wkaYyTrteZyNvC9gAT9c14cdQcEEHGPTvSG9aQ4ycE0kNnWfD/WD4X8d6TqKufs00qwS+8cnHP5g/hX2jplzhV4yQen86+FY1aTRIplOHjJAPptPH9K+0vB12dT0LTrzOTcW8cmfcoM/rmuXExs0zfDyumjro2+b6HFTLwcjvVSBt3X2NWIXzk56nisEbE7HA49f50pfofc1DklfqCPxpQ2VUjoTmmKxOOPSnjoKiJwPringkZPWqQh273ppPY+lKOnPWmMw60Ngj5Q/a9v8Az/Fmh6eG+W3sWmK+hdz/AEArwoSeWVAOCOteyftTh38f+aQSI7O2QH2Kn+teLMuRkDiuuGkTmk7sti82KcYJFSrfYw3frWdjjNSLngVVybFyO8AZm2qpJzxXQeEH+0Xd3EOcxiQAeo4/ka5QqcHg11/wutnn1i8YIWEdtg/8Cbirg7Mir8LPoH9mqVrbxPrtgWwl1aRXIHYsjbc/ka7z47+HE1fwDqrJGDNaxi6iOOQyHd/KuG+BUDR/EO+baQI9OYN7EuMV7D48IfwrqofG02soOf8AcNY4m17l4RtxRh/C6Q/8IRoxfcCbcEYPYkkfoa7RXBGev0Ncb8MI2XwRokbjlbOHP/fArskjTHAz+FcUJaHbJWHggDJ6U0tgemfTrUmPY00qD6fStGZlSaY4wAT64qgkM91ciWUBI0PyqeST61qSsF4GB6moM7R3ApR0MJsRlI+ZmZvqc5q1pQMkrvk7U4+prPaVpXKKRk8Z9BW7ZWwtYBGMk9STW1NXdyUT0UUV0DCiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooA5LxDFPY3W+MyCKTnIboaoSateSW4j88so5U/wASn2NdvdWsV5C0Uq5U/pXnmuWs2j3LKOVJ4PY+x9DWclYiV1qjI8QPO6idLbzJh99k43+5HY1R07UILlsRttf+KJuGU/StFpluR/db09Kz7rTIro5K5cchhwwP1rKWxkpa3NCPKnKgEjuOD+Iq/FIsygEZx69axoDPD8sxMwA4f+IfX1rQt5CwzHtP8/yrjm2tzsptdDQUBDwTg+tLtLGoxJkcsV+oqZMMMjB+hqVI60hNr9Ouar3kDFDwAauqMnlcj16VHKmQQd3PqKrmCx5joFiunfEh2xg3NjIAT3IcE/zr2PTgr7VY/eO0/jx/WvMPEirpGvaXrLZEcMximPpHINpP4HFd/YXOUAzyOOParoy0JqR1PnGHSvslxfWsrFDb3c0TIOrEOevtjH514tr9nJYa7fWjjHlzNgexOR+hr6g+Iehf2P46fUAoFnrSearHos6jEi/iAD+deafFTwJJJAniGxhaTyU23SqOTGOkmP8AZzg+3PavT57xR48PcqtM8eFuxXd0pgjcsQAa1xbeYuR+FM+yY6nmkdZnCByOnWmvEU6tj2rSEQVvp3rT0Dw5J4k1NLVFIhTElxIB/q0/xPQCktRSaSuy1pumt/YNnCykvcfMB7u3H6V9Y/Ck58B6CSckWqD9SK8HisIV1j7QE22mkW73sijsEXbEn1ZyiivoDwJp0mjeGNH06QZkt7SJH/3toLfqTWWKa2KwmqcjrYflx7Z/KpozgFR9KZBGWIIzz1HeraW44Lcdj71yWOtsYjZGTUqxnaVHODwfapFhRf4evep0QAAVSQrkAUnGRTwOas+XjHFGwHHAquUnmK7eg+lRFDketXDDzUZiGT+lK1w5j5p/aJ8MtqnipEwB9s0xfKY9PMjcj/D86+dVsmDPDKjI6MUdD1Vh1Br7b+MPhG41jRbfVrOIy3mlSNL5a9ZImGHX34AP514Z4m+HsHieFNV0WaKK/ZRkSHbHcgf3j/C46Z/Ouum7xscdSXJUd9meMmzWMD5eKEtcHIUZrW1jStT0O4+zatpt3ZOv/PSMlT9GGQRUNlHLfTLBZW1zdTMfljhiZifaqKurblBo9qkthQOST2Fe1/C3wSdL8MvqN60lvc33+kbeA0ceP3Y57nr+VQ/D/wCC08t7b6r4thWKBGDQ6eCCXbqDKR0H+z3716PqFtNrmqRaFo37y6mbLSfwxDu5/wBkfzoic1afMuWJufAfSGxrevODtuZVtIWP8Spyx/76rqviXeFPDF7bp/rLlVtkHq0jbR/Wt7RdJtPDOh2mlWnENtGEUnqx7sfcnmuZuoT4l8TRRIN1npT+bIez3JGFX32A5+pFcmInfY9DDU+VJM39B09LDTre1QHZFGsa49AAB/KtccDoKhhTy12ipgQOgrGGiNpO7AkdutMbcq4VSfU0rPjuBVae5CDrzT5jN6DJHKHBOD1qpPOSeoAHX0HvUE94S2yJZZ5D2jB/nTrS0uHfzLmJFUcrFnIB9T61cU+pyyd9jV0W1Vz57dvug9frWzWMl1LAvy7F9TjrWnaSSSQhpFwTXTTatZFE1FFFagFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAVm6xokWqxNzskxjPY/UVpVXvr1bGLzXR2XuV7Un5geY6ro1xpU/lTJjup7N9DVHzWRhuy2O44Irs9d1+G8j2xKsiEfNFPHlT9COQa4i8kmjkLJCjJ2UNgj8e9YySZjJJO6Lf2kuAwZCPRhj/Jp6um7OMH171lxXRPDRyx57OM/yNX1gMi7iin3WuKa5Xqaw11iaMT56SFfrzVpDjkqrfSsmOKQcFDgd6uw+YuMk49xWTaO2nKT0aLwcHjBHsRSsSwA6Dp9aiRyezY9ualVuo/nS5jexha/o66laTW8ybopFKnHp/jVDwjqk8aNpl6T9stAFJI/1sf8AC49eMA+9dd5SuMMvFZmp+G47orPA5huIzmOVR8yHv9Qe4pwfK7hJXRa17w7aeLtFk0y6cxEkSQTqMmGVfuuPX3HcVwFh52k3jaHr8JtbqPOGH3Zl7PGT1U//AFiK7Sz1iewIi1OMQOOBMv8Aqn+h/hPsa0NSi0rxDYi21G3iuYc7kJOCh/vKw5U/Su6nVVjz6+H59tzwjxZ8D7a+eS+8OXMNi7kubdwfIY9yuOUPt0+nSvPrv4TeNbeVozpUM2BnfFdIVx+JzX0i/gnVLF92ia2k0QPyw32Qw9t65B/EVUudA8Xux3aXp8jHq4u1wa3UovqcjVWOljwTT/gtrk2yXV7200+A8lIGEspHtjgfjXWQ6VZ+HraHRtEs3eadsJCnzS3D9CWPr78ACvQZvCOuSAHVNT03S4e6w5nkPso4Ga3vD/gS2tkdraCa3SUYlupzm6uR6Z/5Zp7Ch1Yx21HGjUqP39Ec54S8CRtCtpcFLn9+tzfzgZS4mX7kK+scZ5Pq1eoW1ns7U+1sIrKFIoUWNEGAAMACrsSjgde/SuRvmd2ejFKKsh8KOMdCB0q6pbHJGPaqy4AyTmnKwHtmhaA9Sd2Cr2/OvI/Efx6j0vX7/RNPsIjLZSeVJNdSEBmxyVQc49yRXq4bI5GPQetch4z+FnhvxqfOvrTyrzqt3Adkq++R1/GqYI5e0+OFx5Uk97d6VGqgkIsDszdfQ8CvSfA/iYeMvDFlri2kloLkNiNz2ViNwPdTjIPpivNvC37PWm6fqklzruoSazbRMPs9q8flofeXH3yPQcV7HbxpDGkcaLHGgCqqjAUDoAOgpxfcmS7Em2ggegpcj8KOMVROpHIgZSCM5rzHxX8MXjuZNS8OzR2jyHdLbyDMLn1wOV+o4r1AnigcnpQm1sTKKkrSR4Uy6lpYEWr6Bd+TnIkt1FxAT6gjI/MZpYdcsojstdOvHdm3BIbYqSe/QCvapdMgkcyRGS3c9WhO3P1HQ1A1pqUQ/d3ysP8AbUg/oavn8jnWEXRnltroni3xFiKKxGi2TdZ7vIYj2Tqf5e9d34a0DSfBtm8dsTJPJgz3UuN8x9z2UdgKuvYapL9+7hUHuqEmkj8ORSMGuZZLjH8LHC/lUSqvZG9PDwi7sq3V9c60xt9PJRTw9zjiMf7Pq36CtLS9Jg0m0S2t02ovPXJJPUk9zVyG2SFAiKFUdABgCpcDGMmsbN6s3v2GAcc0h3GnEDsajyectxSaGhfK3cF8fSmfY7bHMe8/7RzQ80cK5LqM8/eqnNfr/DIoH+ycmrijObXUfLIkJZQFjUegxVVr5F+78x/IVUuLwuflAAzjJOa0dJ0lrnbPMrIo6Z4J/CrSb0Rz7st6bavcN5033R0BrYpERY1CoMAdqWumMbIYUUUVQBRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFNliSaMxyKGVuCDTqKAOM1zwzLC7S2cbmPrtByB/WuYuonTIeI+4P/169arP1fT7S5tJTNECcfeCZI/KocSHBM8nLIpP3k/UVNBLtbKsMHuOR+lO1SwitXYrcLLj+EIyOB9CMH86ylurbPEoU+6kEVhOKaIi3B6HQrLwMqDn0JFTxTAjByPqK5+O/UH5ZlP0zV+31Cdh8kO4evT+dccqNtjvhiU9GjYR06hgP0qZZFxnzBx3qlDLIVy6qpPvmrKylVwASahxsdKldF6E+Zgpz/wD/GrCIT1NUY5JDjr9M1YSRxgfKPUUDJZLOOdSrpuz1BGay28KWpYvAXtz/wBMmK/p0rYjdj2J+nFSh1XrgfXk07XFcxY/D9zHwuozY90U1cg8Ps//AB8X1y6/3VwufyrVR8nP6kU9XUAjr9K1hEzkytb6PY2p3Q2yCT/no3zN+Z5qUxDJYnP0qUSDpUTuCTk5HpmtTMYdpJ4yaaMk8nj2odwBjg+w6UzJI4/nSKJSwOFzxnpSliMj86hyFyAfm7mmSShBg5FFxWLYl5xgknsakVst646mqAlKrn+I9c9h/jTmnnBxborO3ILfdH1pXCxpxuu9lz0xU4bB5xXH2nhrU9O1K61aHV5Lq5u2UzQz8RHAwAgH3cDiuit7iZ4x5sZjccEZzVcwnEv78e4pA+ePXpUKuTmnbicc9OoNO4rE4bIoz0Oaj3Ajv+FAbBznincViUEfWlz71EXzkH60m8EdT+NO4rEgAo/Gmbx3pGYetK47Dy2P/wBdRM7e34GkMgA5qJyxbAbFRJlJDmcAc8e4FCyKR8rDH1qq0sqttYKPqKjk805wqjPoxBqEUy3LMiqQcH8P6VnXTxvhVtY39yAMflUDLfRnIlWRT039R+Iqo0t48gTb8x4GOc/T1rRGE2y9bAW5Lv5SsTxxkj6CtrS9Re4fyipcD+PGMVR0zw/I4El2xUH+EdT9a34YI7dAkahVHpXRTi1qYj6KKK2GFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABWZrVjd3cJFtcFeOU9a06KTVwPLNQsbiGVln3kj1J/rWbJHGhwcKfpXr9zZ292myeJHHuK53VfB2nyRllumtwP7xBH61m4E8mpwSvCGAyufrirSOFGBVS902S0lcRXFnOoPy7Ccn8KWCO5VfmkjA9MVyyh5m0NOhoB2xwD+JpwnC4D7QfrVRUkIwzk/QVIE24AOB7Vk4nTAvRz56AE/SrUUkpOeFA6nisxZH+7Gy+/fFTiXaoLktj1qeU0UjWjk3DIbPvVhZ1jGc5z/AHaxluXY9lHqTU6XixqWBYk8ZoSE2awnbuuPYnFPWfnbwT6VkwzmQZ3YHoOTUyzgZ6IPc81omSy+05YEIOehY9KaJCF5PHr61USff9wlv9o8Cl84IeWLMfzp3FYssw4PQelAYk5PAFV95PzHr+i0qyc4ySBz9TTuIsZ3c/jTjhsE9f5VEH9eppdwPHTGKLgSjBGKkiI3YHaoAw4HYd6UOR9KQF5ZMgAnrnr2p4I+97c1SSUgAk96m8zkD8PxFO4rFkMvBpVbHeqxkOTThKMZ6U7hYshiR6j+VIH3ccZ9D3qs0h/h6+opRJuxjn6d6LhYs7/4TnI9TzSGQ4J6/UVXMgbknpQJe2Rz0J9aLhYmEynocH3oMuTjOagLZOGGGqJ8474/OlcLFhsE/wAQ9uKhdmGeTmozICMbsH1FRPLGpG5iue/UUhkjzhQA8mM9mFQvKFBxu2nurZFNFwvTcjD65zVeRbZmLBUB/wBlsfpVJEu41rlnk8tDvbsAMt+VadlpV+MP5QRjyXY8/wD1qTQpdkwWKBWHdkX+Zrp63p01uYzYyFXSNVdtzDqafRRXQZhRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABWZquhxakjHcyuR0z8ufpWnRSauNOx5rf+GdRsmb/RWdP70ZyKyM+SxBUKw9ev617DWXrOlC8hJht7ZpP+mkYbNZumilNnmEl04HDPk/3VpsYunGWBVf8AaPNWdW07VdPuGJsHjXr+7J2//WrL/tC8VWJhZh6KefzrKVK5oqtjUjXAxn8qcAg5YtWbbXzOuZRKpP8ACxzj8qsrcFvuKT7ngVi4tGqkmXFlQj5VZqlWTOMjkdfeqSTDPzygn0UcVY8w7SAvXueKmwyybhyCAQAOw7VIjnCn73fJ6VUXqCzD2BFPZ8ZBbr+dFh3LguWbJB/z6CnLLg8EA9z6CqSsOMcn9BTlJkOT0HFAi8s+8ADOB0z3qbzTmqW8KQv6+lSCTHU59aYFwSgcmgytnnHrVQzc7T0HJoE2OTnP9aQFwzHOM+1P83Az68VRWQ5HfAyaeJPmA9KANBZMphTzUnm9GNZ6SkHv9acJxsJ68UXAvrIQMZzilV+MA57iqEcxDDk4HrUgkwTjjuDRcLF5ZQT15/z1pDKPTP8AnrVMygnceM96USE9ccfn+dO4WLZmVmHzZPrj+dAYEkHAPvVRnyOMg+9LnC9ePQ0ATOX3YVulM89weevfB6/Somk4z84+lV3uUGVdlJ+uP0NAFgygtjk+x61WlnAfDRyp79QfyqrJOZHCRvuPZSMn8D1q7p3h64vXDSMVU88kmrjFsmUrDFhkvW/c27SEdwvSt/S/DkSRCS7TfIedp6CtPT7BLCEIpye57VarphSS1Zzym2NjhjhXbGioPQDFOoorUgKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAbLDHMhSVFdT1DDIrgvHw8N2NuzNA32zsLZ9hH+92rofEXicaPbuY4d7DjdI21M/wAz+FeLeINVu9UuHknKkdQoGFH0H+NUo3JlKxnSa6kLbriaRV7bXP8AIdasxeL9NICmZs/9NDiuaud80vlpl2Jx8qgAVGdIhUnzgzuewpSpJijUaOwg8aaeSEhaSU5xiGMmta01Wa5+YWckSno0pGfyrz2GARL+4lnGOPkfAH496sR3mqW+f9IldT0DOQaxlRXQ1VU9LS6Ea8li3Ugf/Xp0F00mSykDtmvO4Navk5FvHuHUl2atCHxDqRXLxR4PQrkk/rWE6bRtGomd0bpegySO1PW4YAYwM9fauStdZWQgyy3BI/hwAP0q/wD29CVAUr9WJrLlZpc31mzz1A5/GnLNk4JI9axI9TiBz5u4j+HFTJqAkbhuvQLyaTGbRk6AHFCvvxg96zvtBA3H+EdB6/41YinAAUAbu57CkBdDknHQCpd4zmqMc6hE5yWyf1xU6PuySc4oGWBIQCc//XpUf8veoYiSuOhB61JGQ4wRjHUHt70CLHHBHalWbgqf/wBVQCRgSME4/Wm+ZtY7weeh9famMtg/LhTnvikL5xtYAjqpOKqbmBIUOV9D2prb5MLjH15NK4WLBeVCep9j0qGS/I4wdw/utSi0mb+JwvcZpFsmQ5K7lHp1H+NArFOTV5d21UYnvxg1BLNcTna6AqehIzWx/ZYlAZQfY44qaOw2Pjbhu47H3poY3wbFDBfEtt3kYG9cgj2PUGu9Ax0rlLXTVMiSxMEkQ56/pXVRnKKT1xXXQeljmq7i0UUVuZBRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRQSFGSQAKoT6vFG2yIeY3r2pN2Av0x5okOGkVT7msK5v5nBaSQBf7oOBVL7eVOY0BPqqf1NS5k8yOtDAjIIIormItSvH6Mf8Avr/CpBfXROCWz7E0c47nR0Vzq3V3I21PMJHUKaQS380yqJZUPQdsf401ILnR0U2IOI1DnLY5NOqhhRRRQAUUUUAFFFFABRRRQAVz/iLxUukoyW8Xmyjgu3Cqf6mtDWNattHgLyks5HyoOp+voK8t1jVZtTuGnuCzA/ciXgD2Hp9aqMbkylYz9Y1C61S5eaaSSWQn64+noK568t3O4uwiQdcHLfjWpO8j5BO0f3I+APqaz58M3lrCXI5Pov1J/lWxhd9ShbWyGMsiYLnCk9QP/r0SWiXD+XklR128Af41cSBwXZjwBhVHT0qxBb5nVQAFjAYr6ntUspFBdNwdiKURRghRgn8e1Pkskij+ZMf7K9T+PWtx08pQFXLnnJ7e/wBagSyLkBxy3zGsyzJXTmlVQBgf3R0rS03T1kTDDuR+Ht+lasFmiWu4Dkggf40+CDyWO0Y3DI+tZ1FdGkHYrHSk3eWqgf3iO1MOlDghfmbp/sitqRQEVgMZ5JPfrip7W3EsYYjrwOK5XE3UtbHOfYQjMFQkKefUn1q7bWSvuO3knA+law08pcAkcNx+NSGxNuCyAFf7pHSotc0vYpC0O/azFscgHvUiwtGxBwAckZ7+1aMUQlQEj6+xqc2u8bO+PTPFQ0O5mLb7gNo+malXdE3zg/UVa/s6WJspkgflircVqXyMZPoe4pFFeMA4bI54JqzHDvQlexzkinpYKTgDaentViGBrZgDgqTjjp+NOwMhW1Lru4X/ABp62pZTnBx2xV0WZLErlRnlWqwtqvDEYPTPSmkK5lpbFusW36HP6GpYrRXGDgg+o4rUFsvIAwQeQR/KmSWiyIem49xwD9aHEVykLXyuOfQEGpVtSyFmUHHcfzojDx/K6lgOOev/AOur0OCOueM5osNspQKI3GCGRuoqZ7fhGOA244x6VLLbgyYXgkcehqVkDxrwc/yq0iLkMkIYb1HzDg1r2zB4EIOeKzclHUOPvcZ9RVmyfZI0fY8itaTs7Gc1dF2iiiukxCiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooqvd3a2ydi56D+p9qGwJZpo4F3SMAP51Wl1FIkDMpBb7qnqazp7ry1E8+XkblF9vXFZc96PnmnkHqzHp/n2rPnJlKxdvtSkuM7jhBzgdKyf7ReRisABHdv4R+PUmoBK+pEO4ZYCfkj7ye59vauk0nw+qbJ7lRkfdjxwPrS3IV5FOx0ue8G8g4P8AG/T8BWvDoVsmDLmQ+/StIDAwKKtRRokkRx28UQwkar9BUmB6CiiqGNMaFg20ZHfFOwPSiigAooooAKKM5ooAKKKKACiiigAps0qwxNI33VGTTq4/xj4iZFaxtsjPDv6+wppXE3Y5zxJrjandMQAIVJ2oD19z61zkzEBi5wTzz6evsPapJphksM8dD/Wq6IZW3O2cnP1PrW1rLQwvd6ilAIgVB5+6Mfz/AJ1T8lUOcMef4upPsK0uFYDqe49qlgtQ87MSQcZ4/kKL23CyMpYpmfYIQEPO49asxWO07uQSdxJ/z0rREDednaoXHJPJzUptpMcgBT69TSbGjOtoXdy0h3Enj/61X4oB5mSM846dhS2kGzdv52HIwKnA8kkAZIXC/U1JQgiO3BHHpjpUrQh4do4x3Hr6VKkX7tA3JA/WrUUe1WCgYHXjqe9SxlJbQYCHJH3jmr1pC0BZWGRnP0NTxwgsWZScYYj37VcEJBKheSAM/n/Wspq6saQdmMntVktg64B/rUbQl1JAzkfN9etXTFsjYfwj+dNhIXLEAKTj6Vjy6GvNdlN4isfmRrgp1A9KsQKJYwVHzLyOKttaCQkgYJH50xLTbhk44yKxaNkTRxowWTHBHX0qVbVQBtxkHIqvBO9u7K65Q849KuI6HcsbDY3QHqDSHuEtoJPnXAbGKjiiKEh17/XirNrMJFLe/wAw9D61Z8sFj0I9KdrivYghTZhQc5+6Tz+H0qddmNxAAPBFRzW/C4OB1H+yajidirxtjIOKa0FuLKSkoYEEEYxT1YHDA/e/nSLHkr9e9LJARnb2OaLAMI3PkrinKhjfIxtzznsamj+ZASPY0pT26fqKfKK5C8XfqM/kamQ5UE/Q0rH5G47Uxzgg9yaBDpoxJCQRyOR7Uy2LCSN8khqez4YD1FSWQDqQR91q0jqyZaIuUUUV0mIUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUEgDJ4AoAiuZ/ITIGWPQVhiYSyPcTsSi4JX+8ewqzez71ZzypwAPX0H9TWNcStjaDnByT6seprKTu7Eydht1ctPKzM2WPU+nsKwLib7fdMpJ+ywHkD/AJaP6e4FXNRufs1uxX7xwi/U/wD1qqWUQ2pGOi8D3Y9TSehluzovDCBrozzrk9EHZa6+sbQrQKN2MBOAPetmrhsb2toFFFFWAUUUUAFFFFABUdwjyQSJG212UhW9DUlFAGL4c0y8sRM925y5wqbs/jW1RRUwgoqyG3d3CiiiqEFFFFAEF9eRWFrJcSnCIM/WvKdYvZL66lkwN0hJOeiL6V2Pju48uGJTN6kRj/0I159IzbjkE5PIP6D+tXDuRN9Cjfyi2i3FfmP3QRVXT5pJywkJbacggevartzYSXtyGZsJgYH8X0rTsNMjhVVROOwHU+5rJOpKpzPZFNQULLcitrGSdPlUJgZJ9K1LezGwbT/vMatW9vsI+7sHGwDgH1+tStGkKjCgAHJyeKtt3JSVrldYETnj6nqaj8sGQ7ue/wBBTzHJJP54UgAYA9akWRAwDAqRztI6mncVjOI2TbCuFLbufSpFBeVCRgYLmnzxNIzEcFeAPrTTKI2c4yF+X8qLhYmg6k4OMnH4Vbh2rGQf4QM/U1TQgopGQSCcVZX5iFyR0J/pQBowEMVY4y7ZP4VZhy7NwPQVRttpCKP72QfTFXLV1l8wjO0EgYqGUWXCvGRjjnn35qEwHyIwRkBhu+lWVQFNuBnAA+lShQUOBx2qChIj8oJ5x+v+elOhA+cA52sSv481FIpWFkXoRx/PFLFIEZGPAcAE+lc8lY6IyuLNAsuCpxnkU1bbcAcYYccU+RjFIGzxnp6etWFZQQT0b+f/AOr+dRa5ZUjV4HPGVPX3qytyVcN1PQ09sK49P60j24PTv0o22D1LKyLKMDow/I1GyDzAR/EOaYke3DAkc/rUikk5bqDk1W4rEmBlc9RUhwef0qNhjGOmacOo96ZIABCRxgjmnLwBnHTrUJYlip6MMYp0b7kXNF+grBJwD6ZyPxqIPviU1JJzG34iqyZEK7f71LqPoPuCQEP91qtaeTzz161EyqxIwOeDUum52t6VtTWpnJ6F2iiitzMKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKrX0gWMIT948/QcmrNZl2TLe+WegAUfzNTJ6AUtRkMccanGVUyEe54FYkk4yT6DNaWtMTcSHtkD9Kw3cGOU56AD9azRlN6lHUHMtxDGf+WaNKR7nirumxEzR8fdG6qU43X11/sogFadiwE3/ATUzYqfxHa6TGI7JPVuTVuoLFg1pER02ip63jsbvcKKKKYgooooAKKKKACiiigAooooAKKKKACkZgilicADJNLWfrrOumzbTtBU7m9FxzQBwXiC9bUr2WbgqDhQfTtWRsGVQ8tjOO5p1zOWk8sDAHJHv6VHbAC6ln3MzsAnPQAdcVck7JRM01d3J4LYA/Ny56/wCfStBFWPgnaMcnHT2qBV3gAcd2P9KzG1OeWbckhRASFUdAPesK9dUkrmlKk5vQ6ONg0eUGewPTFN2NvXfGgU/xE45/GnaZc/a7WKQrguMkDjNW3Cz7Q0ceEOVBGcGhyk0nAaitmVmhkwSAjf7JzUP2aU7lMcm0/wAONwH0PY1vW1sSQ7Jn2NXDEFBG1QT7c1EqlilC5xc0htwEfPmA5VmGNw9Ky76fajNEciTI+jCu6v8ATBfRGOTyyD6rzXI6p4TvrcMbWRZ1znymOG/DsacaoSp9iKC7Bton6hlFatqw8wFjwenua5fTroCOe2kBV4WJwwwQD7fWuiRl+zRsCMcc+lb3uY21LjSGPaij5uR9KuWEvlxvH02Vmwy+YI3f7znJqe1crLIGOCRg/wBKTWgJ6m/vzGCMZ4H41IjbsYPyk8D6VRWcIhOM/c/wzU9q4EcY5+8Rms2jRMtEfw/itNkhJjygHHr6elOUg7T3x+tSKcZU96hq5SdirOd8OV7jcPYjtUYn822yDyOadcqQrYJAb5hjselVbSZQQDwpOCPQ88VzyjY3jK5owXImhyfvr1/xqwjB4uoyKybcYZ0LYaMlePTtVuGSSM7Tye1SnYpo0YnEiDI+tKy4w34Gq0Uu0Bh0zyPSrW8OoI6HGa0RDFZwD+NRh+HX+6ajZ8xrju1KP9YR1yKVwsOzl8kcbqcCBgelIGwD9ag83G7vgE0DsP8AM/cNnmmoSqKMc5qJX3Rqvr1qYDaQPcCtILUiTJX+5uHvVqw/1JOMZOapyt+5b2zV6x5tYz6itYLUzlsT0UUVqQFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFZEA36tcEn7ucVr1kJlNYlU8b14qJgZOuOUuZcjjOR9K56eT5Z1HcK1dJr8J8/JOVJH6jFc1KMOn+2pQ/UVCMai1I0w1/PzkSxqavWGfNXPXlTVCNgskTjsSjVoA+XIHXo36NUsUdHc7fR5N9ki90+Wrtc/ot8qSAE4SQY+hroK1pu6OiQUUUVYgooooAKKKKACiiigAooooAKKKKACsTxfd/Z9KMYPMzBfw71t1yXjwyCOFv+Wa9Pdj/+qmtxM4abjzJ+uW49yafZgeXG7kDjP1qrcuy2zoOfKjLH/eP+AqW0LPHC7qRsUYB7t6/lVTlrZERj1Zr2hKqTIc8bj/sj0qkmhKbhgZMxE5VBwfoTUqTKqjLdOSPX0q7DcbUJx8zcZrKpShU+LoXCpKL06ly2tlICKcDoAvFXLYomFwBjqao292piJjkXglSQent9at2iGbGAcHrT0sGt/M1YbgMAFz9f61OY8jjgnr60xFSMDpnt71JEctk98t/hXLJrodMU+oit/CVPpkVIIVb0YejAGkUZY9SR196nVRgYJHpUjOT8S+ELW/L3UC/ZLracSpyrezDuPeuSs7uSK2a3uBtlhkCOvpz/ACPUV6zIuVPTPoehrkfFHhxLtGuIVEcijG4D7vs3qv8AKtYzsZzhfUz412g/7P8A9erGP3hx3x+oqvaMXVVcYbbtYe4H/wCupyMfMh+8ox9a1hO7sYuGhcEh8qPH3Xxn881fiBaMBTyo3fiaoo4kiVB/GDt/3geP61ctpQ65/vJ09xVTCJczufnPIP8AOpky6DJ5Bwfc1WX5mRh/FnH+FToxVj6sP1H/ANasywkjJJ6FT+h/wNYd9E9u5ljBx/EvqPb3H9K3lbJYdvvD8arXsJwNvB6qT61DjcpSsZcF6rXSSE8SJz/I1qI//fSHGfUdq5mUrb3MZjOELMVU/wAJ6MtblnOHIAOSBwfUdq53ozoTvqaMYGWGflenQz7NyMenNUra4wrDOSjZH0qdzmVRjrkUXCxKTmPPTbjFTeZjJHfAqtJIFjYHHtTPN2qMkcgn8KdwsTpKdmc8Zqn9o/dg5xvYgfQVFPd7LLI5djhB6moUIbYF5VBtGe57mnGPMyZPlRpQAmRT0GcCrTOAT6g8VDBgOvoKb5oYynOAASK3sY3JGJdFjzguQtbEEXkxLGDnFYFsxku7dcjgg10daQRDYUUUVYgooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigArH1T/AEa/inzwf6VsVla9C7QiVQSF6gdveplsBW8QJmJJFGQ42fj1H9a5G8QurbOCcOvsa7C3Yalpb25P7xBgH9Qa5q5QKxJGCCTj09RWTImr6mLu3k4IAfj/AHWzx+ta1qv2i3BP0Pse/wCtZt1F5Lk4/duevZT7+xqxpd1tZkPXow/rSZkma9jJt/duef5Gun03UBIghmIDjgH1rk5s5EidfSr1rciaMEtyOMnt7H3qU3F3OqDurM6+isW31aSABJVLgd+9a0E8dwgeNgQa3jNSBxaJKKKKskKKKKACiiigAooooAKKKKACuQ8fyfurdMEhcsf5V19c942iV9LDEfNvC59s0IT2PNpnEUbZOCeSfVjViPaEVWIOBk/QVWuI98sanqWLn8P8impIdzL32gfrW1jI0NgjjeQk5b5jntgVYUefGGViqJ9zB6nHWsySX7Qrjd8i/r7Vq2TAQqCcuT+VRyLYrmZftLNYlSNRwSSf61rW7BEX+EtyMdhWXHKAgwePuirUE5Zsggk8VhOLtZGsJK92ayAsdx49B6e1TKCMr+fufSqyShFUNjPU47VIJcoXHdhn+tc1rHRdFqElWwT9D6ipxgj2JqsrDdj14HsamDYfH97kUIBwc79jYyOh9abKiyDt0xyM/gadIA4X69aQ8NuHG7qPWncDhtStG0nVsIP3Ehyuedh7r/Ue1SqvmQYHVc/jWz4nsPtFmXX/AFkYyPcD+orA026WVSRwx5we3FLmadw5botW4cttByB8wHvV62dfMDA4DjePr3qrAAJcr0PP+fxqwoCMvoGyPz5FbqpfQxdO2paVyFYYGFbcuP1FWg4Kgjrnp/n61VtF8xXUkkrkf5/CpoUZGeI+mVOevpRcLEwblT/EDSMoKFD/AA8j6UowSF74yDTiMkjGD0yO3vQJHLeJLeS2X7Qn3SQW/wBluzfiOPyo067OyNwegIP0rd1KBJ7KSKQblCkHHUqev4jr+Fcrpx8tGiYgkcZHQ+/4/wCNYVV1N6b6GzBcEMuON4x/Wrgn8y5UBjhBnGe56Vkq2fKAP8YFTQy5d5A33jhcdgKxNTSuZxI20HjPWqd3d7WmCHO1AAPQngCoXvI4iC5wqAux+lZME0t+CcnzJ5N+B2HQVS1FsaYkN1OsUbZSMBSfU961YowAFH8Jqnp1msBx3BxmtKJCsJYckHJrrikkckm5MsbhHGzegqvuIiIyMkCpCTImzGM5J9aqbi6cdyAKoRq6JarKpuG5IfC/hWzVXS4RBYxpjHGTVqrQgooopgFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFNkQSIyN0IwadRQBywZtNviF5A6ejKaTVrNJwt1Bjypuc/3H9/r/Orut2OwecB8g6H+77H2qhY3ixh4Zhvt5OHX09653o7AYM8WQUdSR0I9PasyaGW0IlQllX+Idh6Guk1Oye1kGTvRhlJB/EP8ay23xsSBx3XsaEzFxsySw1BLhABgnuv+HtVpQY5fMhbnup7isSXTG3/AGiwYI3Uxk4Gfb0q7Y6p5x8q6QxzrxzwT9D3pBF2Oigl82MEAY7qe1WIJXgffA2D3Q1kJK0Z3Rv06j/EVdjukmGGG1vrUO62OuE09Gbtvq8b/LMPLb17VfVlcZUgg9xXMHJHIz796lt7iWE/unyPQVpGtbcbp9jo6KyodYI4mT8RU41i3buQfetVUizNwZeoqsl/C/U4/UVYWRHGVYH6GqTTFZi0UUUxBRRRQAVgeNAf7IB9JFreZlUZYgD1JrC8XXFqdDuN0yFlwwAOeQaLgzzcsGuyvcJwfrWYlz/pl2gzlFQLn3rUkZRdyup4IX8sCstnDRFu+4hj34OBWr1MkalsgWJU/vDg+3etG2dUBPp1/Ssq0lJWBSemR+FWRMViIH3un1PWmxI0lkLMRzgDH4nrVyKQICAcEcAf4Vm27bSpduTlj71KJQI859e/c1Fhp2NZZ2kjALZY47960oZA6+WP4eKxrEkKhLDI5J/z2q1az8O3pya5prodEH1NdGwvOODyPpU+7KkA8gnBrOhuN5DH+Pk/XvU1vLnp0rmOguxybyfenyMCnYE/pVdSFc7eM8j60TTgbWU8Nhv8adxWEu8zWrlfvjkfWuCY/Y9SdUBVXO8D055H5/zru2kC/L2bIriPEObW4jmXpv2sD69vz6VEmXE0rabAXnGCR+FaC4fchOO/0rEglVgjr0bg/wCfoa1YZWZuuMr2oT6iaLdrIIbzafuuMH2NaQQHbzhlyPyrO8syeW4PzKSP6ir8L9c9Rg/hWnO2RypEjwfKHXtz+FOwGVJD64apUPyEZGKcqL93GAw6ValoQ4lS4gIwV4DcA+hrgLtTY6i8aZEZJZB6eq/gc16WVDKVPSuF8X2zWuoo4/1U3zD2fGGH8jj3qZu6KgrMqC78u3QHJY/zNXjcx21vnjPCqvqx6CsOW6SN97sAkQyPrVS6vHvJ4okJCx8kg9GP/wBaudGxo3lw927wxn5c7WYH72P/AK9a+j2ogAY8t0FZ2mW3zgBecDHtXSQQBCAASQMD61rBXZE3oSxDbJsHXt+NXxEEhKjrgc022t8TlsZxxn3q2AGz6VvKZioldI8Rs56n5Rmo9GtxLMgbkIN1TO37o89zUugR/LLLjqQBRGXNKw5RsrmuBgYoooroMQooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKAEdFkQowBUjBFczqekG1ctEdqn7pPQ+x966emyRpKhR1DKeCDUyjcDj4boiM280bSRH70Z+8h9RVK7tBGd8bCSM/dkH8j6Gt3U9DkjJkt8ug6KPvL9PWsdndCSxKk8E44PswrBq24mu5mFWRiVyGHJApS1vdoBMg3Do3/ANftVqQAHlQoP4j8DVS5ix8wyjeuMg0jNoesc0JAV/NTsGPI/HvU6lj0JB9GFZ8NwyHGME/w54P0q7FdAdGOfQ9fyoGrF+G9lhGHBI7d6uQ3MU3OVJ/Ws9LqI4DoD7jg05hbNysxjz/fU/zqWjeMn3NMSAZxJj2ccU0nPOxT7o39DVFROo/dukg9m4p6u+DvBjP6VJtGVyYsq9Q6/UULMU+7KR+NR7nx8sinPr/hTWlYDDFD+NLUosnUrkDHn5HoTmj+1LhP+WhUf7Jqk7N1CKR7GoWmk5/dY+tVzMXKjS/tq5Vsi4J9jio5fEV0VIMnB/2ax5ZueVQe9V5Gj/iJOemDijnfcOVF6bUZWGPMfB7HkfrWPqEzzQSxDc2VIOOgp8kkfZePck1nXNyXyACe3PAFLmd7ja0sQEYZXz/AmR7Y/wDrVWMQ8uVQMcsR/OnpcjzUUn7ytGfqDkY/OnZPz98816FKXMjhqRsx9oVIHPI2v+B4NWEkVrwR8YVN2fcmsyORobgY6HMZ/pSxSt/aDyFiDtXH+7WhmdBJMEjDHAxn/wDVTfPPlgnkgD9aqR3Hmysj8hemf51KhPT+Lt7EdqkZrwy7QwXuQgH860ISGUqp6ZFY1mwf7x5HU1eguBHtJ+6c8e9ctVNvQ6abVtTQt3dd245RSMY9KtRSYTr061nQSlgD03DJqxHMTvzxkVzSep0LYvCfIb/ZPFK78Eeh/nVPeV6Hqaa8/wB1gT0wf6VNyrFq6lxGWB6YbPpXIeNyDbSupxt+b8jkV0c8wZHTPWM1zHigs9jdsBu2RlgPXik2CItIuGktlyfRhXQWr7fnz0NcpoF2ktlbzryrxq4/Lmujt3BBGeCKQzbt5N4YdCuG+mK0UKsAf8+9YVlN867jweD9K00mMcSsT80bc/TOD+hFUmS0aac8euRUqnI6+9VlPUryRz9anVgQGFaIhjm4Oa4/4gApYxSn7oYqW/usOR+BGR+ArsCDgj8RWF4stEvdFubd/wDlovyn+638J/PiiQI8hnvzfXEdrEx+Yh3P8hXQ6VY7MHsGrmNCgC3ru+dwOOa7vTEBSMnoMt9TWTNUbWlW6o26QY4z9K1rRNzGU8Z5A9BVOxj8wDPOT+daUR4PHfiqiSyeP5I8jqTSk7Vx7UjP+5bA5A4+tMlkGJMH7uB+NWSiFlMrCFeCzYH41t2dqtpAI1Oe9ZukxebdySnkINo9jWxW9GNlcyqS1sFFFFbGQUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAVmarpa3A8yOP94OpXr+XetOik1cDhLm3aFirqV/D+hqqqyLny2BB6qeQfwNegz20Nyu2WNXHuKxb/w5AEeSFzH7HkVi6dthWOTlSNh/qMHuoPT8KrlQR+6kDD+6/b8+a2LnT7uFc+X5qf3o8OKyLiKORjuj2v6j5TUbCcSLzpY/vFkH+0NwqSO7U/ex9UPWq5WSP/lpIuPUcfnTTcAcv5bH2PNMnVGgJl6q65/I083k6jILEVmfaYz95SP+A0faoUHEhX8xSaGpM0RqM45YL+PFPF9KTwI/zNZRvXB+W5H4mo2upznE2fpU8pqqhsPO7dGTPfANQSOQfmdR7E4rKMrsB5kpHqOc1ItzDEMRxs7euNxqWjWNS5bLZP3s+mBVaW5SPJ2Nn3qCW6mcfd2D/aOKqSyg8NIWPoBxSsN1ESTXzOfkUn1LHOKpXFyzAgtx3PtRLKMZyMDoMYUVn3NwcFQM5/WiwOdlcjkuCsiEHgMGFbAkDJHIpIUHk1zcrt95uO4/GrdjqIiikSQk+WRIR/eXo35cH8a6KMuVmVT3lc1LwFBvX2PHqKRSWaKQdDx+FSylTHjO8Hof5Gq0Tg4jB2k/OB7jqK7LnNYuq5WRW6Erj8RVqKbEW7rkZGfXNZNxciEjIBVmHPoatRShkbBPymgDXSYIyNnp8rAVZEu9SinlXrHt5d/7sHgndn0FXbeYP8ynAPH5VhNaGsHc2rZykYVjnGRmp1lAJGcbRWckpCqSfr704y7pJGJwAtcMndnZFaF43BBB7Ag0ryAfQNVEzEqOcZoluAGCk/fyQKkosPcbpHbPG3A+lc/4gvRFY3LbwGZQoz64qe71D7OjuzYHI49a4/xjqW6AWyk5ZlH04oQMb4U1Ex2otXIBt5Co/wB1j/jXeWsgCr9MV4/DNLasZI+pHIPscg/pXp2ialHqEAkUjcDkj6jNKSBHRW5OFbOMjmtaOcSKQe5wT+FYsLbCOny8YrQjYchejZouM2bcshXJHP8ASrkZx8vasy1m3ZGemHH0q1FJ8gBJypxzWiZDLpbA45281Q1qI3GnXEcfDtGdp98ZH61ZWQhvU+gpko8xCUP0+tNsSVjxbRx59xNKVAdn5+p6/wBa7Swi2bAepOOaxBYrZ69eRKMR+aZAPQHnH4H+Vb9qwYqewyazNDas2KgkcD7q/WryHAVfT9aoQOFQHpxmrUZPlknqOv1qiWWQ24bR04/GopX2rjGSxzj15pwYFwvcYpnnRrf24kOFzk+2KpLUlm5ZW4t4FXHzHlj6mp6RWV1DKQQe4pa7VscrCiiimAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFAFabTreU527G/vIcGqNzossmSk6OOyzRhv1rXoqXFMDib2x8iRkkskyO8MmP0rIuLa1ZiS00R9JI8/qK6HXrG+e+d4Y3ZD0IrHl07VmGDbuR7isHdMvkTRhz2luD8kkTj/ZJFVniKjCu3031sy6FqLHP2JvyqrL4Z1FvmWylDf7JxSIdNmXiRR/rMeuWpeQfmm/Krb6DroyFtHP1FQSaP4gQY/st391wKPkSqbI224/1meeDk0yWZlzjP58VG+l+IyT/xJLn8GHNQy6b4nbPl+H5B7u2aWvY09n5jJJ+Bljn3NRmdhlshR7j/ABqrcaf4liwLrT7iAHp5UWc/jmqUkV4hy9jdsfWQZNTqUodi7NcrnO5m96pyXSoTjBJqjO967ZGn3BI4BOBTFXUsHNlJ9EAH6mnYdrbEs8rSHJOxByT/AJ71As/luHVcZ42n+IUyZNSYACyMQ9WOfx+tMt7K4D7poZZCeuTiixSN/SdREtobVmxNGPkyfvAen0qdJ1lXft4b5senrUFjfvZQeTBZRQrnlim5ifqaY12CWVV2NncvpnuPxrqp1LqzMKkLaouTfvgIu+M59SKuxuDHlcAY/wAisqOaO5jWRWI5x6bW7g1pWr8oWUHjn61s3oZWL1rEwjBYAE9B3NW7ZsFCw6g1QinVpSCee7dvpVj7Sm/GcIowPc1y1J3OmEDRMwyOQfamicne3YDNZz3yhwP4jyefuiomvZJIClum5i3ccYHSuNnSjVluCHUZAUDc2f0rNl1+IsTGdzZ2L9O7H2p0elzX0YWWRyrHMmP4z/hWha+GUi4jhBHQgUAczfXd3qEp8i2kMMZwueDJ/wDrrDuvD+s310bqVoF67Y2zx+PrXrdlpESjaI+R1z2q5daEkkZOwDjqBzTQmeE3dpeaaSbyAhCeJF+Zfxq94Z1s2N/5W/8AdyoyjnowGV/rXc6np5jne2lK/OCUbb8rj09z7V5r4o0GXSZTdWylI1bEiDohJ4I9vUUbg9D1ix1BLuBJY2BWVQQfwrVguPlVu+eRXm/w/wBW32CW0zfOkjIoPcda7yKTB+oqbWZSZ0MUgVsj0YD/AD+NXYCXT1z1rM04lgS3POMegx0rVR1h27eFNUiWWI45CBnp71KsRGeODRBJzxznrT5pPLXeOVHWrVlqS7nnviq3fT/ERnI/dXMeVb/aHUVLYyBgF7kV1et6VHrenSW+BvPzRN/dfsfx6fjXIaMMEiQFWDbWB6gjis3uWmdHFbtMhOcdAB7CtSGCMqcr1OarWuACp+UY/L/9VOtLxvPkgkx5iHBx3Hb9KpEvUtvChAyv0I6isy7tpIL6KfcDCQUJH8JPT8K2igkBUHGe/pVWIC5tXV/vcow9xVNCTLFlKYpVTI2vxj0NaVc3pc7XV5GFycYJx2wCK6Sumk9DGotQooorUzCiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACjAoooAMCjA9KKKADA9BRgegoooAMD0FGB6CiigBrRRv8AeRT9RVG80GwvI3R7eMFu4HNaFFKwXOKu/h/GsTPDICw5Cla5mfRTExR41BHH3a9brI1nQ471fNjGJB6d6iUOxan3PLJ9IwD8mfpz/OqL6RtO4Jg+xxXcz6U6MVYEH0IqtJpZZfug1ianDy6a4UkKw/Gsq5sbgA/ui4+leivpnO1uD7iq02jK+cqhH0poR5e8d5aSGWKNju+8rLww/wAfepIvEQtjsuA0QP3S45U+/wDjXoLeHkZshFx/snFVrnwtC6kNBI3scGr53sZuC3ORstdt5yY0kCyL1RiPzHqKvw3DscmTLHuO30qa7+H2n3BBa22N6hsH9KqnwDc2x3WN7dwn037x+INZNXNE7GrbQo5xyx64P9a1raAIQzc9gB2rk20/xPZL8k1rNj+/EVJ/KmP4k1/TZAbnSGkiA+Y28gY/kaz5GaKSPQbZlV85I9ulbVlKj8cA/wA68ysPiDpc0vlXDS2cg6C4jKA/Qmup03XrS6TdBcwzD1jcEj8qizQ7o67Uo/Kg+3QKTLCMso/jUdQf6U+2vEuIRIjblYA4NYcniOK1ieWZ1WJVJZmOMcc1l6NrP/Euhk8wfMu4EHtk4/SncZseKLSGSxMqYDxfvFI6gj/61cP4mjgm0a4nwGTyWJz3GOKueMPF0NnZOhcvcSrsSKMbiT0zgdhXKahc3utWaWFrbXEVrgCSSVCpcDooHWmldibOLsNXlsJY5oUl3xuHUY7ivZNB16HWLGK7hP3h8ynqjDqDXAr4anZCoXd6EDg07S7XVfDty09shliY/vYWOA3uPQ1c43WhEZansum3nzEZAIII96308q5iZWAKsOcf0rzDSPF2nTSpG832efp5c42H6V2Fjqm0DDhgDwQcjFZI0Zs6bdOJJLWVsvE5Td6+h/KtVZMjn6/WuJg1hZ9RvLiF0eMuiqynIJVcH9f5VpyeIobZC9xLHFGoJeR2wAvvTTsJq5sWNwI2ubdiD5MhRfoeR/OuKk1KJtd1IR42rcuvH94dataNqt5rb3N1pkZmlmZpIiykIvZSx/I4rkrX4OeLrC5lubXVQkszmSXc25JGJySVP9KtRlJbE3SO9s9QOSd2QentUUmpqdaKoMMLdC31yQP0rHtPCPjq3Xa8ejzccEyOv6c0/TvBnjiK5ee9bRpnmbLskjqVHYD5T0pezl2HzxOtXV8rGP4yf09apaRqUmoPL5QJ8+V2THYetMk8D6vfwvDc6pDZrINrNbIWkx3AZuB+VdB4d8NQeHbbyYp57hsAGSYgk4+g4q40pN6kyqR6E+j6NBo8JSNpJHblnc5JrQoorrStojnbvuFFFFMQUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQBBcWUNyPnUZ9R1qqdCtSc/N+daNFJxTHdmb/YNqeu4/WkPh+0PY1p0UuVBzMqRaTaRJt8pW92Gaf/AGdaf8+8f/fNWKKdkFyv/Z1p/wA+8f8A3zTJNJspVKtbx4PtVuiiyFcy28NaW3W1T8qjbwlo7dbOM/hWxRRyod2Yb+CNAkGH02FgexGapN8MPCLvv/sW1Vj3Vdp/Supoo5UF2cq3wv8ACTgh9HhkB7OWI/U0+P4aeFIcBNHtwB0HOB+tdPRS5V2DmZjQeD9CtQfI023jz1Kryfxqb/hGtKHS0StOijlXYLsy/wDhGdKJybSPP0pknhLRpc7rKM+9a9FPlQXZy03w18OXGfNsg4PYnNVx8JvCyhlFrOFYYKidwD+ANdjRS5I9h87OOt/hL4VtCDbWU0A67Y7iRQfwBrZs/COiWL74tPiLf3pMuf8Ax7NbFFChFdA5mNSNIwAiKoHYDFOooqiQooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigArM1/WBo9mJFUNLIdqA9M+prTrE8VaNNq1pGbfBlhYsFJxuBHNZVnJQfJuXC3MubYwrLX9ReV5pb1QEGdjKAG9q7DT7tb6ziuF6Oua4G20HU5pFiNnIh7s4wF/Gu+0+zWwsobZTkRrjPqa5ME6rvz7G2IUFblLFFFFegcwUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFAH/9k="
