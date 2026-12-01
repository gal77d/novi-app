import UIKit

/// Captures the highest-fidelity Apple Pencil samples UIKit exposes.
/// Predicted samples are never persisted and are replaced on every real event.
final class NoviPencilInputCollector {
    private var nextSequence: UInt64 = 0
    private(set) var predictionGeneration: UInt64 = 0

    func resetStroke() {
        predictionGeneration &+= 1
    }

    func actual(
        for touch: UITouch,
        event: UIEvent?,
        in view: UIView,
        pagePoint: (CGPoint) -> CGPoint
    ) -> [NoviRawInkSample] {
        let source = event?.coalescedTouches(for: touch) ?? [touch]
        var samples = collect(source, kind: .coalesced, in: view, pagePoint: pagePoint)
        if !samples.isEmpty { samples[samples.count - 1].kind = .actual }
        return samples
    }

    func predicted(
        for touch: UITouch,
        event: UIEvent?,
        in view: UIView,
        pagePoint: (CGPoint) -> CGPoint
    ) -> [NoviRawInkSample] {
        predictionGeneration &+= 1
        return collect(event?.predictedTouches(for: touch) ?? [], kind: .predicted, in: view, pagePoint: pagePoint)
    }

    private func collect(
        _ touches: [UITouch],
        kind: NoviSampleKind,
        in view: UIView,
        pagePoint: (CGPoint) -> CGPoint
    ) -> [NoviRawInkSample] {
        var output: [NoviRawInkSample] = []
        output.reserveCapacity(touches.count)

        for touch in touches where touch.type == .pencil {
            nextSequence &+= 1
            // Apple's drawing guidance specifically recommends preciseLocation for
            // high-fidelity Pencil capture rather than the interaction-oriented location.
            let viewLocation = touch.preciseLocation(in: view)
            let logical = pagePoint(viewLocation)
            let maximum = max(0.001, touch.maximumPossibleForce)
            let normalizedPressure = Float(min(1, max(0, touch.force / maximum)))
            let roll: Float?
            if #available(iOS 17.5, *) {
                roll = Float(touch.rollAngle)
            } else {
                roll = nil
            }

            output.append(
                NoviRawInkSample(
                    sequence: nextSequence,
                    timestamp: touch.timestamp,
                    position: SIMD2(Float(logical.x), Float(logical.y)),
                    pressure: normalizedPressure,
                    altitude: Float(touch.altitudeAngle),
                    azimuth: Float(touch.azimuthAngle(in: view)),
                    roll: roll,
                    kind: kind,
                    estimatedPropertiesMask: UInt64(touch.estimatedProperties.rawValue),
                    confidence: kind == .predicted ? 0.55 : 1.0
                )
            )
        }
        return output
    }
}
