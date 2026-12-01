import Foundation

/// Debug-only compatible deterministic input archive. It intentionally stores no
/// rendered pixels, so tuning runs compare the same raw Pencil observations.
struct NoviRawStrokeCapture: Codable {
    var createdAt = Date()
    var samples: [NoviRawInkSample]
}

enum NoviInkReplay {
    static func replay(_ capture: NoviRawStrokeCapture, configuration: NoviPenConfiguration) -> NoviStroke? {
        NoviStrokeFinalizer.finalize(capture.samples, configuration: configuration)
    }
    static func archive(_ samples: [NoviRawInkSample]) -> Data { (try? JSONEncoder().encode(NoviRawStrokeCapture(samples: samples))) ?? Data() }
    static func restore(_ data: Data) -> NoviRawStrokeCapture? { try? JSONDecoder().decode(NoviRawStrokeCapture.self, from: data) }
}
