import Foundation
import CoreGraphics
@preconcurrency import UIKit

// MARK: - Stage 3 / Points 61–76
//
// Visuals keep a semantic/vector source in addition to their cached bitmap preview.
// This lets Novi export crisp diagrams where the representation is naturally vector,
// provide semantic accessibility, and keep Smart Visual intelligence hidden until
// the student explicitly selects the visual.

struct NoviVisualVectorNodeLayout: Codable, Equatable {
    var label: String
    var detail: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct NoviVisualVectorEdgeLayout: Codable, Equatable {
    var fromIndex: Int
    var toIndex: Int
    var label: String
}

struct NoviVisualVectorPayload: Codable, Equatable {
    var canvasWidth: Double
    var canvasHeight: Double
    var title: String
    var representation: NoviVisualRepresentation
    var nodes: [NoviVisualVectorNodeLayout]
    var edges: [NoviVisualVectorEdgeLayout]
    var supportsFullVectorExport: Bool
}

enum NoviVisualVectorBuilder {
    static func make(
        topic: String,
        representation: NoviVisualRepresentation,
        nodes: [NoviVisualSemanticNode],
        relations: [NoviVisualRelation]
    ) -> NoviVisualVectorPayload? {
        guard !nodes.isEmpty else { return nil }

        let canvasWidth = 1000.0
        let canvasHeight = 720.0
        let limited = Array(nodes.prefix(12))
        let layouts: [NoviVisualVectorNodeLayout]

        switch representation {
        case .process, .sequence, .timeline, .chemicalReaction:
            layouts = horizontal(nodes: limited, canvasWidth: canvasWidth, canvasHeight: canvasHeight)
        case .hierarchy:
            layouts = hierarchy(nodes: limited, canvasWidth: canvasWidth, canvasHeight: canvasHeight)
        case .network, .architecture:
            layouts = layered(nodes: limited, canvasWidth: canvasWidth, canvasHeight: canvasHeight)
        case .graph:
            layouts = graph(nodes: limited, canvasWidth: canvasWidth, canvasHeight: canvasHeight)
        default:
            layouts = radial(nodes: limited, canvasWidth: canvasWidth, canvasHeight: canvasHeight)
        }

        let labelToIndex = Dictionary(uniqueKeysWithValues: layouts.enumerated().map { ($0.element.label.lowercased(), $0.offset) })
        var edgeLayouts: [NoviVisualVectorEdgeLayout] = relations.compactMap { relation in
            guard let from = labelToIndex[relation.fromLabel.lowercased()],
                  let to = labelToIndex[relation.toLabel.lowercased()],
                  from != to else { return nil }
            return NoviVisualVectorEdgeLayout(fromIndex: from, toIndex: to, label: relation.relation)
        }

        if edgeLayouts.isEmpty {
            switch representation {
            case .process, .sequence, .timeline, .chemicalReaction, .architecture:
                for index in 0..<max(0, layouts.count - 1) {
                    edgeLayouts.append(.init(fromIndex: index, toIndex: index + 1, label: ""))
                }
            case .hierarchy:
                for index in 1..<layouts.count {
                    edgeLayouts.append(.init(fromIndex: 0, toIndex: index, label: ""))
                }
            case .network:
                for index in 0..<max(0, layouts.count - 1) {
                    edgeLayouts.append(.init(fromIndex: index, toIndex: index + 1, label: ""))
                }
            default:
                break
            }
        }

        let physicalRepresentations: [NoviVisualRepresentation] = [
            .labelledStructure, .crossSection, .molecularStructure, .map
        ]

        return NoviVisualVectorPayload(
            canvasWidth: canvasWidth,
            canvasHeight: canvasHeight,
            title: topic,
            representation: representation,
            nodes: layouts,
            edges: edgeLayouts,
            supportsFullVectorExport: !physicalRepresentations.contains(representation)
        )
    }

    private static func horizontal(nodes: [NoviVisualSemanticNode], canvasWidth: Double, canvasHeight: Double) -> [NoviVisualVectorNodeLayout] {
        let count = max(1, nodes.count)
        let width = min(190.0, max(110.0, (canvasWidth - 100.0) / Double(count) - 20.0))
        return nodes.enumerated().map { index, node in
            let x = 50.0 + (Double(index) + 0.5) * ((canvasWidth - 100.0) / Double(count)) - width / 2
            return .init(label: node.label, detail: node.detail, x: x, y: canvasHeight * 0.38, width: width, height: 150)
        }
    }

