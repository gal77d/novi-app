import Foundation
import CoreGraphics
import UIKit

// MARK: - Novi Visual 2.0 Core
//
// This file deliberately contains no SwiftUI view code. It is the semantic layer
// shared by Generate Visual, Internet Visual Search, and Smart Visual canvas objects.
// Keeping this logic outside large SwiftUI bodies avoids the type-checking regressions
// Novi hit in earlier builds and makes every later renderer/provider replaceable.

enum NoviVisualDomain: String, Codable, CaseIterable, Equatable {
    case biology
    case chemistry
    case physics
    case mathematics
    case statistics
    case computerScience = "computer_science"
    case machineLearning = "machine_learning"
    case economics
    case history
    case geography
    case engineering
    case anatomy
    case general
}

enum NoviVisualRepresentation: String, Codable, CaseIterable, Equatable {
    case labelledStructure = "labelled_structure"
    case crossSection = "cross_section"
    case process
    case sequence
    case cycle
    case architecture
    case network
    case hierarchy
    case conceptMap = "concept_map"
    case causalDiagram = "causal_diagram"
    case comparison
    case graph
    case timeline
    case molecularStructure = "molecular_structure"
    case chemicalReaction = "chemical_reaction"
    case forceDiagram = "force_diagram"
    case circuit
    case map
}

enum NoviVisualDetailLevel: String, Codable, CaseIterable, Equatable {
    case simplified
    case standard
    case detailed
}

enum NoviVisualObjectKind: String, Codable, Equatable {
    case ordinaryImage = "ordinary_image"
    case smartVisual = "smart_visual"
    case text = "text"
}

enum NoviVisualProvenanceKind: String, Codable, Equatable {
    case generated
    case internet
}

enum NoviVisualTopicNormalizer {
    // These are deliberately conservative academic corrections. They exist to stop
    // obvious typing/OCR/ASR mistakes from being printed into a study visual.
    private static let phraseCorrections: [String: String] = [
        "madine learning": "machine learning",
        "machien learning": "machine learning",
        "machine lerning": "machine learning",
        "machin learning": "machine learning",
        "neurel network": "neural network",
        "neural netwrok": "neural network",
        "mitocondria": "mitochondria",
        "mitochondiron": "mitochondrion",
        "newtons laws": "Newton's laws",
        "newton laws": "Newton's laws"
    ]

    private static let academicVocabulary: Set<String> = [
        "machine", "learning", "neural", "network", "algorithm", "algorithms", "calculus",
        "physics", "chemistry", "biology", "mitochondria", "mitochondrion", "cytoplasm",
        "ribosome", "ribosomes", "nucleus", "membrane", "chromosome", "chromosomes",
        "gradient", "regression", "classification", "transformer", "attention", "statistics",
        "probability", "derivative", "integral", "kinematics", "gravitation", "electromagnetism"
    ]

    /// Normalizes longer OCR/handwriting evidence before concept matching. This is
    /// intentionally conservative: it repairs known academic phrases and small
    /// dictionary-supported misspellings but never invents a topic.
    static func normalizeEvidenceText(_ raw: String) -> String {
        let collapsed = raw
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return collapsed }

        var repaired = collapsed
        for (wrong, correct) in phraseCorrections.sorted(by: { $0.key.count > $1.key.count }) {
            while let range = repaired.range(of: wrong, options: [.caseInsensitive]) {
                repaired.replaceSubrange(range, with: correct)
            }
        }

