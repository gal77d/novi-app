import Foundation
import SwiftUI
@preconcurrency import AVFoundation

/// Durable import jobs feed the existing lecture model; analysis never owns the only source copy.
@MainActor
final class NoviRecordingImports: ObservableObject {
    static let shared = NoviRecordingImports()
    enum State: String, Codable { case queued, processing, interrupted, completed }
    struct Job: Identifiable, Codable {
        var id = UUID()
        let notebookID: UUID
        var title: String
        var sourceName: String?
        var sourceURL: String?
        var sourceKind: String?
        var captionName: String?
        var audioName: String?
        var lectureID: UUID?
        var state: State = .queued
        var detail = "Waiting to process"
    }
    struct Staged { let title: String; let fileName: String; let duration: TimeInterval }
    @Published private(set) var jobs: [Job] = []
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let manifest: URL
    private var directory: URL { LectureRecorder.documentsURL }

    private init() {
        manifest = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NoviRecordingJobs.json")
        if let data = try? Data(contentsOf: manifest), let decoded = try? JSONDecoder().decode([Job].self, from: data) {
            jobs = decoded.map { job in
                var recovered = job
                if job.state != .completed {
                    recovered.state = .interrupted
                    recovered.detail = "This recording couldn’t be processed."
                }
                return recovered
            }
        }
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(jobs).write(to: manifest, options: .atomic)
    }
    private func update(_ id: UUID, _ body: (inout Job) -> Void) throws {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        body(&jobs[index])
        try persist()
    }
    private func issue(_ text: String) -> NSError {
        NSError(domain: "NoviRecordingImport", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    func stage(_ url: URL) async throws -> Staged {
        let name = "import-source-\(UUID().uuidString).\(url.pathExtension.isEmpty ? "media" : url.pathExtension)"
        let destination = directory.appendingPathComponent(name)
        // File providers may deliver large recordings. Stream-copy on a worker.
        try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let coordinator = NSFileCoordinator()
            var coordinationError: NSError?
            var copyError: Error?
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
                do { try FileManager.default.copyItem(at: readable, to: destination) }
                catch { copyError = error }
            }
            if let error = coordinationError ?? (copyError as NSError?) { throw error }
        }.value
        do {
            let duration = try await validate(destination)
            return Staged(title: url.deletingPathExtension().lastPathComponent, fileName: name, duration: duration)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private func validate(_ url: URL) async throws -> TimeInterval {
        let asset = AVURLAsset(url: url)
        let protected = try await asset.load(.hasProtectedContent)
        guard !protected else { throw issue("This recording is protected and cannot be processed.") }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw issue("This file has no accessible audio track. Choose a recording with speech.") }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw issue("This file has no readable recording duration.") }
        return duration
    }

    func enqueue(_ staged: Staged, notebookID: UUID, store: NoviStore) throws {
        guard store.notebook(notebookID) != nil else { throw issue("The destination notebook is unavailable.") }
        let job = Job(notebookID: notebookID, title: staged.title, sourceName: staged.fileName)
        jobs.append(job)
        do { try persist() } catch { jobs.removeAll { $0.id == job.id }; throw error }
        start(job.id, store: store)
    }

    func enqueueLink(_ raw: String, notebookID: UUID, store: NoviStore) throws {
        let url = try NoviLectureLinkResolver.normalize(raw)
        if let existing = jobs.first(where: { $0.notebookID == notebookID && $0.sourceURL == url.absoluteString && $0.state != .completed }) {
            start(existing.id, store: store)
            return
        }
        guard store.notebook(notebookID) != nil else { throw issue("The destination notebook is unavailable.") }
        let job = Job(notebookID: notebookID, title: url.deletingPathExtension().lastPathComponent.isEmpty ? "Linked lecture" : url.deletingPathExtension().lastPathComponent, sourceURL: url.absoluteString)
        jobs.append(job)
        do { try persist() } catch { jobs.removeAll { $0.id == job.id }; throw error }
        start(job.id, store: store)
    }

