import Foundation
import CoreMedia
@preconcurrency import AVFoundation
@preconcurrency import Speech

/// One microphone remains owned by NoviEngineRecorder. Speech has its own ordered
/// segment ledger: partial text can change; completed segments cannot be overwritten.
final class NoviLiveTranscript: @unchecked Sendable {
    private final class Segment {
        let id: Int
        let start: CMTime
        var file: NoviSpeechSegmentFile?
        var request: SFSpeechAudioBufferRecognitionRequest?
        var task: SFSpeechRecognitionTask?
        var text = ""
        var closed = false
        var final = false
        var earlyEnd = false
        var fileReady = false
        var fileFailed = false
        var settled = false
        var recovering = false
        var submitted = 0
        var duration: Double = 0
        var successful = false
        init(id: Int, start: CMTime, file: NoviSpeechSegmentFile?) {
            self.id = id; self.start = start; self.file = file
            fileFailed = file == nil
        }
    }
    private let queue = DispatchQueue(label: "com.novi.live-transcript", qos: .userInitiated)
    private var recognizer: SFSpeechRecognizer?
    private var segments: [Segment] = []
    private var active: Segment?
    private var overlap: [CMSampleBuffer] = []
    private var accepting = false
    private var alive = false
    private var gap = false
    private var hints: [String] = []
    private var sampleCount = 0
    private var nativeRetryAfter: TimeInterval = 0
    private var recoveryTask: Task<Void, Never>?
    private var finishing: CheckedContinuation<String, Never>?
    var onUpdate: ((String) -> Void)?
    var onStatus: ((String) -> Void)?

