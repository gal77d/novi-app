import Foundation
import simd

// MARK: - Low-latency handwriting model

/// Causal handwriting model. Nothing here looks into future samples, so the point
/// currently under the Pencil never shifts because later predictions arrived.
/// The filter uses a One-Euro-style adaptive cutoff, then hard-bounds positional
/// lag in page space. Corners and reversals bypass smoothing almost entirely.
enum NoviStylusFilter {
    static func model(
        _ input: [NoviRawInkSample],
        configuration: NoviPenConfiguration
    ) -> [NoviModelledSample] {
        guard let first = input.first else { return [] }

        var output: [NoviModelledSample] = []
        output.reserveCapacity(input.count)

        var filteredPosition = first.position
        var filteredVelocity = SIMD2<Float>(repeating: 0)
        var filteredPressure = pressureFloor(first.pressure)
        var filteredAzimuth = first.azimuth
        var filteredRoll = first.roll
        var previousRawPosition = first.position
        var previousRawVector = SIMD2<Float>(repeating: 0)
        var previousTimestamp = first.timestamp
        var arcLength: Float = 0

        output.append(
            NoviModelledSample(
                timestamp: first.timestamp,
                position: filteredPosition,
                arcLength: 0,
                velocity: SIMD2<Float>(repeating: 0),
                speed: 0,
                pressure: filteredPressure,
                altitude: first.altitude,
                azimuth: filteredAzimuth,
                roll: filteredRoll,
                cornerConfidence: 1
            )
        )

        guard input.count > 1 else { return output }

        for raw in input.dropFirst() {
            let dt = NoviInkGeometry.clamp(
                Float(raw.timestamp - previousTimestamp),
                1.0 / 360.0,
                1.0 / 24.0
            )
            let rawVector = raw.position - previousRawPosition
            let rawVelocity = rawVector / dt
            let rawSpeed = NoviInkGeometry.length(rawVelocity)
            let turnAngle = NoviInkGeometry.turningAngle(previous: previousRawVector, current: rawVector)
            let reversal = turnAngle > 2.25 ? 1.0 as Float : 0.0
            let corner = max(
                reversal,
                NoviInkGeometry.smoothstep(0.28, 1.08, turnAngle)
                    * (1.0 - 0.22 * NoviInkGeometry.smoothstep(700, 2_400, rawSpeed))
            )

            let stabilization = NoviInkGeometry.clamp(configuration.stabilization, 0, 1)
            let position: SIMD2<Float>
            if stabilization < 0.002 || raw.kind == .predicted && raw.confidence < 0.15 {
                position = raw.position
            } else {
                // Stabilization lowers the resting cutoff, while velocity raises it.
                // Default handwriting (roughly 5-10%) remains very close to raw Pencil.
                let minCutoff = 30.0 - 25.0 * stabilization
                let beta = 0.050 - 0.030 * stabilization
                let adaptiveCutoff = minCutoff + beta * rawSpeed
                var alpha = NoviInkGeometry.lowPassAlpha(cutoffHz: adaptiveCutoff, dt: dt)

                // Tiny letters, joins, V-shapes and direction reversals must not be
                // rounded off by a generic smoothing filter.
                alpha = max(alpha, 0.30 + 0.68 * corner)
                if raw.kind == .predicted {
                    // Predictions are there to close the visual gap under the tip,
                    // not to introduce another visibly smoothed trajectory.
                    alpha = max(alpha, 0.82)
                }

                var candidate = NoviInkGeometry.mix(filteredPosition, raw.position, alpha)

                // Hard latency budget: even at high stabilization the rendered line
                // may never trail the real Pencil by more than a small fraction of a
                // normal handwriting stroke width.
                let lagVector = raw.position - candidate
                let lag = NoviInkGeometry.length(lagVector)
                let maxLag = max(0.28, configuration.baseWidth * (0.42 + 0.55 * stabilization))
                if lag > maxLag {
                    candidate = raw.position - NoviInkGeometry.normalized(lagVector) * maxLag
                }
                position = candidate
            }

            let velocityAlpha = NoviInkGeometry.lowPassAlpha(cutoffHz: 20, dt: dt)
            filteredVelocity = NoviInkGeometry.mix(filteredVelocity, rawVelocity, velocityAlpha)

            let pressureTarget = pressureFloor(raw.pressure)
            let pressureCutoff: Float
            switch configuration.style {
            case .ball: pressureCutoff = 40
            case .fountain: pressureCutoff = 22
            case .brush: pressureCutoff = 16
            }
            let pressureAlpha = NoviInkGeometry.lowPassAlpha(cutoffHz: pressureCutoff, dt: dt)
            filteredPressure += (pressureTarget - filteredPressure) * pressureAlpha

            if configuration.reactsToRotation {
                let orientationAlpha = NoviInkGeometry.lowPassAlpha(cutoffHz: 16, dt: dt)
                filteredAzimuth = NoviInkGeometry.angleLerp(filteredAzimuth, raw.azimuth, orientationAlpha)
                if let roll = raw.roll {
                    if let prior = filteredRoll {
                        filteredRoll = NoviInkGeometry.angleLerp(prior, roll, orientationAlpha)
                    } else {
                        filteredRoll = roll
                    }
                }
            } else {
                filteredAzimuth = raw.azimuth
                filteredRoll = raw.roll
            }

            let segment = NoviInkGeometry.length(position - filteredPosition)
            arcLength += segment
            output.append(
                NoviModelledSample(
                    timestamp: raw.timestamp,
                    position: position,
                    arcLength: arcLength,
                    velocity: filteredVelocity,
                    speed: NoviInkGeometry.length(filteredVelocity),
                    pressure: filteredPressure,
                    altitude: raw.altitude,
                    azimuth: filteredAzimuth,
                    roll: filteredRoll,
                    cornerConfidence: NoviInkGeometry.clamp(corner, 0, 1)
                )
            )

            filteredPosition = position
            previousRawPosition = raw.position
            previousRawVector = rawVector
            previousTimestamp = raw.timestamp
        }

        return output
    }