    func enqueueTranscript(_ text: String, title: String, sourceLink: String, notebookID: UUID, store: NoviStore) throws {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, content.utf8.count <= 2_000_000 else { throw issue("Paste a transcript up to 2 MB.") }
        guard store.notebook(notebookID) != nil else { throw issue("The destination notebook is unavailable.") }
        let rawLink = sourceLink.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = rawLink.isEmpty ? nil : try NoviLectureLinkResolver.normalize(rawLink)
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var job = Job(notebookID: notebookID, title: name.isEmpty ? "Pasted lecture transcript" : name,
                      sourceURL: url?.absoluteString, sourceKind: "Pasted transcript")
        let file = "linked-captions-\(job.id.uuidString).json"
        // Plain pasted text has no verified timing. A negative start denotes untimed text.
        let cues = [NoviLectureLinkResolver.Cue(start: -1, end: 0, text: content)]
        try JSONEncoder().encode(cues).write(to: directory.appendingPathComponent(file), options: .atomic)
        job.captionName = file
        jobs.append(job)
        do { try persist() } catch { jobs.removeAll { $0.id == job.id }; try? FileManager.default.removeItem(at: directory.appendingPathComponent(file)); throw error }
        start(job.id, store: store)
    }

    /// Removes only the failed Novi-owned import after the user presses Continue.
    func discardFailed(_ id: UUID, store: NoviStore) throws {
        guard tasks[id] == nil, let job = jobs.first(where: { $0.id == id }), job.state == .interrupted else { return }
        let previous = jobs
        jobs.removeAll { $0.id == id }
        do { try persist() } catch { jobs = previous; throw error }
        let lectureID = job.lectureID ?? id
        // Never remove a live lecture or another import that happens to share an asset.
        if let lecture = store.notebook(job.notebookID)?.lectures.first(where: { $0.id == lectureID }),
           lecture.sourceKind != nil, lecture.sourceKind?.lowercased() != "live lecture" {
            store.deleteLecture(bookID: job.notebookID, lectureID: lectureID)
            store.flushRecordingChanges()
        }
        let names = [job.sourceName, job.audioName, job.captionName,
                     "transcript-progress-\(id.uuidString).json"].compactMap { $0 }
        for name in names {
            guard !name.isEmpty, (name as NSString).lastPathComponent == name,
                  ["import-source-", "linked-source-", "lecture-import-", "linked-captions-", "transcript-progress-"].contains(where: { name.hasPrefix($0) }),
                  !jobs.contains(where: { $0.sourceName == name || $0.audioName == name || $0.captionName == name }) else { continue }
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    func start(_ id: UUID, store: NoviStore) {
        guard tasks[id] == nil, let job = jobs.first(where: { $0.id == id }), job.state != .completed else { return }
        if !tasks.isEmpty {
            try? update(id) { $0.state = .queued; $0.detail = "Queued. Another recording is being processed first." }
            return
        }
        tasks[id] = Task { @MainActor in
            defer {
                tasks[id] = nil
                if let next = jobs.first(where: { $0.state == .queued }) { start(next.id, store: store) }
            }
            do {
                if job.sourceURL != nil, job.lectureID == nil, job.captionName == nil, job.audioName == nil {
                    try update(id) { $0.sourceName = nil }
                }
                try update(id) { $0.state = .processing; $0.detail = "Preparing recording…" }
                try await process(id, store: store)
            } catch {
                let detail = "This recording couldn’t be processed."
                do { try update(id) { $0.state = .interrupted; $0.detail = detail } }
                catch {
                    if let i = jobs.firstIndex(where: { $0.id == id }) {
                        jobs[i].state = .interrupted
                        jobs[i].detail = "This recording couldn’t be processed."
                    }
                }
            }
        }
    }

    private func process(_ id: UUID, store: NoviStore) async throws {
        guard var job = jobs.first(where: { $0.id == id }), store.notebook(job.notebookID) != nil else { throw issue("The destination notebook is unavailable.") }
        if job.sourceName == nil && job.captionName == nil, let raw = job.sourceURL, let url = URL(string: raw) {
            try update(id) { $0.detail = "Checking available lecture captions and media…" }
            switch try await NoviLectureLinkResolver.resolve(url) {
            case .media(let temporary, let title):
                defer { try? FileManager.default.removeItem(at: temporary) }
                let name = "linked-source-\(UUID().uuidString).\(temporary.pathExtension)"
                try FileManager.default.moveItem(at: temporary, to: directory.appendingPathComponent(name))
                try update(id) { $0.sourceName = name; $0.title = title }
                job.sourceName = name; job.title = title
            case .captions(let cues, let title):
                let name = "linked-captions-\(id.uuidString).json"
                try JSONEncoder().encode(cues).write(to: directory.appendingPathComponent(name), options: .atomic)
                try update(id) { $0.captionName = name; $0.title = title }
                job.captionName = name; job.title = title
            }
        }
        if let captionName = job.captionName {
            let cues = try JSONDecoder().decode([NoviLectureLinkResolver.Cue].self, from: Data(contentsOf: directory.appendingPathComponent(captionName)))
            guard !cues.isEmpty else { throw issue("The source returned no readable captions.") }
            let transcript = cues.map { ($0.start < 0 ? $0.text : "[\(LectureRecorder.format($0.start))] \($0.text)") }.joined(separator: "\n")
            let lectureID = job.lectureID ?? id
            if store.notebook(job.notebookID)?.lectures.contains(where: { $0.id == lectureID }) != true {
                var lecture = NoviLecture(fileName: "", duration: cues.map(\.end).max() ?? 0)
                lecture.id = lectureID; lecture.sourceKind = job.sourceKind ?? "Linked captions"
                lecture.sourceTitle = job.title; lecture.sourceURL = job.sourceURL; lecture.transcript = transcript
                store.addLecture(bookID: job.notebookID, lecture: lecture)
            }
            store.flushRecordingChanges()
            try update(id) { $0.lectureID = lectureID; $0.state = .completed; $0.detail = "Finished — your lecture transcript is saved in Lectures." }
            return
        }
        guard let sourceName = job.sourceName else { throw issue("No saved recording is available.") }
        let source = directory.appendingPathComponent(sourceName)
        try update(id) { $0.detail = "Opening saved audio…" }
        let duration = try await validate(source)
        let audioName = job.audioName ?? "lecture-import-\(id.uuidString).m4a"
        let audio = directory.appendingPathComponent(audioName)
        if job.audioName == nil || !FileManager.default.fileExists(atPath: audio.path) {
            try update(id) { $0.detail = "Preparing audio. Original recording is saved." }
            let temporary = directory.appendingPathComponent("extract-\(UUID().uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let exporter = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A) else { throw issue("This audio format cannot be converted. Try an M4A, MP3, WAV or MP4 recording.") }
            try await exporter.export(to: temporary, as: .m4a)
            if FileManager.default.fileExists(atPath: audio.path) { try FileManager.default.removeItem(at: audio) }
            try FileManager.default.moveItem(at: temporary, to: audio)
            try update(id) { $0.audioName = audioName }
        }
        // Stable ID makes crash/retry attachment idempotent.
        let lectureID = job.lectureID ?? id
        guard let notebook = store.notebook(job.notebookID) else { throw issue("The destination notebook is unavailable.") }
        if !notebook.lectures.contains(where: { $0.id == lectureID }) {
            var lecture = NoviLecture(fileName: audioName, duration: duration)
            lecture.id = lectureID
            lecture.sourceKind = job.sourceKind ?? (job.sourceURL == nil ? "Imported recording" : "Linked recording")
            lecture.sourceTitle = job.title
            lecture.sourceURL = job.sourceURL
            store.addLecture(bookID: job.notebookID, lecture: lecture)
        }
        store.flushRecordingChanges()
        try update(id) { $0.lectureID = lectureID; $0.detail = "Transcribing. Audio is already available in Lectures." }
        let granted = await withCheckedContinuation { continuation in
            NoviLiveTranscript.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard granted else { throw issue("Enable Speech Recognition permission to transcribe. Audio is already saved in Lectures.") }
        let transcript = try await NoviImportedTranscript.transcribe(fileName: audioName, jobID: id) { text, completed, total in
            store.updateLectureTranscript(bookID: job.notebookID, lectureID: lectureID, transcript: text)
            store.flushRecordingChanges()
            try self.update(id) { $0.detail = "Transcribing part \(completed) of \(total). Completed text is saved in Lectures." }
        }
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw issue("No speech was recognized. The recording is available in Lectures.") }
        store.updateLectureTranscript(bookID: job.notebookID, lectureID: lectureID, transcript: transcript)
        store.flushRecordingChanges()
        try update(id) { $0.state = .completed; $0.detail = "Finished — your recording is saved in Lectures." }
    }
}