        // Run the same guarded vocabulary correction in short windows so a single
        // malformed handwritten word cannot poison the topic extractor.
        return repaired.split(separator: " ", omittingEmptySubsequences: false)
            .map { normalize(String($0)) }
            .joined(separator: " ")
    }

    static func normalize(_ rawTopic: String) -> String {
        var clean = rawTopic
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return clean }

        let lower = clean.lowercased()
        if let exact = phraseCorrections[lower] { return exact }

        // Apply phrase fixes inside longer requests, e.g. "diagram of madine learning".
        for (wrong, correct) in phraseCorrections.sorted(by: { $0.key.count > $1.key.count }) {
            if let range = clean.range(of: wrong, options: [.caseInsensitive]) {
                clean.replaceSubrange(range, with: correct)
            }
        }

        // UITextChecker is a useful second safety net, but only accept a guess when it
        // lands on known academic vocabulary and is a very small edit. This avoids
        // "correcting" legitimate names or specialised terminology.
        let checker = UITextChecker()
        let language = "en_US"
        let pieces = clean.split(separator: " ", omittingEmptySubsequences: false)
        let corrected = pieces.map { piece -> String in
            let token = String(piece)
            let leading = token.prefix { !$0.isLetter }
            let trailing = token.reversed().prefix { !$0.isLetter }.reversed()
            let coreStart = token.index(token.startIndex, offsetBy: leading.count)
            let coreEnd = token.index(token.endIndex, offsetBy: -trailing.count)
            guard coreStart <= coreEnd else { return token }
            let core = String(token[coreStart..<coreEnd])
            guard core.count >= 5 else { return token }
            let lowered = core.lowercased()
            if academicVocabulary.contains(lowered) { return token }

            let ns = lowered as NSString
            let range = NSRange(location: 0, length: ns.length)
            guard checker.rangeOfMisspelledWord(
                in: lowered, range: range, startingAt: 0, wrap: false, language: language
            ).location != NSNotFound,
            let guess = checker.guesses(forWordRange: range, in: lowered, language: language)?.first,
            academicVocabulary.contains(guess.lowercased()),
            editDistance(lowered, guess.lowercased()) <= 2 else { return token }

            let replacement: String
            if core.first?.isUppercase == true {
                replacement = guess.prefix(1).uppercased() + guess.dropFirst()
            } else {
                replacement = guess
            }
            return String(leading) + replacement + String(trailing)
        }.joined(separator: " ")

        return corrected
    }

    private static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs), b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, cb) in b.enumerated() {
                current[j + 1] = min(
                    current[j] + 1,
                    previous[j + 1] + 1,
                    previous[j] + (ca == cb ? 0 : 1)
                )
            }
            previous = current
        }
        return previous[b.count]
    }
}

struct NoviVisualTopicLock: Codable, Equatable {
    var requestedTopic: String
    var canonicalTopic: String
    var scope: String
    var isLocked: Bool

    static func make(_ rawTopic: String) -> NoviVisualTopicLock {
        let clean = rawTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = NoviVisualTopicNormalizer.normalize(clean)
        let lower = canonical.lowercased()
        let wholeHints = ["whole", "complete", "entire", "overview", "all components", "full structure"]
        let scope = wholeHints.contains(where: { lower.contains($0) }) ? "whole_structure" : "requested_scope"
        return NoviVisualTopicLock(
            requestedTopic: clean,
            canonicalTopic: canonical,
            scope: scope,
            isLocked: true
        )
    }
}

struct NoviVisualSemanticNode: Identifiable, Codable, Equatable {
    var id = UUID()
    var label: String
    var detail: String
    var importance: Double
}

struct NoviVisualRelation: Identifiable, Codable, Equatable {
    var id = UUID()
    var fromLabel: String
    var toLabel: String
    var relation: String
}

struct NoviVisualSourceMetadata: Codable, Equatable {
    var provenance: NoviVisualProvenanceKind
    var provider: String?
    var sourcePageURL: String?
    var originalImageURL: String?
    var creator: String?
    var license: String?
    var retrievedAt: Date?
}

struct NoviSmartVisualMetadata: Codable, Equatable {
    var topicLock: NoviVisualTopicLock
    var domain: NoviVisualDomain
    var representation: NoviVisualRepresentation
    var detailLevel: NoviVisualDetailLevel
    var semanticNodes: [NoviVisualSemanticNode]
    var relations: [NoviVisualRelation]
    var source: NoviVisualSourceMetadata
    var revisionID: UUID
    var previousRevisionID: UUID?
    var revisionNumber: Int
    var createdAt: Date
    // Stage 3: semantic/vector source survives independently of the preview bitmap.
    // Optional fields keep every Visual created by older Novi builds decodable.
    var vectorPayload: NoviVisualVectorPayload? = nil
    var accessibilitySummary: String? = nil
    var schemaVersion: Int? = 3

    static func generated(
        topic: String,
        domain: NoviVisualDomain,
        representation: NoviVisualRepresentation,
        detailLevel: NoviVisualDetailLevel,
        nodes: [NoviVisualSemanticNode],
        relations: [NoviVisualRelation] = []
    ) -> NoviSmartVisualMetadata {
        var metadata = NoviSmartVisualMetadata(
            topicLock: .make(topic),
            domain: domain,
            representation: representation,
            detailLevel: detailLevel,
            semanticNodes: nodes,
            relations: relations,
            source: NoviVisualSourceMetadata(
                provenance: .generated,
                provider: "Novi Visual 2.0",
                sourcePageURL: nil,
                originalImageURL: nil,
                creator: nil,
                license: nil,
                retrievedAt: Date()
            ),
            revisionID: UUID(),
            previousRevisionID: nil,
            revisionNumber: 1,
            createdAt: Date()
        )
        metadata.vectorPayload = NoviVisualVectorBuilder.make(
            topic: topic,
            representation: representation,
            nodes: nodes,
            relations: relations
        )
        metadata.accessibilitySummary = NoviSmartVisualAccessibility.summary(
            topic: topic,
            representation: representation,
            nodes: nodes,
            source: metadata.source
        )
        return metadata
    }

