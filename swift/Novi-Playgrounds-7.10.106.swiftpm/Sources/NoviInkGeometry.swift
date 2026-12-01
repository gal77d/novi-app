import Foundation
import simd

enum NoviInkGeometry {
    static let epsilon: Float = 0.000_1

    static func length(_ p: SIMD2<Float>) -> Float { simd_length(p) }

    static func normalized(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let magnitude = length(p)
        guard magnitude > epsilon else { return SIMD2<Float>(1, 0) }
        return p / magnitude
    }

    static func mix(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ t: Float) -> SIMD2<Float> {
        a + (b - a) * t
    }

    static func clamp(_ x: Float, _ a: Float, _ b: Float) -> Float {
        min(b, max(a, x))
    }

    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = clamp((x - a) / max(b - a, epsilon), 0, 1)
        return t * t * (3 - 2 * t)
    }

    /// First-order low-pass coefficient expressed as a cutoff frequency.
    /// Higher cutoffs follow the Pencil more tightly; lower cutoffs suppress jitter.
    static func lowPassAlpha(cutoffHz: Float, dt: Float) -> Float {
        let safeDt = clamp(dt, 1.0 / 360.0, 1.0 / 24.0)
        let cutoff = max(0.01, cutoffHz)
        return 1.0 - exp(-2.0 * Float.pi * cutoff * safeDt)
    }

    static func angleLerp(_ a: Float, _ b: Float, _ t: Float) -> Float {
        var delta = (b - a).truncatingRemainder(dividingBy: Float.pi * 2)
        if delta > Float.pi { delta -= Float.pi * 2 }
        if delta < -Float.pi { delta += Float.pi * 2 }
        return a + delta * clamp(t, 0, 1)
    }

    static func turningAngle(previous: SIMD2<Float>, current: SIMD2<Float>) -> Float {
        let previousLength = length(previous)
        let currentLength = length(current)
        guard previousLength > epsilon, currentLength > epsilon else { return 0 }
        let dot = simd_dot(previous / previousLength, current / currentLength)
        return acos(clamp(dot, -1, 1))
    }
}

/// Legacy deterministic resampler retained for saved-stroke replay/tests. The live
/// production path never oversamples Pencil input; it only reduces redundant samples.
enum NoviSpatialResampler {
    static func resample(_ input: [NoviRawInkSample], spacing: Float) -> [NoviRawInkSample] {
        guard input.count > 1 else { return input }
        let step = max(0.08, spacing)
        var result: [NoviRawInkSample] = [input[0]]
        var carry: Float = 0
        var a = input[0]

        for b in input.dropFirst() {
            var remaining = NoviInkGeometry.length(b.position - a.position)
            while remaining + carry >= step, remaining > NoviInkGeometry.epsilon {
                let u = (step - carry) / remaining
                var sample = b
                sample.position = NoviInkGeometry.mix(a.position, b.position, u)
                sample.timestamp = a.timestamp + (b.timestamp - a.timestamp) * Double(u)
                sample.pressure = a.pressure + (b.pressure - a.pressure) * u
                sample.altitude = a.altitude + (b.altitude - a.altitude) * u
                sample.azimuth = NoviInkGeometry.angleLerp(a.azimuth, b.azimuth, u)
                if let oldRoll = a.roll {
                    sample.roll = NoviInkGeometry.angleLerp(oldRoll, b.roll ?? oldRoll, u)
                }
                result.append(sample)
                a = sample
                remaining = NoviInkGeometry.length(b.position - a.position)
                carry = 0
            }
            carry += remaining
            a = b
        }

        if let last = input.last, let current = result.last {
            let distance = NoviInkGeometry.length(current.position - last.position)
            if distance > 0.000_5 || abs(current.timestamp - last.timestamp) > 0.000_001 {
                result.append(last)
            }
        }
        return result
    }
}

enum NoviCornerDetector {
    /// Offline corner confidence used by refinement. Endpoints are protected.
    static func confidence(_ samples: [NoviRawInkSample], index: Int) -> Float {
        guard index > 0, index + 1 < samples.count else { return 1 }
        let incoming = samples[index].position - samples[index - 1].position
        let outgoing = samples[index + 1].position - samples[index].position
        let angle = NoviInkGeometry.turningAngle(previous: incoming, current: outgoing)
        let dt = max(0.001, Float(samples[index + 1].timestamp - samples[index - 1].timestamp))
        let speed = NoviInkGeometry.length(samples[index + 1].position - samples[index - 1].position) / dt
        let turn = NoviInkGeometry.smoothstep(0.24, 1.05, angle)
        let slowBoost = 1.0 - 0.28 * NoviInkGeometry.smoothstep(500, 1_800, speed)
        return NoviInkGeometry.clamp(turn * slowBoost, 0, 1)
    }
}
