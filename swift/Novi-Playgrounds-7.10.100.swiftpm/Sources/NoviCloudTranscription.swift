import Foundation
@preconcurrency import AVFoundation
import CryptoKit

/// Saved-audio backup only. Does not open the microphone or replace local speech.
@MainActor
enum NoviCloudTranscription {
    static func transcribe(url: URL) async throws -> String {
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw NoviCloudFailure(message: "The saved audio has no readable duration.") }
        // Restore session through the same private-backend authentication flow.
        if NoviHostedSessionStore.load()?.isUsable != true {
            _ = await NoviHostedAuthClient.shared.restoreSessionProfile()
        }
        guard let session = NoviHostedSessionStore.load(), session.isUsable else {
            throw NoviCloudFailure(message: "On-device speech is unavailable. Sign in to Novi for backup transcription; your recording is saved.")
        }
        var transcript: [String] = []
        let count = Int(ceil(duration / 45))
        let cache = LectureRecorder.documentsURL.appendingPathComponent("SpeechBackup", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        for index in 0..<count {
            try Task.checkCancellation()
            let start = Double(index) * 45
            let wav = try await Task.detached(priority: .utility) {
                try pcmPart(url: url, start: start, duration: min(45, duration - start))
            }.value
            var fingerprint = Data((session.userID ?? session.email).utf8)
            fingerprint.append(wav)
            let key = SHA256.hash(data: fingerprint).map { String(format: "%02x", $0) }.joined()
            let checkpoint = cache.appendingPathComponent(key + ".txt")
            if let text = try? String(contentsOf: checkpoint, encoding: .utf8), !text.isEmpty {
                transcript.append(text); continue
            }
            var request = URLRequest(url: NoviCloudAI.endpoint.deletingLastPathComponent().appendingPathComponent("transcribe"))
            request.httpMethod = "POST"; request.timeoutInterval = 100
            request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["audio": "data:audio/wav;base64," + wav.base64EncodedString()])
            let (bytes, response) = try await URLSession.shared.data(for: request)
            try Task.checkCancellation()
            struct Reply: Decodable { let text: String?; let error: String? }
            let reply = try? JSONDecoder().decode(Reply.self, from: bytes)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let text = reply?.text,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NoviCloudFailure(message: reply?.error ?? "Backup transcription could not finish. Your audio and completed parts are saved.")
            }
            try text.write(to: checkpoint, atomically: true, encoding: .utf8)
            transcript.append(text)
        }
        return transcript.joined(separator: "\n\n")
    }

    nonisolated static func pcmPart(url: URL, start: Double, duration: Double) throws -> Data {
        let file = try AVAudioFile(forReading: url)
        let inputFormat = file.processingFormat
        file.framePosition = min(file.length, AVAudioFramePosition(start * inputFormat.sampleRate))
        let frames = min(file.length - file.framePosition, AVAudioFramePosition(ceil(duration * inputFormat.sampleRate)))
        guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frames)),
              let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat),
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(ceil(duration * 16000) + 64)) else {
            throw NoviCloudFailure(message: "The audio could not be prepared for backup transcription.")
        }
        try file.read(into: input, frameCount: AVAudioFrameCount(frames))
        var supplied = false
        var issue: NSError?
        let status = converter.convert(to: output, error: &issue) { _, state in
            if supplied { state.pointee = .endOfStream; return nil }
            supplied = true; state.pointee = .haveData; return input
        }
        guard status != .error, output.frameLength > 0, let samples = output.int16ChannelData?[0] else {
            throw issue ?? NSError(domain: "NoviAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Audio conversion failed."])
        }
        let audio = Data(bytes: samples, count: Int(output.frameLength) * 2)
        var wav = Data("RIFF".utf8)
        func u32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) } }
        func u16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) } }
        u32(UInt32(36 + audio.count)); wav.append(Data("WAVEfmt ".utf8)); u32(16)
        u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        wav.append(Data("data".utf8)); u32(UInt32(audio.count)); wav.append(audio)
        return wav
    }
}