    static func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: completion(true)
        case .denied, .restricted: completion(false)
        case .notDetermined: SFSpeechRecognizer.requestAuthorization { completion($0 == .authorized) }
        @unknown default: completion(false)
        }
    }

    func start(contextualStrings: [String]) {
        queue.async { [self] in
            accepting = true; alive = true; gap = false; sampleCount = 0
            segments.removeAll(); active = nil; overlap.removeAll()
            hints = Array(contextualStrings.prefix(60))
            let locale = Locale(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
            recognizer = SFSpeechRecognizer(locale: locale)
            recognizer?.queue = OperationQueue.main
            status("Listening and transcribing…")
        }
    }

    func append(_ buffer: CMSampleBuffer) {
        guard CMSampleBufferDataIsReady(buffer) else { return }
        queue.async { [self] in
            guard accepting else { return }
            sampleCount += 1
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
            if let current = active, CMTimeGetSeconds(CMTimeSubtract(pts, current.start)) >= (current.request == nil ? 2 : 24) {
                close(current); active = nil
            }
            if active == nil {
                let start = overlap.first.map { CMSampleBufferGetPresentationTimeStamp($0) } ?? pts
                active = makeSegment(start: start, buffer: buffer)
                if let current = active { for recent in overlap { feed(recent, to: current) } }
            }
            guard let current = active else { return }
            feed(buffer, to: current)
            overlap.append(buffer)
            while let first = overlap.first, overlap.count > 1,
                  (CMTimeGetSeconds(CMTimeSubtract(pts, CMSampleBufferGetPresentationTimeStamp(first))) > 1 || overlap.count > 128) {
                overlap.removeFirst()
            }
            if sampleCount % 500 == 0 {
                print("[NoviSpeech] received=\(sampleCount) segment=\(current.id) submitted=\(current.submitted) queued=\(segments.filter { !$0.settled }.count)")
            }
        }
    }

    private func feed(_ buffer: CMSampleBuffer, to segment: Segment) {
        let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
        let sampleDuration = CMTimeGetSeconds(CMSampleBufferGetDuration(buffer))
        let elapsed = CMTimeGetSeconds(CMTimeSubtract(pts, segment.start))
        segment.duration = max(segment.duration, elapsed + (sampleDuration.isFinite && sampleDuration > 0 ? sampleDuration : 0))
        segment.file?.append(buffer)
        segment.request?.appendAudioSampleBuffer(buffer)
        if segment.request != nil { segment.submitted += 1 }
    }

    func sections(relativeTo origin: CMTime) -> [NoviTranscriptSection] {
        queue.sync {
            segments.map { segment in
                NoviTranscriptSection(start: max(0, CMTimeGetSeconds(CMTimeSubtract(segment.start, origin))),
                    duration: segment.duration, text: segment.text, complete: segment.successful)
            }
        }
    }

    var latestText: String { queue.sync { combined() } }
    var needsRecovery: Bool { queue.sync { gap || segments.contains { !$0.settled } } }

    /// Audio capture has already stopped. Give final callbacks a bounded chance
    /// to drain, then let the saved-file recovery path finish unresolved portions.
    func finish() async -> String {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                accepting = false
                finishing = continuation
                if let current = active { close(current); active = nil }
                finishIfReady()
                queue.asyncAfter(deadline: .now() + 1.5) { [self] in
                    guard finishing != nil else { return }
                    gap = gap || segments.contains { !$0.settled }
                    completeFinish()
                }
            }
        }
    }

    private func makeSegment(start: CMTime, buffer: CMSampleBuffer) -> Segment {
        let id = segments.count
        // The lecture writer owns audio persistence. Do not start a second audio
        // writer or file recognizer alongside live recognition on the same device.
        let file: NoviSpeechSegmentFile? = nil
        let segment = Segment(id: id, start: start, file: file)
        segments.append(segment)
        guard ProcessInfo.processInfo.systemUptime >= nativeRetryAfter,
              let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            status("Recording continues; preparing transcript in short sections…")
            return segment
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = hints
        segment.request = request
        segment.task = recognizer.recognitionTask(with: request) { [weak self, weak segment] result, error in
            guard let self, let segment else { return }
            self.queue.async {
                guard self.alive, !segment.settled, !segment.recovering else { return }
                if let result {
                    let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { segment.text = text; self.publish() }
                    if result.isFinal {
                        segment.final = true
                        segment.request = nil
                        if !segment.closed {
                            // A recognizer may finish itself after a pause. Hand off
                            // immediately so subsequent speech gets a fresh request.
                            segment.earlyEnd = true
                            self.close(segment)
                            if self.active === segment { self.active = nil }
                        }
                        self.resolve(segment)
                    }
                }
                if let error {
                    print("[NoviSpeech] segment=\(segment.id) error=\((error as NSError).domain):\((error as NSError).code)")
                    segment.earlyEnd = true
                    self.nativeRetryAfter = ProcessInfo.processInfo.systemUptime + 2
                    segment.request?.endAudio(); segment.request = nil
                    if !segment.closed {
                        self.close(segment)
                        if self.active === segment { self.active = nil }
                    }
                    self.resolve(segment)
                }
            }
        }
        return segment
    }

    private func close(_ segment: Segment) {
        guard !segment.closed else { return }
        segment.closed = true
        // Do not cancel: the previous task may still deliver its final sentence.
        segment.request?.endAudio()
        segment.request = nil
        if let file = segment.file {
            file.finish { [self, segment] success in
                queue.async { [self, segment] in
                    segment.fileReady = success; segment.fileFailed = !success
                    if !alive || segment.settled { removeFile(segment); return }
                    resolve(segment)
                }
            }
        } else { segment.fileFailed = true }
        resolve(segment)
        queue.asyncAfter(deadline: .now() + 6) { [self, segment] in
            guard alive, !segment.settled else { return }
            if !segment.final { segment.earlyEnd = true }
            resolve(segment)
        }
    }

    private func resolve(_ segment: Segment) {
        guard segment.closed, !segment.settled, !segment.recovering else { return }
        if segment.final, !segment.earlyEnd {
            segment.settled = true; segment.successful = true
            segment.task = nil
            if segment.fileReady || segment.fileFailed { removeFile(segment) }
            publish(); finishIfReady(); return
        }
        guard segment.earlyEnd || segment.task == nil else { return }
        if segment.fileFailed {
            gap = true; segment.settled = true
            segment.task?.cancel(); segment.task = nil
            status("Audio is safe. Some transcript sections will finish after recording.")
            finishIfReady(); return
        }
        startRecoveryIfNeeded()
    }

    private func startRecoveryIfNeeded() {
        guard alive, recoveryTask == nil,
              let segment = segments.first(where: { $0.closed && !$0.settled && !$0.recovering && $0.fileReady && ($0.earlyEnd || $0.task == nil) }),
              let url = segment.file?.url else { return }
        segment.recovering = true
        segment.task?.cancel(); segment.task = nil
        status("Catching up transcript while recording continues…")
        recoveryTask = Task { @MainActor [weak self, segment] in
            do {
                let text = try await NoviTranscriptEngine.transcribeLivePart(fileName: url.lastPathComponent)
                try Task.checkCancellation()
                self?.queue.async { [weak self, segment] in
                    guard let self else { return }
                    self.recoveryTask = nil
                    guard self.alive else { self.removeFile(segment); return }
                    segment.text = text; segment.settled = true; segment.successful = true; segment.recovering = false
                    self.removeFile(segment); self.publish()
                    self.startRecoveryIfNeeded(); self.finishIfReady()
                }
            } catch {
                self?.queue.async { [weak self, segment] in
                    guard let self else { return }
                    self.recoveryTask = nil
                    segment.settled = true; segment.recovering = false
                    self.gap = true; self.removeFile(segment)
                    guard self.alive else { return }
                    self.status("Audio is saved; a transcript section needs retry after recording.")
                    self.startRecoveryIfNeeded(); self.finishIfReady()
                }
            }
        }
    }

    private func finishIfReady() {
        if finishing != nil, segments.allSatisfy({ $0.settled }) { completeFinish() }
    }
    private func completeFinish() {
        guard let continuation = finishing else { return }
        finishing = nil; alive = false; overlap.removeAll()
        recoveryTask?.cancel()
        for segment in segments {
            segment.task?.cancel(); segment.task = nil
            // A recovery task or writer still using the file cleans it up on exit.
            if !segment.recovering && (segment.fileReady || segment.fileFailed) { removeFile(segment) }
        }
        continuation.resume(returning: combined())
    }
    private func removeFile(_ segment: Segment) {
        if let url = segment.file?.url { try? FileManager.default.removeItem(at: url) }
        segment.file = nil
    }
    private func combined() -> String {
        // Only the boundary audio is replayed; reconcile its repeated words.
        segments.map(\.text).filter { !$0.isEmpty }.reduce("") { NoviTranscriptJoiner.join($0, $1) }
    }
    private func publish() {
        let text = combined(); let callback = onUpdate
        DispatchQueue.main.async { callback?(text) }
    }
    private func status(_ text: String) {
        let callback = onStatus
        DispatchQueue.main.async { callback?(text) }
    }
}