    static func internet(
        topic: String,
        domain: NoviVisualDomain,
        representation: NoviVisualRepresentation,
        title: String,
        provider: String,
        sourcePageURL: URL,
        imageURL: URL,
        creator: String?,
        license: String?
    ) -> NoviSmartVisualMetadata {
        var metadata = NoviSmartVisualMetadata(
            topicLock: .make(topic),
            domain: domain,
            representation: representation,
            detailLevel: .standard,
            semanticNodes: [
                NoviVisualSemanticNode(label: title, detail: "Retrieved educational visual", importance: 1)
            ],
            relations: [],
            source: NoviVisualSourceMetadata(
                provenance: .internet,
                provider: provider,
                sourcePageURL: sourcePageURL.absoluteString,
                originalImageURL: imageURL.absoluteString,
                creator: creator,
                license: license,
                retrievedAt: Date()
            ),
            revisionID: UUID(),
            previousRevisionID: nil,
            revisionNumber: 1,
            createdAt: Date()
        )
        metadata.accessibilitySummary = NoviSmartVisualAccessibility.summary(
            topic: topic,
            representation: representation,
            nodes: metadata.semanticNodes,
            source: metadata.source
        )
        return metadata
    }
}

enum NoviVisualHeuristics {
    static func domain(for topic: String) -> NoviVisualDomain {
        let t = topic.lowercased()

        if containsAny(t, ["machine learning", "deep learning", "neural network", "transformer", "attention", "gradient descent", "loss function", "classification model", "regression model"]) {
            return .machineLearning
        }
        if containsAny(t, ["algorithm", "data structure", "binary tree", "hash table", "compiler", "operating system", "cpu", "database", "computer architecture", "network protocol", "software architecture"]) {
            return .computerScience
        }
        if containsAny(t, ["atom", "molecule", "bond", "covalent", "ionic", "reaction", "stoichiometry", "periodic", "acid", "base", "orbital", "vsepr", "lewis structure"]) {
            return .chemistry
        }
        if containsAny(t, ["force", "velocity", "acceleration", "momentum", "energy", "electric", "circuit", "voltage", "current", "wave", "optics", "magnetic", "kinematics"]) {
            return .physics
        }
        if containsAny(t, ["derivative", "integral", "function", "limit", "calculus", "trigonometry", "matrix", "vector field", "equation", "geometry"]) {
            return .mathematics
        }
        if containsAny(t, ["statistics", "distribution", "variance", "standard deviation", "correlation", "probability", "dataset", "confidence interval", "regression analysis"]) {
            return .statistics
        }
        if containsAny(t, ["supply", "demand", "inflation", "gdp", "market", "economics", "marginal", "elasticity", "interest rate"]) {
            return .economics
        }
        if containsAny(t, ["revolution", "war", "empire", "dynasty", "history", "century", "treaty", "civilization", "historical"]) {
            return .history
        }
        if containsAny(t, ["map", "plate tectonic", "river", "climate", "geography", "continent", "watershed", "biome"]) {
            return .geography
        }
        if containsAny(t, ["heart", "lung", "brain", "kidney", "liver", "artery", "vein", "muscle", "bone", "anatomy"]) {
            return .anatomy
        }
        if containsAny(t, ["cell", "nucleus", "membrane", "cytoplasm", "ribosome", "mitochond", "golgi", "lysosome", "reticulum", "photosynthesis", "respiration", "dna", "rna", "protein synthesis", "enzyme"]) {
            return .biology
        }
        if containsAny(t, ["engine", "mechanism", "gear", "beam", "bridge", "control system", "robot", "engineering"]) {
            return .engineering
        }
        return .general
    }

