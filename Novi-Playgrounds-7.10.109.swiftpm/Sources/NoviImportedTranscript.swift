import Foundation
@preconcurrency import AVFoundation

/// Import-only checkpointing. The working live transcription implementation is unchanged.
@MainActor
enum NoviImportedTranscript {
    private struct Checkpoint: Codable {
        let audioName: String
        let size: Int
        let modified: Date?
        let total: Int
        var parts: [String]
    }
    static func transcribe(fileName: String, jobID: UUID,
                           progress: (String, Int, Int) throws -> Void) async throws -> String {
        let folder = LectureRecorder.documentsURL
        let audio = folder.appendingPathComponent(fileName)
        let attributes = try audio.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let asset = AVURLAsset(url: audio)
        let actualDuration = try await asset.load(.duration).seconds
        guard actualDuration.isFinite, actualDuration > 0 else {
            throw NSError(domain: "NoviImportTranscript", code: 1, userInfo: [NSLocalizedDescriptionKey: "The saved audio has no readable duration."])
        }
        let seconds = 45.0
        let total = Int(ceil(actualDuration / seconds))
        let stateURL = folder.appendingPathComponent("transcript-progress-\(jobID.uuidString).json")
        var state = Checkpoint(audioName: fileName, size: attributes.fileSize ?? 0,
                               modified: attributes.contentModificationDate, total: total, parts: [])
        if let data = try? Data(contentsOf: stateURL), let saved = try? JSONDecoder().decode(Checkpoint.self, from: data),
           saved.audioName == state.audioName, saved.size == state.size, saved.modified == state.modified,
           saved.total == total, saved.parts.count <= total { state = saved }
        func assembled(_ parts: [String]) -> String {
            parts.enumerated().map { index, text in
                "[\(LectureRecorder.format(Double(index) * seconds))] \(text)"
            }.joined(separator: "\n\n")
        }
        if !state.parts.isEmpty { try progress(assembled(state.parts), state.parts.count, total) }
        while state.parts.count < total {
            try Task.checkCancellation()
            let start = Double(state.parts.count) * seconds
            let length = min(seconds, actualDuration - start)
            let chunkName = "transcript-chunk-\(UUID().uuidString).m4a"
            let chunkURL = folder.appendingPathComponent(chunkName)
            defer { try? FileManager.default.removeItem(at: chunkURL) }
            guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                throw NSError(domain: "NoviImportTranscript", code: 2, userInfo: [NSLocalizedDescriptionKey: "The audio could not be prepared for transcription. Completed parts are retained."])
            }
            exporter.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: length, preferredTimescale: 600))
            try await exporter.export(to: chunkURL, as: .m4a)
            // An unsuccessful part is not silently treated as silence or completion.
            let text = try await NoviAI.transcribe(fileName: chunkName)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                throw NSError(domain: "NoviImportTranscript", code: 3, userInfo: [NSLocalizedDescriptionKey: "No clear speech was recognized in this part. Earlier text is saved; retry can continue here."])
            }
            state.parts.append(text)
            try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
            try progress(assembled(state.parts), state.parts.count, total)
        }
        return assembled(state.parts)
    }
}