    private static func hierarchy(nodes: [NoviVisualSemanticNode], canvasWidth: Double, canvasHeight: Double) -> [NoviVisualVectorNodeLayout] {
        guard let first = nodes.first else { return [] }
        var result: [NoviVisualVectorNodeLayout] = [
            .init(label: first.label, detail: first.detail, x: canvasWidth / 2 - 105, y: 105, width: 210, height: 130)
        ]
        let children = Array(nodes.dropFirst())
        let count = max(1, children.count)
        for (index, node) in children.enumerated() {
            let columnWidth = (canvasWidth - 90) / Double(count)
            result.append(.init(
                label: node.label,
                detail: node.detail,
                x: 45 + Double(index) * columnWidth + columnWidth / 2 - min(165, columnWidth * 0.42),
                y: canvasHeight * 0.57,
                width: min(330, columnWidth * 0.84),
                height: 135
            ))
        }
        return result
    }

    private static func layered(nodes: [NoviVisualSemanticNode], canvasWidth: Double, canvasHeight: Double) -> [NoviVisualVectorNodeLayout] {
        let count = max(1, nodes.count)
        let columns = min(4, count)
        return nodes.enumerated().map { index, node in
            let column = index % columns
            let row = index / columns
            let xStep = (canvasWidth - 120) / Double(max(1, columns))
            let x = 60 + Double(column) * xStep + xStep / 2 - min(120, xStep * 0.40)
            let y = 150 + Double(row) * 205
            return .init(label: node.label, detail: node.detail, x: x, y: y, width: min(240, xStep * 0.80), height: 135)
        }
    }

    private static func radial(nodes: [NoviVisualSemanticNode], canvasWidth: Double, canvasHeight: Double) -> [NoviVisualVectorNodeLayout] {
        let centerX = canvasWidth / 2
        let centerY = canvasHeight / 2 + 18
        let radiusX = canvasWidth * 0.35
        let radiusY = canvasHeight * 0.31
        let count = max(1, nodes.count)
        return nodes.enumerated().map { index, node in
            let angle = Double(index) / Double(count) * Double.pi * 2 - Double.pi / 2
            let width = 185.0
            let height = 125.0
            return .init(
                label: node.label,
                detail: node.detail,
                x: centerX + cos(angle) * radiusX - width / 2,
                y: centerY + sin(angle) * radiusY - height / 2,
                width: width,
                height: height
            )
        }
    }

    private static func graph(nodes: [NoviVisualSemanticNode], canvasWidth: Double, canvasHeight: Double) -> [NoviVisualVectorNodeLayout] {
        let count = max(1, nodes.count)
        return nodes.enumerated().map { index, node in
            let fraction = count == 1 ? 0.5 : Double(index) / Double(count - 1)
            let x = 115 + fraction * (canvasWidth - 250)
            let importance = min(1, max(0, node.importance))
            let y = 470 - importance * 250
            return .init(label: node.label, detail: node.detail, x: x - 70, y: y - 45, width: 140, height: 90)
        }
    }
}

// MARK: - Semantic accessibility

enum NoviSmartVisualAccessibility {
    static func summary(
        topic: String,
        representation: NoviVisualRepresentation,
        nodes: [NoviVisualSemanticNode],
        source: NoviVisualSourceMetadata
    ) -> String {
        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = nodes.count
        let representationName = representation.rawValue.replacingOccurrences(of: "_", with: " ")
        let origin = source.provenance == .internet ? "web visual" : "generated visual"
        let components = nodes.prefix(6).map(\.label).joined(separator: ", ")
        if components.isEmpty {
            return "\(cleanTopic), \(representationName), \(origin)."
        }
        return "\(cleanTopic), \(representationName), \(origin), \(count) labelled component\(count == 1 ? "" : "s"): \(components)."
    }
}

// MARK: - Editable Novi native export

struct NoviNativeDocumentEnvelope: Codable {
    var schemaVersion: Int
    var exportedAt: Date
    var title: String
    var notebooks: [NoviNotebook]
}

enum NoviNativeDocumentExporter {
    static func export(notebook: NoviNotebook) throws -> URL {
        try export(fileName: notebook.name, notebooks: [notebook])
    }