    private static func pressureFloor(_ pressure: Float) -> Float {
        NoviInkGeometry.clamp(pressure, 0.03, 1)
    }
}

/// Removes sensor points that add no visible geometry. Unlike the old resampler,
/// this never manufactures dozens of synthetic points between fast Pencil samples.
enum NoviModelledSampleReducer {
    static func reduce(_ input: [NoviModelledSample], baseWidth: Float) -> [NoviModelledSample] {
        guard input.count > 2 else { return input }
        let minimumDistance = NoviInkGeometry.clamp(baseWidth * 0.24, 0.12, 0.72)
        let maximumInterval: Double = 1.0 / 90.0

        var output: [NoviModelledSample] = []
        output.reserveCapacity(input.count)
        output.append(input[0])
        var lastKept = input[0]

        for sample in input.dropFirst().dropLast() {
            let distance = NoviInkGeometry.length(sample.position - lastKept.position)
            let elapsed = sample.timestamp - lastKept.timestamp
            let isCorner = sample.cornerConfidence > 0.23
            if distance >= minimumDistance || elapsed >= maximumInterval || isCorner {
                output.append(sample)
                lastKept = sample
            }
        }

        if let last = input.last {
            if let current = output.last,
               NoviInkGeometry.length(last.position - current.position) < 0.000_5,
               abs(last.timestamp - current.timestamp) < 0.000_001 {
                output[output.count - 1] = last
            } else {
                output.append(last)
            }
        }
        return output
    }
}

// MARK: - Brush model

enum NoviBrushModel {
    static func knots(
        _ samples: [NoviModelledSample],
        configuration: NoviPenConfiguration,
        proofMode: Bool
    ) -> [NoviBrushKnot] {
        guard !samples.isEmpty else { return [] }
        let totalArc = max(samples.last?.arcLength ?? 0, 0.001)
        var output: [NoviBrushKnot] = []
        output.reserveCapacity(samples.count)
        var previousHalfWidth = max(0.08, configuration.baseWidth * 0.5)

        for index in samples.indices {
            let sample = samples[index]
            let tangent = tangent(for: samples, index: index)
            let normal = SIMD2<Float>(-tangent.y, tangent.x)

            var halfWidth = targetHalfWidth(sample, configuration: configuration)
            let travel = index == 0 ? 0 : max(0, sample.arcLength - samples[index - 1].arcLength)
            halfWidth = rateLimitWidth(
                requested: halfWidth,
                previous: previousHalfWidth,
                travel: travel,
                style: configuration.style
            )

            // Tip sharpness is an endpoint characteristic, not a global width
            // modifier. Ballpoint stays fully round and constant; expressive pens
            // get a short, bounded entry/exit taper that never turns into a needle.
            if configuration.style != .ball {
                let sharpness = NoviInkGeometry.clamp(configuration.tipSharpness, 0, 1)
                if sharpness > 0.001 {
                    let distanceFromEnd = max(0, totalArc - sample.arcLength)
                    let endpointDistance = min(sample.arcLength, distanceFromEnd)
                    let taperSpan = max(0.9, configuration.baseWidth * 2.2)
                    let interior = NoviInkGeometry.smoothstep(0, taperSpan, endpointDistance)
                    halfWidth *= 1.0 - sharpness * 0.34 * (1.0 - interior)
                }
            }

            if proofMode {
                halfWidth *= 0.62 + 0.38 * sin(sample.arcLength * 0.48)
            }
            previousHalfWidth = halfWidth

            let flatness = proofMode ? 0.96 : NoviInkGeometry.clamp(configuration.tipFlatness, 0, 1)
            let aspect = nibAspect(style: configuration.style, flatness: flatness, proofMode: proofMode)
            let angle: Float
            if proofMode {
                angle = 35.0 * Float.pi / 180.0
            } else if configuration.reactsToRotation {
                angle = sample.roll ?? sample.azimuth
            } else {
                angle = 0
            }

            let nib = nibSupport(normal: normal, halfWidth: halfWidth, aspect: aspect, angle: angle)
            let normalizedArc = sample.arcLength / totalArc
            output.append(
                NoviBrushKnot(
                    position: sample.position,
                    tangent: tangent,
                    normal: normal,
                    halfWidth: halfWidth,
                    nibMajorRadius: nib.major,
                    nibMinorRadius: nib.minor,
                    nibAngle: angle,
                    leftEdge: sample.position + nib.support,
                    rightEdge: sample.position - nib.support,
                    opacity: 1,
                    arcLength: normalizedArc
                )
            )
        }
        return output
    }

