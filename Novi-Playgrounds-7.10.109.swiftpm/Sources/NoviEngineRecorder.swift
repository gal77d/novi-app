import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import UIKit

extension Notification.Name {
    static let noviWillStartLectureRecording = Notification.Name("NoviWillStartLectureRecording")
}

/// Capture ownership is still mutated only by the main-actor recorder. Other
/// audio controllers can read a synchronized snapshot without accessing its actor.
private final class NoviRecordingActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var recording = false

    func setBusy(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        recording = value
    }

    var isBusy: Bool {
        lock.lock(); defer { lock.unlock() }
        return recording
    }
}

/// Public lecture-recorder facade used by the existing Novi UI.
///
/// Original AVCaptureSession capture and AVAssetWriter saving pipeline.
/// 7.10.72 confines changes to foreground startup, session handoff and diagnostics;
/// it does not substitute AVAudioEngine or AVAudioRecorder capture implementations.
@MainActor
final class NoviEngineRecorder {
    nonisolated private static let activity = NoviRecordingActivity()
    private static var owner: UUID? = nil {
        didSet { activity.setBusy(owner != nil) }
    }
    nonisolated static var isBusy: Bool { activity.isBusy }
    private let id = UUID()
    private var worker = NoviPrivateMicrophoneWriter()
    private var starting = false
    private var stopping: Task<String, Never>?
    private var completedText: String?

    var isRecording: Bool { worker.state().ready }
    var isInterrupted: Bool { worker.state().interrupted }
    var recordedDuration: TimeInterval { worker.state().duration }
    var lastWriteErrorDescription: String? { worker.state().error }
    var transcriptNeedsRecovery: Bool { worker.transcriptNeedsRecovery() }
    var transcriptSections: [NoviTranscriptSection] { worker.transcriptSections() }

    func start(
        to url: URL,
        speechEnabled: Bool = false,
        contextualStrings: [String] = [],
        onTranscriptUpdate: ((String) -> Void)? = nil,
        onTranscriptStatus: ((String) -> Void)? = nil
    ) async throws {
        guard !starting, stopping == nil, completedText == nil, Self.owner == nil else {
            throw NoviRecordingIssue("A recording is already starting or running.")
        }

        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw NoviRecordingIssue("An existing recording at this destination was preserved.")
        }
        // A permission sheet can have just dismissed while the app is inactive.
        // Do not ask iPadOS to activate audio until the foreground is available.
        try await NoviRecordingStartupPolicy.waitForForeground()
        // Another pending permission/start task may have acquired ownership while awaiting.
        guard Self.owner == nil else { throw NoviRecordingIssue("A recording is already starting or running.") }
        Self.owner = id
        starting = true
        defer { starting = false }

