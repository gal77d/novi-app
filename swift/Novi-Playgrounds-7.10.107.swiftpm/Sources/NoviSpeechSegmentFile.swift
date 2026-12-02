import Foundation
import CoreMedia
@preconcurrency import AVFoundation

/// A transcription sidecar fed by existing capture buffers. Never owns a microphone.
final class NoviSpeechSegmentFile {
    let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private(set) var failed = false
    private var began = false

    init(url: URL, format: CMFormatDescription) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .caf)
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw NSError(domain: "NoviSpeechFile", code: 1) }
        writer.add(input)
    }

    func append(_ buffer: CMSampleBuffer) {
        guard !failed else { return }
        if !began {
            guard writer.startWriting() else { failed = true; return }
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(buffer))
            began = true
        }
        guard input.isReadyForMoreMediaData, input.append(buffer) else { failed = true; return }
    }

    func finish(_ completion: @escaping (Bool) -> Void) {
        guard began, writer.status == .writing else {
            writer.cancelWriting(); completion(false); return
        }
        input.markAsFinished()
        writer.finishWriting { [self] in completion(!failed && writer.status == .completed) }
    }
}