    static func export(fileName: String, notebooks: [NoviNotebook]) throws -> URL {
        let envelope = NoviNativeDocumentEnvelope(
            schemaVersion: 3,
            exportedAt: Date(),
            title: fileName,
            notebooks: notebooks
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(envelope)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NoviNativeExport-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = fileName.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        let url = folder.appendingPathComponent((safe.isEmpty ? "Novi Document" : safe) + ".novi")
        try data.write(to: url, options: .atomic)
        return url
    }
}

// MARK: - Vector PDF rendering

enum NoviPDFVectorVisualRenderer {
    /// Draws a Smart Visual as actual PDF paths/text when the representation can be
    /// faithfully expressed with Novi's semantic vector source. Returns false for
    /// physical illustrations where the cached artwork remains the correct export.
    static func draw(metadata: NoviSmartVisualMetadata, in rect: CGRect, context: CGContext) -> Bool {
        guard let payload = metadata.vectorPayload,
              payload.supportsFullVectorExport,
              !payload.nodes.isEmpty else { return false }

        context.saveGState()
        defer { context.restoreGState() }

        context.setFillColor(UIColor.white.cgColor)
        context.fill(rect)

        let sx = rect.width / CGFloat(max(1, payload.canvasWidth))
        let sy = rect.height / CGFloat(max(1, payload.canvasHeight))
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: sx, y: sy)

        let titleRect = CGRect(x: 60, y: 28, width: payload.canvasWidth - 120, height: 60)
        NSString(string: payload.title).draw(
            in: titleRect,
            withAttributes: [
                .font: UIFont.systemFont(ofSize: 30, weight: .bold),
                .foregroundColor: UIColor.label
            ]
        )

        context.setStrokeColor(UIColor.systemBlue.withAlphaComponent(0.45).cgColor)
        context.setLineWidth(2.2)
        for edge in payload.edges {
            guard payload.nodes.indices.contains(edge.fromIndex), payload.nodes.indices.contains(edge.toIndex) else { continue }
            let from = payload.nodes[edge.fromIndex]
            let to = payload.nodes[edge.toIndex]
            let start = CGPoint(x: from.x + from.width / 2, y: from.y + from.height / 2)
            let end = CGPoint(x: to.x + to.width / 2, y: to.y + to.height / 2)
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
        }

        for node in payload.nodes {
            let nodeRect = CGRect(x: node.x, y: node.y, width: node.width, height: node.height)
            let path = UIBezierPath(roundedRect: nodeRect, cornerRadius: 18)
            UIColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 1).setFill()
            path.fill()
            UIColor.systemBlue.withAlphaComponent(0.35).setStroke()
            path.lineWidth = 1.6
            path.stroke()

            NSString(string: node.label).draw(
                in: nodeRect.insetBy(dx: 14, dy: 12),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 19, weight: .bold),
                    .foregroundColor: UIColor.label
                ]
            )
            if !node.detail.isEmpty {
                let detailRect = CGRect(x: nodeRect.minX + 14, y: nodeRect.minY + 44, width: nodeRect.width - 28, height: nodeRect.height - 54)
                NSString(string: node.detail).draw(
                    in: detailRect,
                    withAttributes: [
                        .font: UIFont.systemFont(ofSize: 13),
                        .foregroundColor: UIColor.darkGray
                    ]
                )
            }
        }
        return true
    }
}

// MARK: - Final acceptance standards

enum NoviVisualAcceptanceSuite {
    /// Final Generate Visual gate. It protects Topic Lock and catches the exact
    /// regressions that motivated Visual 2.0 before the visual is offered to insert.
    static func generatedIssues(spec: NoviGeneratedVisualSpec, topic: String) -> [String] {
        var issues: [String] = []
        let clean = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if spec.lockedTopic.caseInsensitiveCompare(clean) != .orderedSame {
            issues.append("topic lock changed")
        }
        let expectedDomain = NoviVisualHeuristics.domain(for: clean)
        let expectedRepresentation = NoviVisualHeuristics.representation(for: clean, domain: expectedDomain)
        if spec.domain != expectedDomain { issues.append("wrong subject domain") }
        if spec.representation != expectedRepresentation { issues.append("wrong visual representation") }
        if spec.items.count < 3 { issues.append("not enough educational content") }
        if spec.items.count > 12 { issues.append("first-level labels are too dense") }

        if let benchmark = NoviVisualBenchmarkCatalog.core.first(where: { $0.topic.caseInsensitiveCompare(clean) == .orderedSame }) {
            let haystack = ([spec.title, spec.subtitle, spec.center] + spec.items.flatMap { [$0.label, $0.detail] })
                .joined(separator: " ")
                .lowercased()
            for term in benchmark.requiredTerms where !haystack.contains(term.lowercased()) {
                issues.append("missing required concept: \(term)")
            }
            for forbidden in benchmark.forbiddenTopicNarrowing where spec.title.lowercased() == forbidden.lowercased() {
                issues.append("topic was narrowed to \(forbidden)")
            }
        }
        return issues
    }