        do {
            // Ask Study/playback to release its capture source first. This keeps
            // Novi at one microphone owner without changing the Study system.
            let handoff = DispatchGroup()
            NotificationCenter.default.post(name: .noviWillStartLectureRecording, object: handoff)
            let handedOff = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: handoff.wait(timeout: .now() + 4) == .success)
                }
            }
            guard handedOff else {
                throw NoviRecordingIssue("Another Novi audio task is still stopping. Try Record again in a moment.")
            }

            try Task.checkCancellation()
            try await NoviRecordingStartupPolicy.waitForForeground()
            // Shared playback can leave .playback/.spokenAudio behind even after stopping.
            // Select an input-only category before the original private capture starts.
            // Capture still owns activation; this does not start a second microphone.
            // Private capture owns its session; shared session is configured only by the fallback worker.
            do {
                try await beginCapture(url: url, speechEnabled: speechEnabled, hints: contextualStrings,
                                       update: onTranscriptUpdate, status: onTranscriptStatus)
            } catch is CancellationError { throw CancellationError() }
            catch {
                // A private session can be refused by the Playgrounds audio host.
                // Release it completely, then try one explicitly configured app session.
                let failed = worker.state()
                _ = await worker.finish()
                guard failed.duration == 0 else { throw error }
                if let audio = try? AVAudioFile(forReading: url), audio.length > 0 { throw error }
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                try Task.checkCancellation()
                try await NoviRecordingStartupPolicy.waitForForeground()
                worker = NoviPrivateMicrophoneWriter(useApplicationSession: true)
                onTranscriptStatus?("Restarting microphone with the alternate audio session…")
                try await beginCapture(url: url, speechEnabled: speechEnabled, hints: contextualStrings,
                                       update: onTranscriptUpdate, status: onTranscriptStatus)
            }
            try Task.checkCancellation()
        } catch {
            _ = await stop()
            throw error
        }
    }

    private func beginCapture(url: URL, speechEnabled: Bool, hints: [String],
                              update: ((String) -> Void)?, status: ((String) -> Void)?) async throws {
        try await worker.begin(url: url, speechEnabled: speechEnabled, hints: hints, update: update, status: status)
        guard await waitUntilReady(timeout: 8) else {
            throw NoviRecordingIssue(worker.state().error ?? "The microphone did not deliver saved audio. No lecture was added.")
        }
    }

    func waitUntilReady(timeout: TimeInterval = 8) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            let state = worker.state()
            if state.error != nil { return false }
            if state.ready { return true }
            do { try await Task.sleep(nanoseconds: 50_000_000) }
            catch { return false }
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    @discardableResult
    func stop() async -> String {
        if let completedText { return completedText }
        if let stopping { return await stopping.value }

        let task = Task { await worker.finish() }
        stopping = task
        let text = await task.value
        completedText = text
        stopping = nil
        if Self.owner == id { Self.owner = nil }
        return text
    }

    func enableTranscription(contextualStrings: [String], onTranscriptUpdate: ((String) -> Void)?,
                             onTranscriptStatus: ((String) -> Void)?) {
        worker.enableTranscription(hints: contextualStrings, update: onTranscriptUpdate, status: onTranscriptStatus)
    }

    func currentTranscriptText() -> String { worker.text() }
    func makeSnapshot(in directory: URL) -> String? { worker.snapshot(in: directory) }
}

/// Swift-Playgrounds-safe microphone backend.
///
/// Uses private capture first, or an explicitly configured recording session on fallback.
private final class NoviPrivateMicrophoneWriter: NSObject, @unchecked Sendable, AVCaptureAudioDataOutputSampleBufferDelegate {
    struct State {
        let ready: Bool
        let interrupted: Bool
        let duration: TimeInterval
        let error: String?
    }

