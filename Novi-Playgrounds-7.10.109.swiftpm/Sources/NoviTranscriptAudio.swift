import Foundation

/// The WAV produced by pcmPart has a 44-byte header and signed 16-bit mono samples.
enum NoviTranscriptAudio {
    static func isSilentWAV(_ data: Data) -> Bool {
        guard data.count > 44 else { return true }
        return data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var index = 44
            while index + 1 < bytes.count {
                let value = Int(Int16(bitPattern: UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)))
                // Only near-digital silence: do not discard quiet voices.
                if abs(value) > 8 { return false }
                index += 2
            }
            return true
        }
    }
}
