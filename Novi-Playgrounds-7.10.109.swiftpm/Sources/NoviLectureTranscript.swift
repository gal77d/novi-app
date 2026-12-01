import Foundation
import CoreMedia
@preconcurrency import AVFoundation
@preconcurrency import Speech

/// Consumes the lecture recorder's PCM; never opens a microphone or changes an audio session.
/// Mutable recognition state is confined to queue. Callbacks are installed before start.
final class NoviLectureTranscript: @unchecked Sendable {
    private final class Segment {
        var text = ""
        var seconds = 0.0
        var ended = false
        var final = false
        var request: SFSpeechAudioBufferRecognitionRequest? = SFSpeechAudioBufferRecognitionRequest()
        var task: SFSpeechRecognitionTask?
    }
    private let queue = DispatchQueue(label: "com.novi.live-transcript", qos: .userInitiated)
    private var recognizer: SFSpeechRecognizer?
    private var segments: [Int: Segment] = [:]
    private var nextID = 0
    private var currentID: Int?
    private var running = false
    private var finishing = false
    private var nextRetry = 0.0
    private var contextualStrings: [String] = []
    private var waiters: [CheckedContinuation<String, Never>] = []
    var onUpdate: ((String) -> Void)?
    var onStatus: ((String) -> Void)?

    static func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: completion(true)
        case .denied, .restricted: completion(false)
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { completion($0 == .authorized) }
        @unknown default: completion(false)
        }
    }

    static var recognitionLocale: Locale {
        // One consistent locale for live and saved-file recognition. Do not run a
        // different language merely because it returns more (possibly wrong) words.
        let preferred = Locale(identifier: Locale.preferredLanguages.first ?? "en-US")
        return SFSpeechRecognizer(locale: preferred) != nil ? preferred : Locale(identifier: "en-US")
    }

    func start(contextualStrings: [String]) {
        queue.sync {
            guard !running, !finishing else { return }
            segments.removeAll()
            self.contextualStrings = Array(contextualStrings.prefix(60))
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                publishStatus("Audio recording continues; Speech Recognition permission is off.")
                return
            }
            recognizer = SFSpeechRecognizer(locale: Self.recognitionLocale)
            recognizer?.defaultTaskHint = .dictation
            running = true
            startSegment()
        }
    }

    func append(_ pcm: AVAudioPCMBuffer) {
        queue.sync {
            guard running else { return }
            if currentID == nil { startSegment() }
            guard let id = currentID, let segment = segments[id] else { return }
            if segment.seconds >= 45 {
                endSegment(id)
                startSegment() // No intentional 200 ms hole in the microphone stream.
            }
            guard let activeID = currentID, let active = segments[activeID] else { return }
            active.request?.append(pcm)
            active.seconds += Double(pcm.frameLength) / pcm.format.sampleRate
        }
    }

    /// Accepts Core Media buffers if a future lecture capture source supplies them.
    func append(_ sample: CMSampleBuffer) {
        guard CMSampleBufferDataIsReady(sample) else { return }
        queue.sync {
            guard running else { return }
            if currentID == nil { startSegment() }
            guard let id = currentID, let segment = segments[id] else { return }
            if segment.seconds >= 45 { endSegment(id); startSegment() }
            guard let activeID = currentID, let active = segments[activeID] else { return }
            active.request?.appendAudioSampleBuffer(sample)
            let duration = CMTimeGetSeconds(CMSampleBufferGetDuration(sample))
            if duration.isFinite, duration > 0 { active.seconds += duration }
        }
    }

    var latestText: String { queue.sync { combinedText() } }

    /// Lecture saving uses finish() to retain final recognition corrections.
    func stop() -> String {
        queue.sync {
            running = false
            for segment in segments.values {
                segment.request?.endAudio()
                segment.request = nil
                segment.task?.cancel()
                segment.task = nil
                segment.final = true
            }
            currentID = nil
            completeFinish()
            return combinedText()
        }
    }

    /// Keep accepting final callbacks after endAudio. Always completes within 3 s.
    func finish() async -> String {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if !running, !finishing {
                    continuation.resume(returning: combinedText())
                    return
                }
                waiters.append(continuation)
                guard !finishing else { return }
                finishing = true
                running = false
                for id in Array(segments.keys) { endSegment(id) }
                if segments.values.allSatisfy({ $0.final }) {
                    completeFinish()
                } else {
                    queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.completeFinish() }
                }
            }
        }
    }

    private func startSegment() {
        guard running, currentID == nil, ProcessInfo.processInfo.systemUptime >= nextRetry else { return }
        guard let recognizer, recognizer.isAvailable else {
            nextRetry = ProcessInfo.processInfo.systemUptime + 2
            publishStatus("Live speech is unavailable; the audio is still being saved for transcription.")
            return
        }
        let id = nextID
        nextID += 1
        let segment = Segment()
        guard let request = segment.request else { return }
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = contextualStrings
        segments[id] = segment
        currentID = id
        segment.task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let issue = error?.localizedDescription
            self?.queue.async { [weak self] in
                guard let self, let item = self.segments[id], !item.final else { return }
                // Final recognitions may be SHORTER but more accurate than a partial.
                if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    item.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.publish(self.combinedText())
                }
                if final || issue != nil {
                    item.final = true
                    item.task?.cancel()
                    item.task = nil
                    item.request = nil
                    if self.currentID == id {
                        self.currentID = nil
                        if issue != nil { self.nextRetry = ProcessInfo.processInfo.systemUptime + 0.5 }
                        self.startSegment()
                    }
                    if self.finishing, self.segments.values.allSatisfy({ $0.final }) {
                        self.completeFinish()
                    }
                }
            }
        }
    }

    private func endSegment(_ id: Int) {
        guard let segment = segments[id], !segment.ended else { return }
        segment.ended = true
        segment.request?.endAudio()
        segment.task?.finish()
        if currentID == id { currentID = nil }
        // Late final corrections are retained under their own segment ID. Retire
        // old tasks without letting them overwrite the current segment.
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, let item = self.segments[id], !item.final else { return }
            item.final = true
            item.task?.cancel()
            item.task = nil
            item.request = nil
            if self.finishing, self.segments.values.allSatisfy({ $0.final }) { self.completeFinish() }
        }
    }
    private func completeFinish() {
        for segment in segments.values {
            segment.task?.cancel()
            segment.task = nil
            segment.request = nil
            segment.final = true
        }
        currentID = nil
        finishing = false
        let result = combinedText()
        publish(result)
        let completions = waiters
        waiters.removeAll()
        for completion in completions { completion.resume(returning: result) }
    }
    private func combinedText() -> String {
        segments.keys.sorted().compactMap { segments[$0]?.text }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    private func publish(_ text: String) {
        guard !text.isEmpty else { return }
        let callback = onUpdate
        DispatchQueue.main.async { callback?(text) }
    }
    private func publishStatus(_ text: String) {
        let callback = onStatus
        DispatchQueue.main.async { callback?(text) }
    }
}