    private let session = AVCaptureSession()
    private let useApplicationSession: Bool
    init(useApplicationSession: Bool = false) {
        self.useApplicationSession = useApplicationSession
        super.init()
    }
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "com.novi.capture.audio", qos: .userInitiated)

    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var writerStarted = false
    private var firstWriteError: Error?
    private var liveTranscript: NoviLiveTranscript?
    private var finalTranscriptSections: [NoviTranscriptSection] = []
    private var finalTranscript = ""
    private var finalTranscriptNeedsRecovery = false
    private var fileURL: URL?

    private var interrupted = false
    private var interruptionStarted: TimeInterval?
    private var accepting = false
    private var finished = false
    private var wroteFirstBuffer = false
    private var firstPresentationTime: CMTime?
    private var durationSeconds: TimeInterval = 0
    private var lastWriteUptime: TimeInterval = 0
    private var heartbeat: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var errorText: String?
    private let runtimeErrorLock = NSLock()
    private var startupRuntimeError: NSError?

    private func rememberRuntimeError(_ error: NSError) {
        runtimeErrorLock.lock(); defer { runtimeErrorLock.unlock() }
        startupRuntimeError = error
    }
    private func runtimeError() -> NSError? {
        runtimeErrorLock.lock(); defer { runtimeErrorLock.unlock() }
        return startupRuntimeError
    }

    func state() -> State {
        queue.sync {
            State(
                ready: accepting && wroteFirstBuffer && errorText == nil,
                interrupted: interrupted,
                duration: durationSeconds,
                error: errorText ?? firstWriteError.map { NoviRecordingIssue.describe($0 as NSError) }
            )
        }
    }

    func text() -> String {
        queue.sync { liveTranscript?.latestText ?? finalTranscript }
    }

    func transcriptSections() -> [NoviTranscriptSection] { queue.sync { finalTranscriptSections } }

    func transcriptNeedsRecovery() -> Bool {
        queue.sync { liveTranscript?.needsRecovery ?? finalTranscriptNeedsRecovery }
    }

    func enableTranscription(hints: [String], update: ((String) -> Void)?, status: ((String) -> Void)?) {
        queue.async { [self] in
            guard accepting, liveTranscript == nil else { return }
            let transcript = NoviLiveTranscript()
            transcript.onUpdate = update
            transcript.onStatus = status
            transcript.start(contextualStrings: hints)
            liveTranscript = transcript
        }
    }

    func begin(
        url: URL,
        speechEnabled: Bool,
        hints: [String],
        update: ((String) -> Void)?,
        status: ((String) -> Void)?
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                var configurationOpen = false
                do {
                    guard !finished, writer == nil, !session.isRunning else {
                        throw NoviRecordingIssue("This recorder has already been used.")
                    }
                    guard AVAudioApplication.shared.recordPermission == .granted else {
                        throw NoviRecordingIssue("Microphone permission has not been granted to this app.")
                    }
                    guard !FileManager.default.fileExists(atPath: url.path) else {
                        throw NoviRecordingIssue("An existing recording at this destination was preserved.")
                    }
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    if let free = try? url.deletingLastPathComponent()
                        .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                        .volumeAvailableCapacityForImportantUsage,
                       free < 32 * 1024 * 1024 {
                        throw NoviRecordingIssue("There is not enough free storage to begin. Existing audio was preserved.")
                    }

                    fileURL = url
                    errorText = nil
                    firstWriteError = nil
                    wroteFirstBuffer = false
                    durationSeconds = 0
                    firstPresentationTime = nil

                    session.beginConfiguration()
                    configurationOpen = true

                    // Critical Playgrounds fix: this prevents AVFoundation from
                    // trying to activate the shared host AVAudioSession.
                    session.usesApplicationAudioSession = useApplicationSession
                    if useApplicationSession {
                        let audio = AVAudioSession.sharedInstance()
                        // Disable automatic reconfiguration BEFORE connecting the mic.
                        // Otherwise capture can replace our input-only session settings.
                        session.automaticallyConfiguresApplicationAudioSession = false
                        try audio.setCategory(.record, mode: .default, options: [])
                        try audio.setActive(true)
                    }

                    for input in session.inputs { session.removeInput(input) }
                    for existingOutput in session.outputs { session.removeOutput(existingOutput) }

                    guard let microphone = AVCaptureDevice.default(for: .audio) else {
                        throw NoviRecordingIssue("The iPad microphone is unavailable.")
                    }
                    let micInput = try AVCaptureDeviceInput(device: microphone)
                    guard session.canAddInput(micInput) else {
                        throw NoviRecordingIssue("Novi could not connect to the iPad microphone.")
                    }
                    session.addInput(micInput)

                    guard session.canAddOutput(output) else {
                        throw NoviRecordingIssue("Novi could not create a microphone capture output.")
                    }
                    session.addOutput(output)
                    output.setSampleBufferDelegate(self, queue: queue)

                    let assetWriter = try AVAssetWriter(outputURL: url, fileType: .caf)
                    let recommended = output.recommendedAudioSettingsForAssetWriter(writingTo: .caf)
                    let settings: [String: Any] = recommended ?? [
                        AVFormatIDKey: Int(kAudioFormatLinearPCM),
                        AVSampleRateKey: 44_100.0,
                        AVNumberOfChannelsKey: 1,
                        AVLinearPCMBitDepthKey: 16,
                        AVLinearPCMIsFloatKey: false,
                        AVLinearPCMIsBigEndianKey: false
                    ]

                    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
                    input.expectsMediaDataInRealTime = true
                    guard assetWriter.canAdd(input) else {
                        throw NoviRecordingIssue("Novi could not prepare the microphone audio for saving.")
                    }
                    assetWriter.add(input)
                    writer = assetWriter
                    writerInput = input
                    writerStarted = false

                    session.commitConfiguration()
                    configurationOpen = false

                    if speechEnabled {
                        let transcript = NoviLiveTranscript()
                        transcript.onUpdate = update
                        transcript.onStatus = status
                        transcript.start(contextualStrings: hints)
                        liveTranscript = transcript
                    } else {
                        liveTranscript = nil
                    }

                    accepting = true
                    observeSession()
                    monitor()

                    // Blocking AVFoundation call stays off the main actor.
                    // Audio-session preparation is completed before capture starts.
                    session.startRunning()
                    guard session.isRunning else {
                        // Runtime notifications may arrive while startRunning blocks
                        // this serial queue. Retain the actual cause immediately.
                        if let underlying = runtimeError() { throw underlying }
                        throw NoviRecordingIssue("The private microphone capture session did not start.")
                    }

                    print("[NoviCaptureRecorder] private capture session started: \(url.lastPathComponent)")
                    continuation.resume()
                } catch {
                    if configurationOpen { session.commitConfiguration() }
                    fail(NoviRecordingIssue.describe(error as NSError), stopSession: true)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard accepting, errorText == nil, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let writer, let writerInput else { return }

        if writer.status == .unknown {
            guard writer.startWriting() else {
                let error = writer.error ?? NoviRecordingIssue("Novi could not start writing microphone audio.")
                firstWriteError = error
                fail(NoviRecordingIssue.describe(error as NSError))
                return
            }
            let start = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            writer.startSession(atSourceTime: start)
            firstPresentationTime = start
            writerStarted = true
        }

        guard writer.status == .writing, writerStarted else {
            if writer.status == .failed {
                let error = writer.error ?? NoviRecordingIssue("Novi's audio writer stopped unexpectedly.")
                firstWriteError = error
                fail(NoviRecordingIssue.describe(error as NSError))
            }
            return
        }

        if writerInput.isReadyForMoreMediaData {
            if writerInput.append(sampleBuffer) {
                wroteFirstBuffer = true
                lastWriteUptime = ProcessInfo.processInfo.systemUptime

                if let firstPresentationTime {
                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    let sampleDuration = CMSampleBufferGetDuration(sampleBuffer)
                    let end = sampleDuration.isValid ? CMTimeAdd(pts, sampleDuration) : pts
                    let elapsed = CMTimeGetSeconds(CMTimeSubtract(end, firstPresentationTime))
                    if elapsed.isFinite, elapsed >= 0 {
                        durationSeconds = max(durationSeconds, elapsed)
                    }
                }
            } else {
                let error = writer.error ?? NoviRecordingIssue("The microphone started, but Novi could not save the captured audio.")
                firstWriteError = error
                fail(NoviRecordingIssue.describe(error as NSError))
                return
            }
        }

        // Speech consumes the exact same native sample buffer. No second
        // microphone owner and no shared AVAudioSession are opened.
        liveTranscript?.append(sampleBuffer)
    }

    func snapshot(in directory: URL) -> String? {
        queue.sync {
            guard accepting, wroteFirstBuffer, let source = fileURL,
                  FileManager.default.fileExists(atPath: source.path) else { return nil }

            let name = "novi-ai-snapshot-\(UUID().uuidString).caf"
            let destination = directory.appendingPathComponent(name)
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: source, to: destination)
                let size = (try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size > 4096 else {
                    try? FileManager.default.removeItem(at: destination)
                    return nil
                }
                return name
            } catch {
                print("[NoviCaptureRecorder] snapshot failed: \(error.localizedDescription)")
                try? FileManager.default.removeItem(at: destination)
                return nil
            }
        }
    }

    func finish() async -> String {
        await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            queue.async { [self] in
                guard !finished else {
                    continuation.resume(returning: finalTranscript)
                    return
                }
                finished = true
                accepting = false
                heartbeat?.cancel()
                heartbeat = nil
                removeObservers()

                let speech = liveTranscript
                let speechOrigin = firstPresentationTime ?? .zero
                // Capture shutdown below is unchanged. Drain speech only after the
                // main audio writer is closed, without holding the capture queue.
                let complete: () -> Void = { [self] in
                    Task { [self] in
                        let text = await speech?.finish()
                        let needsRecovery = speech?.needsRecovery ?? true
                        let sections = speech?.sections(relativeTo: speechOrigin) ?? []
                        queue.async { [self] in
                            if let text, !text.isEmpty { finalTranscript = text }
                            finalTranscriptNeedsRecovery = needsRecovery
                            finalTranscriptSections = sections
                            liveTranscript = nil
                            continuation.resume(returning: finalTranscript)
                        }
                    }
                }

                output.setSampleBufferDelegate(nil, queue: nil)
                if session.isRunning { session.stopRunning() }

                guard let writer, let writerInput else {
                    cleanupWriterState()
                    complete()
                    return
                }

                switch writer.status {
                case .writing:
                    writerInput.markAsFinished()
                    writer.finishWriting { [weak self] in
                        guard let self else {
                            complete()
                            return
                        }
                        self.queue.async {
                            if writer.status == .failed, self.errorText == nil {
                                self.errorText = writer.error.map { NoviRecordingIssue.describe($0 as NSError) }
                            }
                            self.cleanupWriterState()
                            complete()
                        }
                    }
                case .unknown:
                    writer.cancelWriting()
                    cleanupWriterState()
                    complete()
                default:
                    if writer.status == .failed, errorText == nil {
                        errorText = writer.error.map { NoviRecordingIssue.describe($0 as NSError) }
                    }
                    cleanupWriterState()
                    complete()
                }
            }
        }
    }

    private func cleanupWriterState() {
        if useApplicationSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        writer = nil
        writerInput = nil
        writerStarted = false
    }

    private func fail(_ message: String, stopSession: Bool = false) {
        if errorText == nil { errorText = message }
        accepting = false
        heartbeat?.cancel()
        heartbeat = nil
        removeObservers()
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
        // Finalize usable buffers when Finish is requested. Cancelling a writing
        // AVAssetWriter here would discard the audio captured before interruption.
        if writer?.status == .unknown { writer?.cancelWriting() }
        print("[NoviRecording] \(message)")
    }

    private func monitor() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self, self.accepting else { return }
            if self.interrupted {
                if let started = self.interruptionStarted, ProcessInfo.processInfo.systemUptime - started > 120 {
                    self.fail("The microphone remains unavailable. Tap Finish to save the audio already captured.")
                }
                return
            }
            guard self.wroteFirstBuffer else { return }
            if ProcessInfo.processInfo.systemUptime - self.lastWriteUptime > 5 {
                self.fail("No new microphone audio arrived for five seconds. Tap Finish to preserve what was captured.")
            }
        }
        heartbeat = timer
        timer.resume()
    }

    private func observeSession() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            if let error { self?.rememberRuntimeError(error) }
            let description = error.map(NoviRecordingIssue.describe)
                ?? "The microphone capture session encountered an error."
            self?.queue.async { [weak self] in self?.fail(description) }
        })
        observers.append(center.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.accepting else { return }
                self.interrupted = true
                self.interruptionStarted = ProcessInfo.processInfo.systemUptime
            }
        })
        observers.append(center.addObserver(forName: AVCaptureSession.interruptionEndedNotification,
            object: session, queue: nil) { [weak self] _ in
                self?.queue.async { [weak self] in self?.resumeAfterInterruption() }
        })
    }

    private func resumeAfterInterruption() {
        guard accepting, !finished, interrupted else { return }
        do {
            if useApplicationSession { try AVAudioSession.sharedInstance().setActive(true) }
            if !session.isRunning { session.startRunning() }
            guard session.isRunning else { throw NoviRecordingIssue("The microphone could not resume. Tap Finish to save captured audio.") }
            interrupted = false
            interruptionStarted = nil
            lastWriteUptime = ProcessInfo.processInfo.systemUptime
        } catch { fail(NoviRecordingIssue.describe(error as NSError)) }
    }

    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }
}

struct NoviRecordingIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static func describe(_ error: NSError) -> String {
        var chain: [String] = []
        var next: NSError? = error
        var seen = Set<ObjectIdentifier>()
        while let item = next, chain.count < 5, seen.insert(ObjectIdentifier(item)).inserted {
            chain.append("\(item.domain) \(item.code): \(item.localizedDescription)")
            next = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return chain.joined(separator: " → ")
    }
}
