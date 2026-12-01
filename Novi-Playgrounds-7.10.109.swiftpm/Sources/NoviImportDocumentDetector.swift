import UIKit
@preconcurrency import Vision

/// Local Vision requests only: no network, API key or paid inference.
enum NoviImportDocumentDetector {
    static func boundary(in image: CGImage) -> CGRect? {
        let documents = VNDetectDocumentSegmentationRequest()
        let rectangles = VNDetectRectanglesRequest()
        rectangles.maximumObservations = 8
        rectangles.minimumConfidence = 0.85
        rectangles.minimumAspectRatio = 0.1
        rectangles.maximumAspectRatio = 1
        rectangles.minimumSize = 0.15
        let text = VNDetectTextRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([documents, rectangles, text]) }
        catch { return nil }
        let candidates = (documents.results ?? []) + (rectangles.results ?? [])
        let textBoxes = (text.results ?? []).map(\.boundingBox)
        // Vision coordinates start at bottom-left. Only accept nearly axis-aligned
        // paper boundaries: perspective correction would move existing annotations.
        let valid = candidates.filter { item in
            let b = item.boundingBox
            guard item.confidence >= 0.85, b.width * b.height >= 0.12,
                  b.width * b.height < 0.98 else { return false }
            let skew = max(abs(item.topLeft.y - item.topRight.y), abs(item.bottomLeft.y - item.bottomRight.y))
            guard skew < 0.025 else { return false }
            let expanded = b.insetBy(dx: -0.008, dy: -0.008)
            return textBoxes.allSatisfy { expanded.contains($0) }
        }
        guard let chosen = valid.min(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }) else { return nil }
        let b = chosen.boundingBox
        return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
            .insetBy(dx: -0.003, dy: -0.003)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}