    /// Final Search Internet gate. It preserves a strict first pass, then relaxes
    /// only enough to supply at least five distinct choices when valid provider
    /// candidates exist for the locked topic.
    static func refineSearchResults(
        _ results: [NoviInternetVisual],
        topic: String,
        limit: Int = 6,
        minimum: Int = 5
    ) -> [NoviInternetVisual] {
        let topicTokens = NoviVisualHeuristics.topicTokens(topic)
        var output: [NoviInternetVisual] = []
        var providerCounts: [String: Int] = [:]
        var titleSignatures = Set<String>()
        var imageURLs = Set<String>()

        func signature(for result: NoviInternetVisual) -> String {
            result.title.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count > 2 }
                .prefix(7)
                .joined(separator: "-")
        }

        func appendIfDistinct(_ result: NoviInternetVisual, requireDistinctTitle: Bool = true) -> Bool {
            let titleSignature = signature(for: result)
            let imageKey = result.imageURL.absoluteString.lowercased()
            guard !imageURLs.contains(imageKey),
                  (providerCounts[result.provider] ?? 0) < 8 else { return false }
            if requireDistinctTitle, titleSignatures.contains(titleSignature) { return false }

            imageURLs.insert(imageKey)
            titleSignatures.insert(titleSignature)
            output.append(result)
            providerCounts[result.provider, default: 0] += 1
            return true
        }

        for result in results.sorted(by: { $0.relevanceScore > $1.relevanceScore }) {
            guard result.relevanceScore >= 0.26 else { continue }
            let titleTokens = NoviVisualHeuristics.topicTokens(result.title)
            let overlap = topicTokens.isEmpty ? 1 : topicTokens.intersection(titleTokens).count
            guard overlap > 0 || NoviVisualHeuristics.lexicalRelevance(title: result.title, topic: topic) >= 0.35 else { continue }
            _ = appendIfDistinct(result)
            if output.count == limit { break }
        }

        let targetMinimum = min(max(0, minimum), limit)
        if output.count < targetMinimum {
            // Tier two remains explicitly topic-aware but accepts useful results
            // whose page title is less descriptive than the image itself.
            for result in results.sorted(by: { $0.relevanceScore > $1.relevanceScore }) {
                guard result.relevanceScore >= 0.16 else { continue }
                let titleTokens = NoviVisualHeuristics.topicTokens(result.title)
                let overlap = topicTokens.isEmpty ? 1 : topicTokens.intersection(titleTokens).count
                guard overlap > 0 || NoviVisualHeuristics.lexicalRelevance(title: result.title, topic: topic) >= 0.16 else { continue }
                _ = appendIfDistinct(result)
                if output.count >= targetMinimum { break }
            }
        }

        if output.count < targetMinimum {
            // All candidates in this final tier came from the locked topic's own
            // targeted queries. Keep a low quality floor, but do not show a single
            // card merely because a provider supplied generic page titles.
            for result in results.sorted(by: { $0.relevanceScore > $1.relevanceScore }) where result.relevanceScore >= 0.10 {
                _ = appendIfDistinct(result, requireDistinctTitle: false)
                if output.count >= targetMinimum { break }
            }
        }
        return output
    }
}

// MARK: - Discreet provenance presentation

enum NoviVisualSourcePresentation {
    static func shortLabel(_ metadata: NoviSmartVisualMetadata) -> String? {
        guard metadata.source.provenance == .internet else { return nil }
        if let provider = metadata.source.provider, !provider.isEmpty { return provider }
        guard let raw = metadata.source.sourcePageURL, let host = URL(string: raw)?.host else { return "Source" }
        return host.replacingOccurrences(of: "www.", with: "")
    }

    static func sourceURL(_ metadata: NoviSmartVisualMetadata) -> URL? {
        guard metadata.source.provenance == .internet,
              let raw = metadata.source.sourcePageURL else { return nil }
        return URL(string: raw)
    }
}