    static func representation(for topic: String, domain: NoviVisualDomain? = nil) -> NoviVisualRepresentation {
        let t = topic.lowercased()
        let resolvedDomain = domain ?? self.domain(for: topic)

        if containsAny(t, ["timeline", "chronology", "history of", "events leading to"]) { return .timeline }
        if containsAny(t, ["cycle", "cyclic", "krebs", "calvin cycle", "water cycle"]) { return .cycle }
        if containsAny(t, ["steps", "process", "how does", "pathway", "workflow", "training pipeline", "algorithm", "method"]) { return .process }
        if containsAny(t, ["compare", "versus", " vs ", "difference between"]) { return .comparison }
        if containsAny(t, ["neural network", "network", "graph neural", "nodes", "edges"]) { return .network }
        if containsAny(t, ["architecture", "transformer", "cpu", "computer architecture", "system design"]) { return .architecture }
        if containsAny(t, ["tree", "hierarchy", "taxonomy", "class hierarchy"]) { return .hierarchy }
        if containsAny(t, ["cross section", "cross-section", "membrane", "bilayer", "layered structure"]) { return .crossSection }
        if containsAny(t, ["reaction", "equation mechanism"]) && resolvedDomain == .chemistry { return .chemicalReaction }
        if containsAny(t, ["molecule", "lewis", "vsepr", "bonding", "molecular geometry"]) && resolvedDomain == .chemistry { return .molecularStructure }
        if containsAny(t, ["free body", "free-body", "forces acting", "force diagram"]) { return .forceDiagram }
        if containsAny(t, ["circuit", "series circuit", "parallel circuit"]) { return .circuit }
        if containsAny(t, ["graph", "plot", "relationship", "curve", "distribution", "supply and demand", "trend"]) { return .graph }
        if resolvedDomain == .history { return .timeline }
        if resolvedDomain == .geography { return .map }
        if [.biology, .anatomy, .engineering].contains(resolvedDomain) { return .labelledStructure }
        if resolvedDomain == .machineLearning { return .architecture }
        return .conceptMap
    }

    static func searchQueries(for topic: String) -> [String] {
        let clean = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let domain = domain(for: clean)
        let representation = representation(for: clean, domain: domain)
        var queries = [clean]

        switch representation {
        case .labelledStructure:
            queries += ["\(clean) labelled diagram", "\(clean) structure educational diagram", "\(clean) textbook illustration"]
        case .crossSection:
            queries += ["\(clean) cross section labelled", "\(clean) structure diagram", "\(clean) textbook cross section"]
        case .network:
            queries += ["\(clean) architecture diagram", "\(clean) nodes layers diagram", "\(clean) educational schematic"]
        case .architecture:
            queries += ["\(clean) architecture diagram", "\(clean) block diagram", "\(clean) educational schematic"]
        case .graph:
            queries += ["\(clean) graph educational", "\(clean) plotted relationship", "\(clean) textbook graph"]
        case .timeline:
            queries += ["\(clean) timeline", "\(clean) chronology diagram", "\(clean) educational timeline"]
        case .process, .sequence, .cycle, .causalDiagram:
            queries += ["\(clean) process diagram", "\(clean) flowchart educational", "\(clean) steps diagram"]
        case .molecularStructure:
            queries += ["\(clean) molecular structure", "\(clean) labelled molecule", "\(clean) structural formula"]
        case .chemicalReaction:
            queries += ["\(clean) reaction mechanism diagram", "\(clean) chemistry diagram"]
        case .forceDiagram:
            queries += ["\(clean) free body diagram", "\(clean) force vectors"]
        case .circuit:
            queries += ["\(clean) circuit diagram", "\(clean) electrical schematic"]
        case .hierarchy:
            queries += ["\(clean) hierarchy diagram", "\(clean) tree diagram"]
        case .comparison:
            queries += ["\(clean) comparison diagram", "\(clean) side by side educational"]
        case .conceptMap:
            queries += ["\(clean) concept map", "\(clean) educational diagram"]
        case .map:
            queries += ["\(clean) map labelled", "\(clean) geography diagram"]
        }

        // Subject-specific query variants improve recall while Topic Lock keeps the scope fixed.
        switch domain {
        case .biology: queries.append("\(clean) biology textbook diagram")
        case .chemistry: queries.append("\(clean) chemistry textbook diagram")
        case .physics: queries.append("\(clean) physics educational diagram")
        case .machineLearning: queries.append("\(clean) machine learning educational diagram")
        case .computerScience: queries.append("\(clean) computer science diagram")
        case .mathematics, .statistics: queries.append("\(clean) mathematical visual")
        case .economics: queries.append("\(clean) economics textbook graph diagram")
        case .history: queries.append("\(clean) history educational timeline")
        case .engineering: queries.append("\(clean) engineering schematic")
        case .anatomy: queries.append("\(clean) anatomy labelled diagram")
        case .geography: queries.append("\(clean) geography educational map")
        case .general: break
        }

        var seen = Set<String>()
        return queries.filter { seen.insert($0.lowercased()).inserted }
    }

