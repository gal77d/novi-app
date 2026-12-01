import Foundation
@preconcurrency import Speech

/// All callback/timeout/cancellation state is confined to the main actor.
@MainActor
final class NoviFileSpeechRequest {
    private var task: SFSpeechRecognitionTask?
    private var continuation: CheckedContinuation<String, Error>?
    private var deadline: DispatchWorkItem?
    private var cancelled = false
    private var bestText = ""

    func run(url: URL, locale: Locale) async throws -> String {
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw NoviCloudFailure(message: "On-device speech is unavailable for this language.")
        }
        recognizer.queue = OperationQueue.main
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let request = SFSpeechURLRecognitionRequest(url: url)
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            request.addsPunctuation = true
            let deadline = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.complete(.failure(NoviCloudFailure(message: "On-device transcription timed out.")))
                }
            }
            self.deadline = deadline
            DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: deadline)
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                // Copy values before the actor hop; Speech result objects stay on their callback queue.
                let text = result?.bestTranscription.formattedString
                let final = result?.isFinal ?? false
                Task { @MainActor [weak self] in
                    guard let self, self.continuation != nil else { return }
                    if let text, !text.isEmpty { self.bestText = text }
                    if let error { self.complete(.failure(error)) }
                    else if final { self.complete(.success(self.bestText.trimmingCharacters(in: .whitespacesAndNewlines))) }
                }
            }
        }
    }
    func cancel() { cancelled = true; complete(.failure(CancellationError())) }
    private func complete(_ result: Result<String, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        deadline?.cancel(); deadline = nil
        task?.cancel(); task = nil
        continuation.resume(with: result)
    }
}