    private static func targetHalfWidth(
        _ sample: NoviModelledSample,
        configuration: NoviPenConfiguration
    ) -> Float {
        let base = max(0.08, configuration.baseWidth * 0.5)
        let sensitivity = NoviInkGeometry.clamp(configuration.pressureSensitivity, 0, 1)
        guard sensitivity > 0.001, configuration.style != .ball else { return base }

        let pressure = NoviInkGeometry.clamp(sample.pressure, 0, 1)
        let shaped = Foundation.pow(pressure, Float(configuration.style == .brush ? 0.62 : 0.78))
        let expressiveFactor: Float
        switch configuration.style {
        case .ball:
            expressiveFactor = 1
        case .fountain:
            expressiveFactor = 0.72 + 0.58 * shaped
        case .brush:
            expressiveFactor = 0.46 + 1.14 * shaped
        }
        let factor = 1 + sensitivity * (expressiveFactor - 1)

        // Very fast lettering can narrow slightly, but never enough to make normal
        // handwriting look like a calligraphy brush by accident.
        let speedResponse = NoviInkGeometry.smoothstep(850, 2_800, sample.speed)
        let speedNarrowing: Float = configuration.style == .brush ? 0.08 : 0.035
        return max(base * 0.42, base * factor * (1 - speedNarrowing * speedResponse))
    }

    private static func rateLimitWidth(
        requested: Float,
        previous: Float,
        travel: Float,
        style: NoviPenStyle
    ) -> Float {
        guard travel > 0 else { return requested }
        let rise: Float
        let fall: Float
        switch style {
        case .ball:
            return requested
        case .fountain:
            rise = 0.46
            fall = 0.58
        case .brush:
            rise = 0.82
            fall = 0.96
        }
        let maximumRise = max(0.018, travel * rise)
        let maximumFall = max(0.018, travel * fall)
        let delta = NoviInkGeometry.clamp(requested - previous, -maximumFall, maximumRise)
        return previous + delta
    }

    private static func tangent(for samples: [NoviModelledSample], index: Int) -> SIMD2<Float> {
        guard samples.count > 1 else { return SIMD2<Float>(1, 0) }
        let previousIndex = max(0, index - 1)
        let nextIndex = min(samples.count - 1, index + 1)
        let centered = samples[nextIndex].position - samples[previousIndex].position
        if NoviInkGeometry.length(centered) > NoviInkGeometry.epsilon {
            return NoviInkGeometry.normalized(centered)
        }
        if index > 0 {
            let fallback = samples[index].position - samples[index - 1].position
            if NoviInkGeometry.length(fallback) > NoviInkGeometry.epsilon {
                return NoviInkGeometry.normalized(fallback)
            }
        }
        return SIMD2<Float>(1, 0)
    }

    private static func nibAspect(style: NoviPenStyle, flatness: Float, proofMode: Bool) -> Float {
        if proofMode { return 4.0 }
        switch style {
        case .ball: return 1.0
        case .fountain: return 1.0 + 0.82 * flatness
        case .brush: return 1.0 + 1.18 * flatness
        }
    }

    private static func nibSupport(
        normal: SIMD2<Float>,
        halfWidth: Float,
        aspect: Float,
        angle: Float
    ) -> (support: SIMD2<Float>, major: Float, minor: Float) {
        let cosine = cos(angle)
        let sine = sin(angle)
        let majorAxis = SIMD2<Float>(cosine, sine)
        let minorAxis = SIMD2<Float>(-sine, cosine)
        let majorRadius = halfWidth * max(1, aspect)
        let minorRadius = halfWidth
        let projectionMajor = simd_dot(normal, majorAxis)
        let projectionMinor = simd_dot(normal, minorAxis)
        let denominator = max(
            0.001,
            sqrt(
                majorRadius * majorRadius * projectionMajor * projectionMajor
                    + minorRadius * minorRadius * projectionMinor * projectionMinor
            )
        )
        let majorScale = majorRadius * majorRadius * projectionMajor / denominator
        let minorScale = minorRadius * minorRadius * projectionMinor / denominator
        return (majorAxis * majorScale + minorAxis * minorScale, majorRadius, minorRadius)
    }
}