    static func topicTokens(_ raw: String) -> Set<String> {
        let stop: Set<String> = [
            "the", "and", "for", "with", "from", "into", "this", "that", "diagram", "image",
            "educational", "labelled", "labeled", "structure", "visual", "illustration", "textbook"
        ]
        return Set(
            raw.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count > 2 && !stop.contains($0) }
        )
    }

    static func lexicalRelevance(title: String, topic: String) -> Double {
        let a = topicTokens(title)
        let b = topicTokens(topic)
        guard !b.isEmpty else { return 0 }
        let overlap = a.intersection(b).count
        let containment = b.filter { token in title.lowercased().contains(token) }.count
        return min(1, 0.7 * Double(overlap) / Double(max(1, b.count)) + 0.3 * Double(containment) / Double(max(1, b.count)))
    }

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        needles.contains(where: { text.contains($0) })
    }
}

enum NoviSmartVisualAction: String, CaseIterable, Equatable {
    case makeMoreDetailed = "Make more detailed"
    case simplify = "Simplify"
    case regenerate = "Regenerate"
    case findBetterOnline = "Find better online"
    case explain = "Explain"

    var systemImage: String {
        switch self {
        case .makeMoreDetailed: return "plus.magnifyingglass"
        case .simplify: return "minus.magnifyingglass"
        case .regenerate: return "arrow.clockwise"
        case .findBetterOnline: return "globe"
        case .explain: return "text.bubble"
        }
    }
}

struct NoviSmartVisualRequest: Identifiable, Equatable {
    var id = UUID()
    var visualID: UUID
    var topic: String
    var action: NoviSmartVisualAction
    var metadata: NoviSmartVisualMetadata
}

struct NoviVisualAlignmentResult: Equatable {
    var frame: CGRect
    var verticalGuideX: CGFloat?
    var horizontalGuideY: CGFloat?
}

enum NoviVisualAlignmentEngine {
    static func align(
        proposed: CGRect,
        pageBounds: CGRect,
        otherFrames: [CGRect],
        tolerance: CGFloat = 12
    ) -> NoviVisualAlignmentResult {
        var result = proposed
        var verticalGuide: CGFloat?
        var horizontalGuide: CGFloat?

        let movingX = [proposed.minX, proposed.midX, proposed.maxX]
        let movingY = [proposed.minY, proposed.midY, proposed.maxY]

        var targetX: [CGFloat] = [pageBounds.midX, pageBounds.minX + 24, pageBounds.maxX - 24]
        var targetY: [CGFloat] = [pageBounds.midY, pageBounds.minY + 24, pageBounds.maxY - 24]
        for frame in otherFrames {
            targetX.append(contentsOf: [frame.minX, frame.midX, frame.maxX])
            targetY.append(contentsOf: [frame.minY, frame.midY, frame.maxY])
        }

        var bestDX: CGFloat?
        for moving in movingX {
            for target in targetX {
                let delta = target - moving
                if abs(delta) <= tolerance && (bestDX == nil || abs(delta) < abs(bestDX!)) {
                    bestDX = delta
                    verticalGuide = target
                }
            }
        }

        var bestDY: CGFloat?
        for moving in movingY {
            for target in targetY {
                let delta = target - moving
                if abs(delta) <= tolerance && (bestDY == nil || abs(delta) < abs(bestDY!)) {
                    bestDY = delta
                    horizontalGuide = target
                }
            }
        }

        if let bestDX { result.origin.x += bestDX }
        if let bestDY { result.origin.y += bestDY }

        return NoviVisualAlignmentResult(
            frame: result,
            verticalGuideX: verticalGuide,
            horizontalGuideY: horizontalGuide
        )
    }
}

struct NoviNormalizedCrop: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let full = NoviNormalizedCrop(x: 0, y: 0, width: 1, height: 1)

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    func clamped() -> NoviNormalizedCrop {
        let w = min(1, max(0.18, width))
        let h = min(1, max(0.18, height))
        let px = min(max(0, x), 1 - w)
        let py = min(max(0, y), 1 - h)
        return NoviNormalizedCrop(x: px, y: py, width: w, height: h)
    }
}
