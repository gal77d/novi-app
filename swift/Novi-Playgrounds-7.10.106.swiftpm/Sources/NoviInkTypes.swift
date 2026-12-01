import Foundation
import simd

// MARK: - Persistent Novi ink model

enum NoviSampleKind: UInt8, Codable { case actual, coalesced, predicted }

enum NoviPenStyle: String, Codable, CaseIterable { case ball, fountain, brush }

struct NoviPenConfiguration: Codable, Equatable {
    var baseWidth: Float
    var stabilization: Float
    var refinement: Float
    var pressureSensitivity: Float
    var tipSharpness: Float
    var tipFlatness: Float
    var reactsToRotation: Bool
    var style: NoviPenStyle
    var colorRGBA: SIMD4<Float>

    static let everyday = NoviPenConfiguration(
        baseWidth: 0.75, stabilization: 0.08, refinement: 0.08,
        pressureSensitivity: 0.0, tipSharpness: 0.04, tipFlatness: 0.0,
        reactsToRotation: false, style: .ball,
        colorRGBA: SIMD4<Float>(0.04, 0.04, 0.05, 1)
    )
}

struct NoviRawInkSample: Codable, Equatable {
    var sequence: UInt64
    var timestamp: Double
    var position: SIMD2<Float> // Logical page/world coordinates only.
    var pressure: Float
    var altitude: Float
    var azimuth: Float
    var roll: Float?
    var kind: NoviSampleKind
    var estimatedPropertiesMask: UInt64
    var confidence: Float
}

struct NoviModelledSample {
    var timestamp: Double
    var position: SIMD2<Float>
    var arcLength: Float
    var velocity: SIMD2<Float>
    var speed: Float
    var pressure: Float
    var altitude: Float
    var azimuth: Float
    var roll: Float?
    var cornerConfidence: Float
}

struct NoviBrushKnot {
    var position: SIMD2<Float>
    var tangent: SIMD2<Float>
    var normal: SIMD2<Float>
    var halfWidth: Float
    var nibMajorRadius: Float
    var nibMinorRadius: Float
    var nibAngle: Float
    var leftEdge: SIMD2<Float>
    var rightEdge: SIMD2<Float>
    var opacity: Float
    var arcLength: Float
}

struct NoviInkVertex {
    var position: SIMD2<Float>
    var edgeCoordinate: Float
    var opacity: Float
}

struct NoviStrokeMesh: Codable, Equatable {
    var vertices: [NoviInkVertexRecord]
    var bounds: NoviInkRect
}

struct NoviInkVertexRecord: Codable, Equatable {
    var x: Float; var y: Float; var edge: Float; var opacity: Float
}

struct NoviInkRect: Codable, Equatable {
    var x: Float; var y: Float; var width: Float; var height: Float

    var cgRect: CGRect {
        CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height))
    }
}

struct NoviStroke: Codable, Equatable, Identifiable {
    var id: UUID
    var configuration: NoviPenConfiguration
    var actualSamples: [NoviRawInkSample]
    // Predictions are deliberately non-authoritative and are never encoded.
    var finalMesh: NoviStrokeMesh?
    var bounds: NoviInkRect
    var isFinalized: Bool
}

struct NoviInkDocument: Codable, Equatable {
    static let version = 1
    var version: Int = NoviInkDocument.version
    var strokes: [NoviStroke] = []
}
