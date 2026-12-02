import Foundation

enum NoviInkPersistence {
    static func decode(_ data: Data) -> NoviInkDocument {
        (try? JSONDecoder().decode(NoviInkDocument.self, from: data)) ?? NoviInkDocument()
    }

    static func encode(_ document: NoviInkDocument) -> Data {
        (try? JSONEncoder().encode(document)) ?? Data()
    }
}

enum NoviStrokeFinalizer {
    /// Finalization deliberately uses the same causal model as live ink. The only
    /// Pencil-up cleanup is a tiny bounded local correction on non-corner samples,
    /// so the line never jumps into a different handwriting style after lift.
    static func finalize(
        _ raw: [NoviRawInkSample],
        configuration: NoviPenConfiguration,
        proofMode: Bool = false
    ) -> NoviStroke? {
        let actual = raw.filter { $0.kind != .predicted }
        guard let first = actual.first else { return nil }
        if actual.count == 1 { return dot(first, configuration: configuration) }

        let modelled = NoviStylusFilter.model(actual, configuration: configuration)
        var reduced = NoviModelledSampleReducer.reduce(modelled, baseWidth: configuration.baseWidth)
        if reduced.count < 2 { return dot(first, configuration: configuration) }

        if configuration.refinement > 0.001, reduced.count > 4 {
            reduced = boundedRefinement(reduced, configuration: configuration)
        }
        recalculateArcLength(&reduced)

        let knots = NoviBrushModel.knots(reduced, configuration: configuration, proofMode: proofMode)
        guard let mesh = NoviStrokeTessellator.mesh(knots) else {
            return dot(first, configuration: configuration)
        }

        return NoviStroke(
            id: UUID(),
            configuration: configuration,
            actualSamples: actual,
            finalMesh: mesh,
            bounds: mesh.bounds,
            isFinalized: true
        )
    }

    private static func boundedRefinement(
        _ input: [NoviModelledSample],
        configuration: NoviPenConfiguration
    ) -> [NoviModelledSample] {
        var output = input
        let strength = NoviInkGeometry.clamp(configuration.refinement, 0, 1)
        let displacementLimit = max(0.018, configuration.baseWidth * 0.10 * strength)

        for index in 1..<(input.count - 1) {
            let sample = input[index]
            guard sample.cornerConfidence < 0.20 else { continue }

            let previous = input[index - 1].position
            let current = sample.position
            let next = input[index + 1].position
            let midpoint = (previous + next) * 0.5
            let requested = (midpoint - current) * (0.16 * strength)
            let magnitude = NoviInkGeometry.length(requested)
            guard magnitude > NoviInkGeometry.epsilon else { continue }

            let allowed = min(displacementLimit * (1 - sample.cornerConfidence), magnitude)
            output[index].position = current + requested / magnitude * allowed
        }
        return output
    }

    private static func recalculateArcLength(_ samples: inout [NoviModelledSample]) {
        guard !samples.isEmpty else { return }
        samples[0].arcLength = 0
        var arc: Float = 0
        if samples.count > 1 {
            for index in 1..<samples.count {
                arc += NoviInkGeometry.length(samples[index].position - samples[index - 1].position)
                samples[index].arcLength = arc
            }
        }
    }

    private static func dot(
        _ sample: NoviRawInkSample,
        configuration: NoviPenConfiguration
    ) -> NoviStroke {
        let baseRadius = max(0.12, configuration.baseWidth * 0.5)
        let pressure = NoviInkGeometry.clamp(sample.pressure, 0, 1)
        let sensitivity = NoviInkGeometry.clamp(configuration.pressureSensitivity, 0, 1)
        let pressureFactor: Float
        switch configuration.style {
        case .ball:
            pressureFactor = 1
        case .fountain:
            pressureFactor = 1 + sensitivity * ((0.72 + 0.58 * Foundation.pow(pressure, Float(0.78))) - 1)
        case .brush:
            pressureFactor = 1 + sensitivity * ((0.46 + 1.14 * Foundation.pow(pressure, Float(0.62))) - 1)
        }
        let minor = max(0.10, baseRadius * pressureFactor)
        let flatness = NoviInkGeometry.clamp(configuration.tipFlatness, 0, 1)
        let aspect: Float
        switch configuration.style {
        case .ball: aspect = 1
        case .fountain: aspect = 1 + 0.82 * flatness
        case .brush: aspect = 1 + 1.18 * flatness
        }
        let angle = configuration.reactsToRotation ? (sample.roll ?? sample.azimuth) : 0
        let mesh = NoviStrokeTessellator.dotMesh(
            center: sample.position,
            majorRadius: minor * aspect,
            minorRadius: minor,
            angle: angle
        ) ?? NoviStrokeMesh(
            vertices: [],
            bounds: NoviInkRect(x: sample.position.x, y: sample.position.y, width: 0, height: 0)
        )

        return NoviStroke(
            id: UUID(),
            configuration: configuration,
            actualSamples: [sample],
            finalMesh: mesh,
            bounds: mesh.bounds,
            isFinalized: true
        )
    }
}