// MARK: - Geometry

enum NoviStrokeTessellator {
    static func mesh(
        _ knots: [NoviBrushKnot],
        capStart: Bool = true,
        capEnd: Bool = true
    ) -> NoviStrokeMesh? {
        guard knots.count >= 2 else { return nil }
        var vertices: [NoviInkVertexRecord] = []
        vertices.reserveCapacity((knots.count - 1) * 6 + 96)

        for index in 0..<(knots.count - 1) {
            let a = knots[index]
            let b = knots[index + 1]
            vertices.append(record(a.leftEdge, edge: -1, opacity: a.opacity))
            vertices.append(record(a.rightEdge, edge: 1, opacity: a.opacity))
            vertices.append(record(b.leftEdge, edge: -1, opacity: b.opacity))
            vertices.append(record(a.rightEdge, edge: 1, opacity: a.opacity))
            vertices.append(record(b.rightEdge, edge: 1, opacity: b.opacity))
            vertices.append(record(b.leftEdge, edge: -1, opacity: b.opacity))
        }

        if capStart { appendEllipseStamp(for: knots[0], segments: 14, to: &vertices) }
        if capEnd { appendEllipseStamp(for: knots[knots.count - 1], segments: 14, to: &vertices) }
        return makeMesh(vertices)
    }

    static func dotMesh(
        center: SIMD2<Float>,
        majorRadius: Float,
        minorRadius: Float,
        angle: Float,
        opacity: Float = 1
    ) -> NoviStrokeMesh? {
        let knot = NoviBrushKnot(
            position: center,
            tangent: SIMD2<Float>(1, 0),
            normal: SIMD2<Float>(0, 1),
            halfWidth: minorRadius,
            nibMajorRadius: majorRadius,
            nibMinorRadius: minorRadius,
            nibAngle: angle,
            leftEdge: center + SIMD2<Float>(0, minorRadius),
            rightEdge: center - SIMD2<Float>(0, minorRadius),
            opacity: opacity,
            arcLength: 0
        )
        var vertices: [NoviInkVertexRecord] = []
        vertices.reserveCapacity(54)
        appendEllipseStamp(for: knot, segments: 18, to: &vertices)
        return makeMesh(vertices)
    }

    private static func appendEllipseStamp(
        for knot: NoviBrushKnot,
        segments: Int,
        to vertices: inout [NoviInkVertexRecord]
    ) {
        let count = max(10, segments)
        let cosine = cos(knot.nibAngle)
        let sine = sin(knot.nibAngle)
        let majorAxis = SIMD2<Float>(cosine, sine)
        let minorAxis = SIMD2<Float>(-sine, cosine)
        let center = record(knot.position, edge: 0, opacity: knot.opacity)

        for index in 0..<count {
            let theta0 = Float(index) / Float(count) * Float.pi * 2
            let theta1 = Float(index + 1) / Float(count) * Float.pi * 2
            let p0 = knot.position
                + majorAxis * (cos(theta0) * knot.nibMajorRadius)
                + minorAxis * (sin(theta0) * knot.nibMinorRadius)
            let p1 = knot.position
                + majorAxis * (cos(theta1) * knot.nibMajorRadius)
                + minorAxis * (sin(theta1) * knot.nibMinorRadius)
            vertices.append(center)
            vertices.append(record(p0, edge: 1, opacity: knot.opacity))
            vertices.append(record(p1, edge: 1, opacity: knot.opacity))
        }
    }

    private static func record(_ point: SIMD2<Float>, edge: Float, opacity: Float) -> NoviInkVertexRecord {
        NoviInkVertexRecord(x: point.x, y: point.y, edge: edge, opacity: opacity)
    }

    private static func makeMesh(_ vertices: [NoviInkVertexRecord]) -> NoviStrokeMesh? {
        guard !vertices.isEmpty else { return nil }
        var minX = Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude
        for vertex in vertices {
            minX = min(minX, vertex.x)
            minY = min(minY, vertex.y)
            maxX = max(maxX, vertex.x)
            maxY = max(maxY, vertex.y)
        }
        return NoviStrokeMesh(
            vertices: vertices,
            bounds: NoviInkRect(
                x: minX,
                y: minY,
                width: max(0, maxX - minX),
                height: max(0, maxY - minY)
            )
        )
    }
}
