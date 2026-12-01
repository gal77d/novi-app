import Foundation
import SwiftUI
@preconcurrency import AVFoundation
import CoreMedia
import Speech

/// Microphone capture used only by Study with Novi.
/// It mirrors the private AVCaptureSession approach that is already reliable in
/// Swift Playgrounds, but it never writes an audio file and never touches the
/// lecture recorder or AVAudioSession.sharedInstance().
final class NoviStudyVoiceCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "com.novi.study.voice.capture", qos: .userInitiated)
    private var transcript: NoviLiveTranscript?

    private(set) var isRunning = false

    func start(
        contextualStrings: [String],
        onUpdate: @escaping (String) -> Void,
        onStatus: @escaping (String) -> Void
    ) async throws {
        _ = await stop()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                var configurationOpen = false
                do {
                    session.beginConfiguration()
                    configurationOpen = true

                    session.usesApplicationAudioSession = false
                    for input in session.inputs { session.removeInput(input) }
                    for existingOutput in session.outputs { session.removeOutput(existingOutput) }

                    guard let microphone = AVCaptureDevice.default(for: .audio) else {
                        throw NSError(
                            domain: "NoviStudyVoice",
                            code: 501,
                            userInfo: [NSLocalizedDescriptionKey: "The iPad microphone is unavailable."]
                        )
                    }

                    let micInput = try AVCaptureDeviceInput(device: microphone)
                    guard session.canAddInput(micInput) else {
                        throw NSError(
                            domain: "NoviStudyVoice",
                            code: 502,
                            userInfo: [NSLocalizedDescriptionKey: "Novi could not connect to the microphone."]
                        )
                    }
                    session.addInput(micInput)

                    guard session.canAddOutput(output) else {
                        throw NSError(
                            domain: "NoviStudyVoice",
                            code: 503,
                            userInfo: [NSLocalizedDescriptionKey: "Novi could not create the study voice input."]
                        )
                    }
                    session.addOutput(output)
                    output.setSampleBufferDelegate(self, queue: queue)
                    session.commitConfiguration()
                    configurationOpen = false

                    let live = NoviLiveTranscript()
                    live.onUpdate = onUpdate
                    live.onStatus = onStatus
                    live.start(contextualStrings: contextualStrings)
                    transcript = live

                    // AVCaptureSession start/stop are blocking calls. Keep both
                    // on this capture object's private serial queue.
                    session.startRunning()
                    isRunning = session.isRunning

                    guard isRunning else {
                        if let pending = transcript { Task { _ = await pending.finish() } }
                        transcript = nil
                        output.setSampleBufferDelegate(nil, queue: nil)
                        throw NSError(
                            domain: "NoviStudyVoice",
                            code: 504,
                            userInfo: [NSLocalizedDescriptionKey: "The study voice microphone session did not start."]
                        )
                    }

                    continuation.resume()
                } catch {
                    if configurationOpen { session.commitConfiguration() }
                    if session.isRunning { session.stopRunning() }
                    if let pending = transcript { Task { _ = await pending.finish() } }
                    transcript = nil
                    output.setSampleBufferDelegate(nil, queue: nil)
                    isRunning = false
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @discardableResult
    func stop() async -> String {
        await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            queue.async { [self] in
                let pending = transcript
                transcript = nil
                output.setSampleBufferDelegate(nil, queue: nil)
                if session.isRunning { session.stopRunning() }
                isRunning = false
                Task {
                    let text = await pending?.finish() ?? ""
                    continuation.resume(returning: text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard isRunning, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        transcript?.append(sampleBuffer)
    }
}

struct NoviVoiceOption: Identifiable, Hashable {
    let id: String
    let name: String
}

enum NoviVoiceCallState: Equatable {
    case disconnected
    case connecting
    case listening
    case thinking
    case speaking
    case muted
    case failed(String)
}

final class NoviStudyVoiceController: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var callActive = false
    @Published private(set) var isListening = false
    @Published private(set) var isSpeaking = false
    @Published private(set) var liveText = ""
    @Published private(set) var status = "Ready"
    @Published private(set) var callState: NoviVoiceCallState = .disconnected
    @Published var selectedVoiceIdentifier: String = UserDefaults.standard.string(forKey: "novi.study.voice.identifier") ?? "" {
        didSet { UserDefaults.standard.set(selectedVoiceIdentifier, forKey: "novi.study.voice.identifier") }
    }

    var availableVoices: [NoviVoiceOption] {
        let languagePrefix = (Locale.preferredLanguages.first ?? "en").split(separator: "-").first.map(String.init) ?? "en"
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { voice in
                (voice.language.hasPrefix(languagePrefix) || voice.language.hasPrefix("en")) &&
                !voice.voiceTraits.contains(.isNoveltyVoice) &&
                (voice.quality == .premium || voice.quality == .enhanced)
            }
            .sorted { lhs, rhs in
                if lhs.quality.rawValue != rhs.quality.rawValue { return lhs.quality.rawValue > rhs.quality.rawValue }
                // Prefer Apple's mainstream natural voices over specialty voices.
                let preferred = ["Samantha", "Ava", "Zoe", "Evan", "Nathan", "Tom", "Karen", "Daniel"]
                let li = preferred.firstIndex(of: lhs.name) ?? 999
                let ri = preferred.firstIndex(of: rhs.name) ?? 999
                if li != ri { return li < ri }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        var seen = Set<String>()
        var unique = voices.filter { seen.insert($0.name).inserted }
        // Some iPads have no downloaded premium/enhanced voice yet. Fall back to a
        // normal non-novelty voice rather than a character/novelty voice.
        if unique.isEmpty {
            unique = AVSpeechSynthesisVoice.speechVoices()
                .filter { ($0.language.hasPrefix(languagePrefix) || $0.language.hasPrefix("en")) && !$0.voiceTraits.contains(.isNoveltyVoice) }
        }
        return unique.prefix(6).map { voice in
            let quality = voice.quality == .premium ? "Premium" : (voice.quality == .enhanced ? "Enhanced" : "Voice")
            return NoviVoiceOption(id: voice.identifier, name: "\(voice.name) · \(quality)")
        }
    }

    var onUtteranceReady: ((String) -> Void)?

    private let capture = NoviStudyVoiceCapture()
    private let synthesizer = AVSpeechSynthesizer()
    private var autoSend = false
    private var silenceWorkItem: DispatchWorkItem?
    private var speechCompletion: (() -> Void)?
    private var operationID = UUID()

    override init() {
        super.init()
        synthesizer.delegate = self
        NotificationCenter.default.addObserver(forName: .noviWillStartLectureRecording,
                                               object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let handoff = note.object as? DispatchGroup
            handoff?.enter()
            self.operationID = UUID()
            self.callActive = false
            self.autoSend = false
            self.silenceWorkItem?.cancel()
            self.silenceWorkItem = nil
            Task { @MainActor [weak self] in
                defer { handoff?.leave() }
                guard let self else { return }
                // Always await the capture queue, including an in-flight startup.
                _ = await self.capture.stop()
                self.isListening = false
                if self.synthesizer.isSpeaking { self.synthesizer.stopSpeaking(at: .immediate) }
                self.isSpeaking = false
                self.speechCompletion = nil
                self.callState = .disconnected
            }
        }
    }

    func startCall(contextualStrings: [String]) {
        guard !NoviEngineRecorder.isBusy else {
            status = "Finish the lecture recording before starting a voice call."
            return
        }
        operationID = UUID()
        callActive = true
        callState = .connecting
        startListening(contextualStrings: contextualStrings, autoSend: true)
    }

    func resumeCallListening(contextualStrings: [String]) {
        guard callActive else { return }
        startListening(contextualStrings: contextualStrings, autoSend: true)
    }

    func startOneShot(contextualStrings: [String]) {
        operationID = UUID()
        callActive = false
        callState = .connecting
        startListening(contextualStrings: contextualStrings, autoSend: false)
    }

    func finishOneShotAndDeliver() {
        guard isListening, !callActive else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let text = await self.stopListening()
            if !text.isEmpty {
                self.onUtteranceReady?(text)
            }
        }
    }

    func pauseListeningForResponse() {
        guard isListening else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.stopListening()
        }
    }

    func markThinking() {
        if callActive { callState = .thinking }
        status = "Novi is thinking…"
    }

    func interruptSpeech() {
        guard callActive, synthesizer.isSpeaking else { return }
        synthesizer.stopSpeaking(at: .immediate)
        status = "Listening…"
    }

    func endCall() {
        operationID = UUID()
        callActive = false
        callState = .disconnected
        autoSend = false
        silenceWorkItem?.cancel()
        silenceWorkItem = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.isListening { _ = await self.stopListening() }
            if self.synthesizer.isSpeaking {
                self.synthesizer.stopSpeaking(at: .immediate)
            }
            self.isSpeaking = false
            self.speechCompletion = nil
            self.liveText = ""
            self.status = "Ready"
            self.callState = .disconnected
        }
    }

    func speak(_ text: String, completion: @escaping () -> Void) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard !NoviEngineRecorder.isBusy else {
                self.status = "Finish the lecture recording before starting voice playback."
                completion()
                return
            }
            if self.isListening { _ = await self.stopListening() }
            // Recording can acquire audio while stopListening suspends this task.
            guard !NoviEngineRecorder.isBusy else { completion(); return }
            if self.synthesizer.isSpeaking {
                self.synthesizer.stopSpeaking(at: .immediate)
            }

            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else {
                completion()
                return
            }

            self.speechCompletion = completion
            self.isSpeaking = true
            self.callState = .speaking
            self.status = "Novi is speaking…"
            self.liveText = ""

            let utterance = AVSpeechUtterance(string: clean)
            if !self.selectedVoiceIdentifier.isEmpty, let chosen = AVSpeechSynthesisVoice(identifier: self.selectedVoiceIdentifier) {
                utterance.voice = chosen
            } else if let best = self.availableVoices.first,
                      let bestVoice = AVSpeechSynthesisVoice(identifier: best.id) {
                // Match whatever the "Voice" picker would offer as its top pick
                // (already sorted for Premium/Enhanced quality) instead of the
                // bare system default, which is typically the flattest-sounding
                // compact voice on a device with no downloaded voices.
                utterance.voice = bestVoice
            } else {
                let language = Locale.preferredLanguages.first ?? "en-US"
                utterance.voice = AVSpeechSynthesisVoice(language: language) ?? AVSpeechSynthesisVoice(language: "en-US")
            }
            // Slightly slower with a warmer pitch is less "screen reader"-like,
            // while still keeping study explanations energetic.
            utterance.rate = 0.49
            utterance.pitchMultiplier = 0.97
            utterance.volume = 1.0
            utterance.preUtteranceDelay = 0.0
            utterance.postUtteranceDelay = 0.0
            utterance.prefersAssistiveTechnologySettings = false
            self.synthesizer.speak(utterance)
        }
    }

    private func startListening(contextualStrings: [String], autoSend: Bool) {
        guard !NoviEngineRecorder.isBusy else {
            status = "Finish the lecture recording before starting a voice call."
            return
        }
        guard !isListening, !isSpeaking else { return }
        self.autoSend = autoSend
        liveText = ""
        status = "Checking microphone…"
        callState = .connecting
        let requestedOperation = operationID

        requestPermissions { [weak self] granted, message in
            DispatchQueue.main.async {
                guard let self else { return }
                guard requestedOperation == self.operationID else { return }
                guard granted else {
                    self.callActive = false
                    self.isListening = false
                    self.status = message ?? "Microphone or Speech Recognition permission is required."
                    self.callState = .failed(self.status)
                    return
                }

                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard requestedOperation == self.operationID else { return }
                    guard !NoviEngineRecorder.isBusy else {
                        self.status = "Finish the lecture recording before starting a voice call."
                        return
                    }
                    do {
                        // Mark listening before capture completes so early partial
                        // transcript callbacks participate in turn detection.
                        self.isListening = true
                        try await self.capture.start(
                            contextualStrings: contextualStrings,
                            onUpdate: { [weak self] text in
                                guard let self else { return }
                                self.liveText = text
                                self.status = "Listening…"
                                self.scheduleAutoSendIfNeeded()
                            },
                            onStatus: { [weak self] newStatus in
                                self?.status = newStatus
                            }
                        )

                        // The user may have ended the call while the blocking
                        // AVCaptureSession start was running off-main. If so,
                        // immediately tear the capture back down instead of
                        // reviving a stale call state.
                        if autoSend && !self.callActive {
                            _ = await self.capture.stop()
                            self.isListening = false
                            self.status = "Ready"
                            return
                        }

                        self.isListening = true
                        self.status = "Listening…"
                        self.callState = .listening
                    } catch {
                        self.callActive = false
                        self.isListening = false
                        self.status = error.localizedDescription
                        self.callState = .failed(error.localizedDescription)
                    }
                }
            }
        }
    }

    @discardableResult
    private func stopListening() async -> String {
        silenceWorkItem?.cancel()
        silenceWorkItem = nil
        let final = await capture.stop()
        isListening = false
        status = callActive ? "Novi is thinking…" : "Ready"
        callState = callActive ? .thinking : .disconnected
        if !final.isEmpty { liveText = final }
        return final
    }

    private func scheduleAutoSendIfNeeded() {
        guard autoSend, callActive, isListening else { return }
        silenceWorkItem?.cancel()

        let work = DispatchWorkItem { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.autoSend, self.callActive, self.isListening else { return }
                let clean = self.liveText.trimmingCharacters(in: .whitespacesAndNewlines)
                let words = clean.split(whereSeparator: { $0.isWhitespace }).count
                // Single-word answers are common while quizzing. Accept them
                // after a slightly longer pause; multi-word turns remain fast.
                guard words >= 1 else {
                    self.status = "Listening…"
                    return
                }

                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let final = await self.stopListening()
                    guard !final.isEmpty else { return }
                    self.onUtteranceReady?(final)
                }
            }
        }

        silenceWorkItem = work
        let words = liveText.split(whereSeparator: { $0.isWhitespace }).count
        let pause = words == 1 ? 1.45 : 1.15
        DispatchQueue.main.asyncAfter(deadline: .now() + pause, execute: work)
    }

    private func requestPermissions(completion: @escaping (Bool, String?) -> Void) {
        func requestSpeech() {
            NoviLiveTranscript.requestAuthorization { allowed in
                completion(
                    allowed,
                    allowed ? nil : "Allow Speech Recognition for Novi in iPad Settings to use voice study."
                )
            }
        }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            requestSpeech()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                guard allowed else {
                    completion(false, "Allow microphone access for Novi in iPad Settings to use voice study.")
                    return
                }
                requestSpeech()
            }
        case .denied, .restricted:
            completion(false, "Allow microphone access for Novi in iPad Settings to use voice study.")
        @unknown default:
            completion(false, "Microphone permission is unavailable.")
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isSpeaking = false
            self.status = self.callActive ? "Listening…" : "Ready"
            self.callState = self.callActive ? .listening : .disconnected
            let completion = self.speechCompletion
            self.speechCompletion = nil
            completion?()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isSpeaking = false
            self.callState = self.callActive ? .listening : .disconnected
            let completion = self.speechCompletion
            self.speechCompletion = nil
            if self.callActive { completion?() }
        }
    }
}
