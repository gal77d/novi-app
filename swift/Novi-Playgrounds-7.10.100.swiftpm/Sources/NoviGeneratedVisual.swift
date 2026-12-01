import SwiftUI
import UIKit
import Vision

struct NoviInternetVisual: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let previewURL: URL
    let imageURL: URL
    let sourceURL: URL
    let provider: String
    let width: Int
    let height: Int
    let creator: String?
    let license: String?
    var relevanceScore: Double
}

/// Visual Search 2.0 deliberately separates discovery from ranking. Providers only
/// return candidates; Novi decides what is actually useful to a student.
enum NoviEducationalImageSearch {
    private static let weakTitleTerms = [
        "logo", "icon", "clipart", "wallpaper", "stock photo", "portrait", "screenshot",
        "thumbnail", "banner", "advertisement", "watermark", "meme"
    ]

    private static let educationalTitleTerms = [
        "diagram", "labelled", "labeled", "schematic", "structure", "cross section",
        "cross-section", "architecture", "flowchart", "timeline", "model", "educational",
        "anatomy", "pathway", "circuit", "graph"
    ]

    private struct SearchProvider: Sendable {
        let name: String
        let fetch: @Sendable (String) async -> [NoviInternetVisual]
    }

    /// Provider list is intentionally behind one interface so discovery can move to a
    /// server-side provider or a different search API without changing ranking/UI code.
    private static var providers: [SearchProvider] {
        [
            // Broad-web providers come first. They search normal websites across the
            // public web, rather than limiting Novi to media repositories.
            SearchProvider(name: "DuckDuckGo Web") { query in
                (try? await NoviBroadWebImageSearch.duckDuckGoResults(for: query)) ?? []
            },
            SearchProvider(name: "Bing Web") { query in
                (try? await NoviBroadWebImageSearch.bingResults(for: query)) ?? []
            },
            SearchProvider(name: "Broad Web Page") { query in
                (try? await NoviBroadWebImageSearch.webPageImageResults(for: query)) ?? []
            },
            // Curated/open providers remain useful fallbacks and often provide clear
            // licensing metadata, but they no longer define the search universe.
            SearchProvider(name: "Wikimedia Commons") { query in
                (try? await commonsResults(for: query)) ?? []
            },
            SearchProvider(name: "Wikipedia") { query in
                (try? await wikipediaResults(for: query)) ?? []
            },
            SearchProvider(name: "Openverse") { query in
                (try? await openverseResults(for: query)) ?? []
            }
        ]
    }

    private static func commonsResults(for query: String) async throws -> [NoviInternetVisual] {
        var parts = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        parts.queryItems = [
            .init(name: "action", value: "query"),
            .init(name: "generator", value: "search"),
            .init(name: "gsrsearch", value: query),
            .init(name: "gsrnamespace", value: "6"),
            .init(name: "gsrlimit", value: "18"),
            .init(name: "prop", value: "imageinfo"),
            .init(name: "iiprop", value: "url|mime|size|extmetadata"),
            .init(name: "iiurlwidth", value: "1800"),
            .init(name: "format", value: "json")
        ]
        guard let url = parts.url else { return [] }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryRoot = root["query"] as? [String: Any],
              let pages = queryRoot["pages"] as? [String: Any] else { return [] }

        return pages.values.compactMap { value -> NoviInternetVisual? in
            guard let page = value as? [String: Any],
                  let title = page["title"] as? String,
                  let info = (page["imageinfo"] as? [[String: Any]])?.first,
                  let rawPreview = (info["thumburl"] as? String) ?? (info["url"] as? String),
                  let previewURL = URL(string: rawPreview),
                  let rawImage = info["url"] as? String,
                  let imageURL = URL(string: rawImage),
                  let source = info["descriptionurl"] as? String,
                  let sourceURL = URL(string: source) else { return nil }
            let width = info["thumbwidth"] as? Int ?? info["width"] as? Int ?? 0
            let height = info["thumbheight"] as? Int ?? info["height"] as? Int ?? 0
            guard width >= 480, height >= 280 else { return nil }
            let metadata = info["extmetadata"] as? [String: Any]
            let creator = ((metadata?["Artist"] as? [String: Any])?["value"] as? String)?
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let license = ((metadata?["LicenseShortName"] as? [String: Any])?["value"] as? String)
            return NoviInternetVisual(
                title: title.replacingOccurrences(of: "File:", with: ""),
                previewURL: previewURL,
                imageURL: imageURL,
                sourceURL: sourceURL,
                provider: "Wikimedia Commons",
                width: width,
                height: height,
                creator: creator,
                license: license,
                relevanceScore: 0
            )
        }
    }

    private static func wikipediaResults(for query: String) async throws -> [NoviInternetVisual] {
        var parts = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        parts.queryItems = [
            .init(name: "action", value: "query"),
            .init(name: "generator", value: "search"),
            .init(name: "gsrsearch", value: query),
            .init(name: "gsrnamespace", value: "0"),
            .init(name: "gsrlimit", value: "12"),
            .init(name: "prop", value: "pageimages|info"),
            .init(name: "piprop", value: "thumbnail|original"),
            .init(name: "pithumbsize", value: "1600"),
            .init(name: "inprop", value: "url"),
            .init(name: "format", value: "json")
        ]
        guard let url = parts.url else { return [] }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryRoot = root["query"] as? [String: Any],
              let pages = queryRoot["pages"] as? [String: Any] else { return [] }

        return pages.values.compactMap { value -> NoviInternetVisual? in
            guard let page = value as? [String: Any],
                  let title = page["title"] as? String,
                  let thumb = page["thumbnail"] as? [String: Any],
                  let rawPreview = thumb["source"] as? String,
                  let previewURL = URL(string: rawPreview),
                  let full = page["fullurl"] as? String,
                  let sourceURL = URL(string: full) else { return nil }

            // `rawPreview` is already a non-optional String after the guard above.
            // Do the fallback outside optional binding so Swift 6 does not reject
            // a non-optional String inside the `guard let` chain.
            let original = page["original"] as? [String: Any]
            let rawImage = (original?["source"] as? String) ?? rawPreview
            guard let imageURL = URL(string: rawImage) else { return nil }

            let width = thumb["width"] as? Int ?? 0
            let height = thumb["height"] as? Int ?? 0
            guard width >= 420, height >= 250 else { return nil }
            return NoviInternetVisual(
                title: title,
                previewURL: previewURL,
                imageURL: imageURL,
                sourceURL: sourceURL,
                provider: "Wikipedia",
                width: width,
                height: height,
                creator: nil,
                license: nil,
                relevanceScore: 0
            )
        }
    }

    /// Openverse broadens discovery beyond Wikimedia while keeping results focused on
    /// openly licensed media. Failure is intentionally non-fatal: the other providers
    /// continue to work even if Openverse throttles or changes.
    private static func openverseResults(for query: String) async throws -> [NoviInternetVisual] {
        var parts = URLComponents(string: "https://api.openverse.org/v1/images/")!
        parts.queryItems = [
            .init(name: "q", value: query),
            .init(name: "page_size", value: "18")
        ]
        guard let url = parts.url else { return [] }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else { return [] }

        return results.compactMap { item in
            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Educational visual"
            guard let rawImage = item["url"] as? String,
                  let imageURL = URL(string: rawImage),
                  let rawPreview = (item["thumbnail"] as? String) ?? (item["url"] as? String),
                  let previewURL = URL(string: rawPreview),
                  let rawPage = (item["foreign_landing_url"] as? String) ?? (item["detail_url"] as? String),
                  let sourceURL = URL(string: rawPage) else { return nil }
            let width = item["width"] as? Int ?? 0
            let height = item["height"] as? Int ?? 0
            if width > 0 && height > 0 && (width < 480 || height < 280) { return nil }
            return NoviInternetVisual(
                title: title,
                previewURL: previewURL,
                imageURL: imageURL,
                sourceURL: sourceURL,
                provider: "Openverse",
                width: max(width, 800),
                height: max(height, 600),
                creator: item["creator"] as? String,
                license: item["license"] as? String,
                relevanceScore: 0
            )
        }
    }

    private static func score(_ candidate: NoviInternetVisual, topic: String, representation: NoviVisualRepresentation) -> Double {
        let title = candidate.title.lowercased()
        var score = NoviVisualHeuristics.lexicalRelevance(title: candidate.title, topic: topic) * 0.56

        if educationalTitleTerms.contains(where: { title.contains($0) }) { score += 0.14 }
        if weakTitleTerms.contains(where: { title.contains($0) }) { score -= 0.32 }

        let pixels = Double(max(1, candidate.width * candidate.height))
        score += min(0.14, log10(pixels) / 55.0)

        let host = candidate.sourceURL.host?.lowercased() ?? ""
        switch candidate.provider {
        case "DuckDuckGo Web", "Bing Web", "Broad Web Page": score += 0.08
        case "Wikimedia Commons": score += 0.07
        case "Wikipedia": score += 0.06
        case "Openverse": score += 0.04
        default: break
        }

        // Source quality is a ranking signal, never a hard restriction. Novi still
        // searches the broad web and can select a great visual from any normal site.
        if host.hasSuffix(".edu") || host.hasSuffix(".gov") || host.hasSuffix(".ac.uk") {
            score += 0.12
        }
        if ["nih.gov", "ncbi.nlm.nih.gov", "nasa.gov", "openstax.org", "khanacademy.org", "britannica.com", "nature.com", "science.org"].contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
            score += 0.08
        }
        if ["pinterest.", "facebook.", "instagram.", "tiktok.", "amazon."].contains(where: { host.contains($0) }) {
            score -= 0.10
        }

        switch representation {
        case .timeline where title.contains("timeline"): score += 0.10
        case .graph where title.contains("graph"): score += 0.10
        case .crossSection where title.contains("section") || title.contains("layer"): score += 0.10
        case .architecture where title.contains("architecture") || title.contains("diagram"): score += 0.08
        case .network where title.contains("network") || title.contains("layer"): score += 0.08
        case .circuit where title.contains("circuit") || title.contains("schematic"): score += 0.10
        case .forceDiagram where title.contains("force") || title.contains("free body"): score += 0.10
        default: break
        }

        return score
    }

    private static func canonicalImageKey(_ url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        return stem
            .replacingOccurrences(of: "thumb", with: "")
            .replacingOccurrences(of: "thumbnail", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
    }

    // Vision observations are immutable after request completion and read only
    // by the parent task after transfer; no concurrent mutation crosses this boundary.
    private struct Fingerprint: @unchecked Sendable {
        let value: VNFeaturePrintObservation?
    }

    private static func featurePrint(for url: URL) async -> VNFeaturePrintObservation? {
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count <= 12_000_000,
                  let image = UIImage(data: data),
                  let cg = image.cgImage else { return nil }
            let visionRequest = VNGenerateImageFeaturePrintRequest()
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            try handler.perform([visionRequest])
            return visionRequest.results?.first as? VNFeaturePrintObservation
        } catch {
            return nil
        }
    }

    private static func isPerceptuallyNearDuplicate(
        _ print: VNFeaturePrintObservation,
        existing: [VNFeaturePrintObservation]
    ) -> Bool {
        for other in existing {
            var distance: Float = 0
            if (try? print.computeDistance(&distance, to: other)) != nil,
               distance < 8.0 {
                return true
            }
        }
        return false
    }

    static func search(_ concept: String) async throws -> [NoviInternetVisual] {
        let topic = concept.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty else { return [] }

        let domain = NoviVisualHeuristics.domain(for: topic)
        let representation = NoviVisualHeuristics.representation(for: topic, domain: domain)
        let queries = Array(NoviVisualHeuristics.searchQueries(for: topic).prefix(6))

        // Search the broad web deeply, but do the network work concurrently so a
        // thorough search does not feel like six sequential searches to the user.
        let raw = await withTaskGroup(of: [NoviInternetVisual].self, returning: [NoviInternetVisual].self) { group in
            for query in queries {
                for provider in providers {
                    group.addTask { await provider.fetch(query) }
                }
            }
            var combined: [NoviInternetVisual] = []
            combined.reserveCapacity(240)
            for await batch in group where !batch.isEmpty {
                combined.append(contentsOf: batch)
                if combined.count >= 360 { group.cancelAll(); break }
            }
            return combined
        }

        // URL/source dedupe before more expensive ranking and perceptual checks.
        var seenSources = Set<String>()
        var seenImageKeys = Set<String>()
        var candidates: [NoviInternetVisual] = []
        candidates.reserveCapacity(min(raw.count, 320))
        for var item in raw {
            guard item.imageURL.scheme?.lowercased() == "https" else { continue }
            let sourceKey = item.sourceURL.absoluteString.lowercased()
            let imageKey = canonicalImageKey(item.imageURL)
            let isNewSource = seenSources.insert(sourceKey).inserted
            let isNewImage = seenImageKeys.insert(imageKey).inserted
            guard isNewSource && isNewImage else { continue }
            item.relevanceScore = score(item, topic: topic, representation: representation)
            candidates.append(item)
        }

        candidates.sort { $0.relevanceScore > $1.relevanceScore }

        // Inspect a deeper high-quality pool and only then choose a small, diverse set.
        let ranked = candidates.filter { $0.relevanceScore >= 0.20 }
        var output: [NoviInternetVisual] = []
        var prints: [VNFeaturePrintObservation] = []
        var domainCounts: [String: Int] = [:]
        var providerCounts: [String: Int] = [:]

        // Bounded parallel downloads preserve relevance order and existing diversity rules.
        // Process one small batch at a time; don't download 48 images unnecessarily.
        let pool = Array(ranked.prefix(48))
        var offset = 0
        while offset < pool.count && output.count < 10 && !Task.isCancelled {
            let end = min(offset + 6, pool.count)
            let urls = pool[offset..<end].map(\.previewURL)
            let fingerprints = await withTaskGroup(of: (Int, Fingerprint).self) { group in
                for (index, url) in urls.enumerated() {
                    group.addTask { (index, Fingerprint(value: await featurePrint(for: url))) }
                }
                var values: [Int: Fingerprint] = [:]
                for await (index, value) in group { values[index] = value }
                return values
            }
            for index in offset..<end {
                let item = pool[index]
                let host = item.sourceURL.host?.lowercased() ?? item.provider.lowercased()
                if (domainCounts[host] ?? 0) >= 2 { continue }
                if (providerCounts[item.provider] ?? 0) >= 8 { continue }
                if let print = fingerprints[index - offset]?.value {
                    if isPerceptuallyNearDuplicate(print, existing: prints) { continue }
                    prints.append(print)
                }
                output.append(item)
                domainCounts[host, default: 0] += 1
                providerCounts[item.provider, default: 0] += 1
                if output.count == 10 { break }
            }
            offset = end
        }

        let strictResults = NoviVisualAcceptanceSuite.refineSearchResults(
            output,
            topic: topic,
            limit: 8,
            minimum: 5
        )
        if strictResults.count >= 5 { return strictResults }

        // Perceptual and diversity filtering can occasionally leave only one or
        // two cards even though the providers returned many valid topic results.
        // Retry the final acceptance pass with the full ranked pool; the suite
        // still removes duplicate URLs/titles and rejects very weak candidates.
        return NoviVisualAcceptanceSuite.refineSearchResults(
            output + candidates,
            topic: topic,
            limit: 8,
            minimum: 5
        )
    }
}

struct NoviGeneratedVisualSpec: Identifiable, Equatable {
    enum Kind: String, CaseIterable, Hashable {
        case labelled = "Labelled diagram"
        case process = "Process"
        case graph = "Graph"
        case concept = "Concept map"
    }

    enum Style: String {
        case cell
        case atom
        case molecule
        case circuit
        case force
        case anatomy
        case machineLearning = "machine_learning"
        case computing
        case math
        case data
        case timeline
        case economics
        case system
        case general
    }

    struct Item: Identifiable, Equatable {
        let id = UUID()
        var label: String
        var detail: String
        var value: Double?
    }

    var id = UUID()
    var title: String
    var subtitle: String
    var kind: Kind
    var style: Style
    var center: String
    var items: [Item]

    // Visual 2.0 semantic fields. These are deliberately separate from the renderer's
    // old Kind/Style values so future renderers can change without breaking saved visuals.
    var lockedTopic: String = ""
    var canonicalTopic: String = ""
    var domain: NoviVisualDomain = .general
    var representation: NoviVisualRepresentation = .conceptMap
    var detailLevel: NoviVisualDetailLevel = .standard

    var plainText: String {
        ([title, subtitle] + items.map { item in
            item.detail.isEmpty
                ? item.label
                : "\(item.label): \(item.detail)"
        })
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }
}

@MainActor
enum NoviGeneratedVisualEngine {
    private struct TopicCluster {
        var parent: String
        var components: [String]
        var support: Int
        var contextHits: Int

        var score: Int { support * 8 + components.count * 5 + min(contextHits, 18) }
    }

    static func suggestConcept(notebookContext: String, notebookName: String) async throws -> String {
        let bounded = representativeContext(notebookContext, maximumCharacters: 9_600)
        guard !bounded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }

        // Pass one is evidence collection. Separating this from the final naming step
        // prevents a visually prominent first/last word from becoming the entire topic.
        let inventory = (try? await NoviAI.performResponse(
            instructions: """
            Extract coherent visual-topic evidence from the student's notes. Treat headings,
            sentences, handwriting OCR, and lecture material as one notebook. The CURRENT PAGE
            section is the strongest location signal, but never confuse one listed component with
            the parent subject.

            Return 1 to 4 lines and nothing else. Every line must use this exact format:
            CLUSTER|parent topic|component one;component two;component three|support 1-5

            Rules:
            - A cluster needs at least two distinct pieces of evidence from the notes.
            - The parent must cover its components without becoming vague.
            - voltage, current and resistance may belong under an electric circuit relationship.
            - supply, demand and equilibrium may belong under a market relationship.
            - Do not invent components that are absent from the supplied notebook.
            - Handwriting OCR can be imperfect. Infer an obvious intended academic term from
              nearby evidence (for example “Madine learning” -> “machine learning”) rather than
              treating a malformed OCR token as a new subject.
            - Never make a correction when two interpretations are genuinely plausible.
            """,
            prompt: "NOTEBOOK NAME (weak hint only): \(notebookName)\nREPRESENTATIVE NOTEBOOK EVIDENCE:\n\(bounded)"
        )) ?? ""

        let clusters = parseTopicClusters(inventory, context: bounded)
        let shortlist = clusters.sorted { $0.score > $1.score }.prefix(3)
        let evidenceBlock = shortlist.map { cluster in
            "PARENT: \(cluster.parent)\nCOMPONENTS: \(cluster.components.joined(separator: ", "))\nEVIDENCE SCORE: \(cluster.score)"
        }.joined(separator: "\n\n")

        let proposed = try await NoviAI.performResponse(
            instructions: """
            Choose the ONE most useful visual topic from the evidence inventory. Return only a
            concise topic phrase.

            The topic must be the smallest accurate parent that covers the coherent component set.
            It must not be merely one component, the first/last word, a generic school subject, or
            an invented broader chapter. Prefer the current-page cluster when it has coherent
            evidence. Example: voltage + current + resistance => an electric-circuit relationship,
            not merely "voltage" and not the generic subject "physics".
            """,
            prompt: "NOTEBOOK NAME (weak hint): \(notebookName)\n\nEXTRACTED EVIDENCE:\n\(evidenceBlock.isEmpty ? inventory : evidenceBlock)\n\nSOURCE NOTES FOR VERIFICATION:\n\(bounded)"
        )

        let proposedClean = cleanTopicPhrase(proposed)
        let cleaned = proposedClean.isEmpty
            ? (shortlist.first?.parent ?? cleanTopicPhrase(notebookName))
            : proposedClean
        return broadenComponentTopicIfNeeded(
            cleaned,
            context: bounded,
            clusters: Array(shortlist)
        )
    }

    private static func representativeContext(_ raw: String, maximumCharacters: Int) -> String {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > maximumCharacters else { return clean }
        let segmentCount = 7
        let segmentLength = maximumCharacters / segmentCount
        let lastStart = max(0, clean.count - segmentLength)
        let starts = (0..<segmentCount).map { index in
            Int((Double(lastStart) * Double(index) / Double(segmentCount - 1)).rounded())
        }
        return starts.enumerated().map { index, offset in
            let start = clean.index(clean.startIndex, offsetBy: offset)
            let available = clean.distance(from: start, to: clean.endIndex)
            let end = clean.index(start, offsetBy: min(segmentLength, available))
            return "NOTEBOOK SAMPLE \(index + 1) OF \(segmentCount):\n\(clean[start..<end])"
        }.joined(separator: "\n\n")
    }

    private static func parseTopicClusters(_ raw: String, context: String) -> [TopicCluster] {
        let lowerContext = NoviVisualTopicNormalizer.normalizeEvidenceText(context).lowercased()
        return raw.components(separatedBy: .newlines).compactMap { line in
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count >= 4,
                  parts[0].uppercased() == "CLUSTER",
                  !parts[1].isEmpty else { return nil }
            let components = parts[2].split(separator: ";")
                .map { NoviVisualTopicNormalizer.normalize(cleanTopicPhrase(String($0))) }
                .filter { !$0.isEmpty && lowerContext.contains($0.lowercased()) }
            guard components.count >= 2 else { return nil }
            let supportDigits = parts[3].filter(\.isNumber)
            let support = min(5, max(1, Int(supportDigits) ?? 1))
            let hits = components.reduce(0) { partial, component in
                partial + lowerContext.components(separatedBy: component.lowercased()).count - 1
            }
            return TopicCluster(
                parent: NoviVisualTopicNormalizer.normalize(cleanTopicPhrase(parts[1])),
                components: Array(Set(components)).sorted(),
                support: support,
                contextHits: hits
            )
        }
    }

    private static func cleanTopicPhrase(_ raw: String) -> String {
        let firstLine = raw.components(separatedBy: .newlines).first ?? raw
        return firstLine
            .replacingOccurrences(of: #"^(topic|answer|parent)\s*:\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private static func broadenComponentTopicIfNeeded(
        _ proposed: String,
        context: String,
        clusters: [TopicCluster]
    ) -> String {
        let lowerContext = context.lowercased()
        let lowerProposed = proposed.lowercased()
        let taxonomyClusters: [(parent: String, components: [String])] = [
            ("animal cell structure", ["cell membrane", "cytoplasm", "nucleus", "ribosome", "mitochondria", "golgi", "lysosome"]),
            ("neuron structure", ["dendrite", "axon", "cell body", "soma", "myelin", "synapse"]),
            ("atomic structure", ["proton", "neutron", "electron", "atomic nucleus", "electron shell"]),
            ("computer system architecture", ["processor", "cpu", "memory", "ram", "storage", "motherboard"])
        ]
        for cluster in taxonomyClusters {
            let present = cluster.components.filter { lowerContext.contains($0) }
            let proposedIsOneComponent = present.contains { component in
                lowerProposed.contains(component) ||
                    (lowerProposed.count >= 5 && component.contains(lowerProposed))
            }
            if present.count >= 3,
               proposedIsOneComponent {
                return cluster.parent
            }
        }

        // General safeguard: if the model chose one extracted component verbatim,
        // promote it to that cluster's evidenced parent without relying on a hardcoded subject.
        if let evidenceCluster = clusters.first(where: { cluster in
            cluster.components.count >= 2 && cluster.components.contains(where: { component in
                let lowerComponent = component.lowercased()
                return lowerProposed == lowerComponent || lowerComponent.contains(lowerProposed)
            })
        }), !evidenceCluster.parent.isEmpty {
            return evidenceCluster.parent
        }
        return proposed
    }

    static func generate(
        topic: String,
        notebookContext: String,
        detailLevel: NoviVisualDetailLevel = .standard,
        forcedKind: NoviGeneratedVisualSpec.Kind? = nil
    ) async throws -> NoviGeneratedVisualSpec {
        let cleanTopic = topic.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !cleanTopic.isEmpty else {
            throw NSError(
                domain: "NoviVisual",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Enter a topic for the visual."
                ]
            )
        }

        let relevant = NoviAI.contextForRequest(
            notebookContext,
            query: cleanTopic,
            maxCharacters: 2_400
        )

        let detailInstruction: String
        switch detailLevel {
        case .simplified:
            detailInstruction = "Use 3–4 core components. Keep labels extremely clear and omit secondary detail."
        case .standard:
            detailInstruction = "Use 6–8 meaningful components. The result must be useful enough to study from, not a toy diagram. Preserve generous whitespace and concise labels."
        case .detailed:
            detailInstruction = "Use 8–10 meaningful components. Increase semantic depth with grouped substructure or an inset; never solve detail by squeezing tiny labels."
        }

        let forcedTypeInstruction: String
        if let forcedKind {
            switch forcedKind {
            case .labelled: forcedTypeInstruction = "REQUIRED TYPE: LABELLED. Use a true structure/architecture diagram."
            case .process: forcedTypeInstruction = "REQUIRED TYPE: PROCESS. Show a meaningful sequence, cycle, or causal flow."
            case .graph: forcedTypeInstruction = "REQUIRED TYPE: GRAPH. Only use a graph when the topic supports a meaningful quantitative relationship."
            case .concept: forcedTypeInstruction = "REQUIRED TYPE: CONCEPT. Show relationships between the most important ideas."
            }
        } else {
            forcedTypeInstruction = "REQUIRED TYPE: AUTO. Choose the strongest representation for the topic."
        }

        // Every subject goes through the same visual-planning step. The requested topic
        // stays locked, but Novi can choose the clearest visual grammar for that subject.

        var previousFeedback = ""
        for attempt in 1...2 {
            let raw = try await NoviAI.performResponse(
                instructions: """
                You are designing ONE genuinely useful educational visual.

                First decide what the student should SEE, not merely what text should be placed in boxes.

                TYPE choices:
                - LABELLED: physical structure, anatomy, architecture, circuit, molecule, force diagram, system components.
                - PROCESS: sequence, causal chain, cycle, method, timeline.
                - GRAPH: a relationship where numerical comparison/trend is actually meaningful.
                - CONCEPT: relationships between abstract ideas when a literal object would mislead.

                \(forcedTypeInstruction)

                STYLE choices:
                CELL, ATOM, MOLECULE, CIRCUIT, FORCE, ANATOMY, MACHINE_LEARNING,
                COMPUTING, MATH, DATA, TIMELINE, ECONOMICS, SYSTEM, GENERAL.

                STYLE is the closest useful drawing grammar, not a decorative theme.
                Examples:
                - cell biology -> LABELLED + CELL
                - atom/electron shells -> LABELLED + ATOM
                - molecule/bonding -> LABELLED + MOLECULE
                - electrical circuit -> LABELLED + CIRCUIT
                - free-body / vectors / forces -> LABELLED + FORCE
                - anatomy -> LABELLED + ANATOMY
                - historical sequence -> PROCESS + TIMELINE
                - supply/demand, risk/return, numerical trend -> GRAPH + ECONOMICS or GENERAL
                - neural network / deep learning / model architecture -> LABELLED + MACHINE_LEARNING
                - machine-learning workflow / model training -> PROCESS + MACHINE_LEARNING
                - algorithm / data structure / computer architecture -> PROCESS or LABELLED + COMPUTING
                - function / derivative / mathematical relationship -> GRAPH + MATH when a graph is meaningful
                - statistics / dataset / data pipeline -> GRAPH or PROCESS + DATA
                - algorithm / pathway / cycle -> PROCESS + SYSTEM
                - abstract theory comparison -> CONCEPT + GENERAL

                QUALITY RULES:
                - Use broader reliable academic knowledge when necessary. Notebook context helps identify the intended topic; it is not a knowledge boundary.
                - Prefer an actual visual model over a cloud of cards.
                - Aim for a clean notebook-friendly diagram with a white background, clear spacing, and restrained academic colors (primarily blue/teal with limited accent colors). Avoid dull all-gray output.
                - DETAIL MODE: \(detailInstruction)
                - The central illustration may contain extra visual detail, but labels must remain readable and collision-free.
                - Preserve the requested semantic subject and scope. Correct obvious spelling, OCR, or speech-recognition mistakes before producing visible educational text; do not preserve a typo merely because it was typed by the user.
                - LABEL must be short: normally 1–4 words.
                - DETAIL must be concise: normally 3–9 words.
                - For GRAPH, every ITEM MUST include a meaningful number 0–100 representing the relative quantity/trend being illustrated. Never invent a graph when no sensible comparison exists.
                - If the topic is a sub-part of a larger structure (for example nucleus, membrane, mitochondrion, ribosome, or chromosome), show the relevant parent structure and the part in context rather than a generic icon.
                - For a cell, select the most educational organelles for the requested level.
                - For a force diagram, items should be actual forces/directions.
                - For a circuit, items should be actual components/functions.
                - Do not use decorative human silhouettes unless the topic is truly anatomy.
                - Do not use Markdown, bullets, numbering, bold markers, code fences, or prose before/after the schema.

                Return exactly these plain-text lines:
                TYPE: LABELLED | PROCESS | GRAPH | CONCEPT
                STYLE: CELL | ATOM | MOLECULE | CIRCUIT | FORCE | ANATOMY | MACHINE_LEARNING | COMPUTING | MATH | DATA | TIMELINE | ECONOMICS | SYSTEM | GENERAL
                TITLE: short title
                SUBTITLE: one short sentence
                CENTER: central object/system/concept
                ITEM: short label | concise explanation | optional number 0-100
                ITEM: short label | concise explanation | optional number 0-100
                """,
                prompt: """
                TOPIC:
                \(cleanTopic)

                INTERNAL ATTEMPT: \(attempt)
                \(previousFeedback.isEmpty ? "" : "FIX THESE PREVIOUS FORMAT/QUALITY ISSUES: \(previousFeedback)")

                RELEVANT NOTEBOOK CONTEXT:
                \(relevant.isEmpty
                    ? "No useful notebook context. Use reliable academic knowledge."
                    : relevant)
                """
            )

            if let parsed = parse(raw, fallbackTopic: cleanTopic) {
                var candidate = normalized(parsed, topic: cleanTopic)
                candidate.detailLevel = detailLevel
                if let forcedKind { candidate.kind = forcedKind }
                var issues = qualityIssues(in: candidate, topic: cleanTopic)
                var finalIssues = NoviVisualAcceptanceSuite.generatedIssues(spec: candidate, topic: cleanTopic)
                if forcedKind != nil {
                    issues.removeAll(where: { $0 == "wrong grammar" })
                    finalIssues.removeAll(where: { $0.localizedCaseInsensitiveContains("representation") || $0.localizedCaseInsensitiveContains("grammar") })
                }
                if issues.isEmpty && finalIssues.isEmpty {
                    return candidate
                }
                previousFeedback = (issues + finalIssues).joined(separator: ", ")
            } else {
                previousFeedback = "schema could not be parsed; use the exact plain-text keys and at least four ITEM lines"
            }
        }

        // A formatting mistake from the on-device model should never make the feature
        // feel broken. Fall back to a topic-aware local visual assembled from reliable
        // subject patterns and the current notebook terms rather than repeating one error.
        var fallback = normalized(
            fallbackSpec(topic: cleanTopic, notebookContext: relevant),
            topic: cleanTopic
        )
        fallback.detailLevel = detailLevel
        if let forcedKind { fallback.kind = forcedKind }
        return fallback
    }

    private static func parse(
        _ raw: String,
        fallbackTopic: String
    ) -> NoviGeneratedVisualSpec? {
        var kind: NoviGeneratedVisualSpec.Kind = .concept
        var style: NoviGeneratedVisualSpec.Style = .general
        var title = fallbackTopic
        var subtitle = "A visual explanation of \(fallbackTopic)."
        var center = fallbackTopic
        var items: [NoviGeneratedVisualSpec.Item] = []

        for rawLine in raw.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            // Apple Intelligence sometimes wraps otherwise-correct structured output in
            // Markdown despite being told not to. Strip harmless decoration instead of
            // rejecting the entire result.
            line = line.replacingOccurrences(of: "**", with: "")
            line = line.replacingOccurrences(of: "__", with: "")
            line = line.replacingOccurrences(of: "`", with: "")
            for prefix in ["- ", "• ", "* "] where line.hasPrefix(prefix) {
                line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let upper = line.uppercased()

            if upper.hasPrefix("TYPE:") {
                let value = String(line.dropFirst(5))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()

                if value.contains("LABEL") {
                    kind = .labelled
                } else if value.contains("PROCESS") {
                    kind = .process
                } else if value.contains("GRAPH") {
                    kind = .graph
                } else {
                    kind = .concept
                }
            } else if upper.hasPrefix("STYLE:") {
                let value = String(line.dropFirst(6))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                style = NoviGeneratedVisualSpec.Style(rawValue: value)
                    ?? .general
            } else if upper.hasPrefix("TITLE:") {
                title = String(line.dropFirst(6))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else if upper.hasPrefix("SUBTITLE:") {
                subtitle = String(line.dropFirst(9))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else if upper.hasPrefix("CENTER:") {
                center = String(line.dropFirst(7))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else if upper.hasPrefix("ITEM") || line.contains("|") {
                let body: String
                if let colon = line.firstIndex(of: ":") {
                    body = String(line[line.index(after: colon)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    body = line
                }

                let parts = body
                    .split(
                        separator: "|",
                        omittingEmptySubsequences: false
                    )
                    .map {
                        String($0).trimmingCharacters(
                            in: .whitespacesAndNewlines
                        )
                    }

                guard let label = parts.first,
                      !label.isEmpty else {
                    continue
                }

                let detail = parts.count > 1
                    ? parts[1]
                    : ""
                let value = parts.count > 2
                    ? Double(parts[2])
                    : nil

                items.append(
                    .init(
                        label: String(label.prefix(28)),
                        detail: String(detail.prefix(80)),
                        value: value
                    )
                )
            }
        }

        guard items.count >= 3 else { return nil }

        if kind == .graph,
           items.filter({ $0.value != nil }).count < 3 {
            kind = .concept
        }

        return NoviGeneratedVisualSpec(
            title: title.isEmpty
                ? fallbackTopic
                : title,
            subtitle: subtitle,
            kind: kind,
            style: style,
            center: center.isEmpty
                ? fallbackTopic
                : center,
            items: Array(items.prefix(10))
        )
    }

    private static func normalized(
        _ input: NoviGeneratedVisualSpec,
        topic: String
    ) -> NoviGeneratedVisualSpec {
        var spec = input
        let lower = topic.lowercased()
        let cellTerms = ["cell", "nucleus", "nuclei", "membrane", "cytoplasm", "mitochond", "ribosome", "golgi", "lysosome", "reticulum", "chloroplast", "organelle", "vacuole", "chromosome"]
        let atomTerms = ["atom", "electron", "proton", "neutron", "orbital", "shell"]
        let moleculeTerms = ["molecule", "bond", "covalent", "ionic", "polarity", "vsepr"]
        let circuitTerms = ["circuit", "voltage", "current", "resistance", "battery", "series", "parallel"]
        let forceTerms = ["force", "vector", "free body", "friction", "normal force", "weight"]
        let anatomyTerms = ["heart", "lung", "brain", "kidney", "stomach", "liver", "bone", "muscle", "artery", "vein", "human anatomy", "body"]
        let mlTerms = ["machine learning", "deep learning", "neural network", "neuron", "training", "model", "classification", "regression", "transformer", "attention", "gradient descent", "loss function"]
        let computingTerms = ["computer", "algorithm", "data structure", "binary tree", "hash table", "stack", "queue", "cpu", "memory", "operating system", "network protocol", "database", "compiler", "software architecture"]
        let mathTerms = ["derivative", "integral", "function", "limit", "slope", "calculus", "trigonometry", "probability", "vector field", "matrix"]
        let dataTerms = ["dataset", "statistics", "distribution", "mean", "median", "variance", "correlation", "data pipeline", "data science"]

        if cellTerms.contains(where: { lower.contains($0) }) {
            spec.style = .cell
            spec.kind = .labelled
            if spec.center.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || spec.center == topic {
                spec.center = lower.contains("cell") ? topic : "Cell"
            }
        } else if atomTerms.contains(where: { lower.contains($0) }) {
            spec.style = .atom
            spec.kind = .labelled
        } else if moleculeTerms.contains(where: { lower.contains($0) }) {
            spec.style = .molecule
            spec.kind = .labelled
        } else if circuitTerms.contains(where: { lower.contains($0) }) {
            spec.style = .circuit
            spec.kind = .labelled
        } else if forceTerms.contains(where: { lower.contains($0) }) {
            spec.style = .force
            spec.kind = .labelled
        } else if mlTerms.contains(where: { lower.contains($0) }) {
            spec.style = .machineLearning
        } else if computingTerms.contains(where: { lower.contains($0) }) {
            spec.style = .computing
        } else if mathTerms.contains(where: { lower.contains($0) }) {
            spec.style = .math
        } else if dataTerms.contains(where: { lower.contains($0) }) {
            spec.style = .data
        } else if spec.style == .anatomy && !anatomyTerms.contains(where: { lower.contains($0) }) {
            spec.style = .general
        }

        // Physical drawing grammars are always labelled diagrams even if the model
        // accidentally says CONCEPT or PROCESS in the TYPE line.
        if [.cell, .atom, .molecule, .circuit, .force, .anatomy].contains(spec.style) {
            spec.kind = .labelled
        }

        // De-duplicate repeated labels while preserving order.
        var seen = Set<String>()
        spec.items = spec.items.filter { item in
            let key = item.label
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !key.isEmpty, !seen.contains(key) else { return false }
            seen.insert(key)
            return true
        }

        if spec.kind == .graph,
           spec.items.contains(where: { $0.value == nil }) {
            spec.kind = .concept
        }

        // Preserve the user's intended subject, not an obvious typo. The raw request is
        // retained in the topic lock for provenance while every visible/searchable
        // educational surface uses the canonical topic.
        let lock = NoviVisualTopicLock.make(topic)
        let canonical = lock.canonicalTopic
        let domain = NoviVisualHeuristics.domain(for: canonical)
        spec.title = canonical
        spec.lockedTopic = canonical
        spec.canonicalTopic = canonical
        spec.domain = domain
        spec.representation = NoviVisualHeuristics.representation(for: canonical, domain: domain)
        spec.detailLevel = .standard

        // Representation, not school subject, chooses the diagram grammar. This is the
        // universal routing layer that keeps ML/history/economics from falling into a
        // biology-shaped template simply because the old Style enum is limited.
        switch spec.representation {
        case .graph:
            spec.kind = .graph
        case .process, .sequence, .cycle, .timeline, .chemicalReaction:
            spec.kind = .process
        case .conceptMap, .hierarchy, .causalDiagram, .comparison:
            spec.kind = .concept
        case .labelledStructure, .crossSection, .architecture, .network, .molecularStructure, .forceDiagram, .circuit, .map:
            spec.kind = .labelled
        }

        if spec.style == .general || spec.style == .system {
            switch domain {
            case .machineLearning: spec.style = .machineLearning
            case .computerScience: spec.style = .computing
            case .mathematics: spec.style = .math
            case .statistics: spec.style = .data
            case .economics: spec.style = .economics
            case .history: spec.style = .timeline
            case .engineering: spec.style = .system
            default: break
            }
        }

        if spec.center.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            spec.center = topic
        }
        return spec
    }

    private static func fallbackSpec(
        topic: String,
        notebookContext: String
    ) -> NoviGeneratedVisualSpec {
        let lower = topic.lowercased()

        func item(_ label: String, _ detail: String) -> NoviGeneratedVisualSpec.Item {
            .init(label: label, detail: detail, value: nil)
        }
        func graphItem(_ label: String, _ detail: String, _ value: Double) -> NoviGeneratedVisualSpec.Item {
            .init(label: label, detail: detail, value: value)
        }

        if lower.contains("cell") || lower.contains("nucleus") || lower.contains("membrane") || lower.contains("cytoplasm") || lower.contains("mitochond") || lower.contains("ribosome") || lower.contains("golgi") || lower.contains("lysosome") || lower.contains("reticulum") || lower.contains("chromosome") {
            return .init(
                title: topic,
                subtitle: "Key structures and what they do.",
                kind: .labelled,
                style: .cell,
                center: "Cell",
                items: [
                    item("Nucleus", "Houses DNA and controls cell activities"),
                    item("Cell membrane", "Selectively controls entry and exit"),
                    item("Cytoplasm", "Fluid medium for cellular reactions"),
                    item("Ribosomes", "Build proteins from amino acids"),
                    item("Mitochondria", "Produce ATP during respiration"),
                    item("Rough ER", "Folds proteins for transport"),
                    item("Golgi apparatus", "Modifies and packages cell products"),
                    item("Lysosomes", "Digest and recycle cell material")
                ]
            )
        }

        if lower.contains("atom") || lower.contains("electron") || lower.contains("proton") {
            return .init(
                title: topic,
                subtitle: "The main parts of atomic structure.",
                kind: .labelled,
                style: .atom,
                center: "Atom",
                items: [
                    item("Nucleus", "Dense central region"),
                    item("Protons", "Positive nuclear charge"),
                    item("Neutrons", "Neutral nuclear particles"),
                    item("Electrons", "Negative particles around nucleus"),
                    item("Shells", "Allowed electron energy levels")
                ]
            )
        }

        if lower.contains("molecule") || lower.contains("bond") || lower.contains("covalent") || lower.contains("ionic") {
            return .init(
                title: topic,
                subtitle: "How atoms are connected in the structure.",
                kind: .labelled,
                style: .molecule,
                center: topic,
                items: [
                    item("Atoms", "Basic units in the molecule"),
                    item("Bonds", "Hold atoms together"),
                    item("Electrons", "Determine bonding behaviour"),
                    item("Geometry", "Controls three-dimensional shape"),
                    item("Polarity", "Uneven charge distribution")
                ]
            )
        }

        if lower.contains("circuit") || lower.contains("voltage") || lower.contains("current") || lower.contains("resistance") {
            return .init(
                title: topic,
                subtitle: "Core components and electrical relationships.",
                kind: .labelled,
                style: .circuit,
                center: "Circuit",
                items: [
                    item("Source", "Provides potential difference"),
                    item("Current", "Flow of electric charge"),
                    item("Resistor", "Opposes current flow"),
                    item("Load", "Uses electrical energy"),
                    item("Path", "Closed route for charge")
                ]
            )
        }

        if lower.contains("force") || lower.contains("vector") || lower.contains("free body") {
            return .init(
                title: topic,
                subtitle: "Forces acting on the object.",
                kind: .labelled,
                style: .force,
                center: "Object",
                items: [
                    item("Weight", "Acts downward due to gravity"),
                    item("Normal", "Surface force perpendicular outward"),
                    item("Applied", "External push or pull"),
                    item("Friction", "Opposes relative motion")
                ]
            )
        }

        if lower.contains("neural network") || lower.contains("deep learning") {
            return .init(
                title: topic,
                subtitle: "How information moves through the network.",
                kind: .labelled,
                style: .machineLearning,
                center: "Neural network",
                items: [
                    item("Input layer", "Receives the model features"),
                    item("Hidden layer", "Learns intermediate representations"),
                    item("Weights", "Scale signals between neurons"),
                    item("Activation", "Adds non-linear behavior"),
                    item("Output layer", "Produces the final prediction"),
                    item("Loss", "Measures prediction error")
                ]
            )
        }

        if lower.contains("gradient descent") {
            return .init(
                title: topic,
                subtitle: "How repeated updates move toward lower loss.",
                kind: .graph,
                style: .machineLearning,
                center: "Loss surface",
                items: [
                    graphItem("Start", "Initial parameters", 92),
                    graphItem("Gradient", "Direction of steepest increase", 78),
                    graphItem("Step", "Move opposite the gradient", 60),
                    graphItem("Update", "Parameters are adjusted", 42),
                    graphItem("Lower loss", "Error decreases over iterations", 22)
                ]
            )
        }

        if lower.contains("supply") && lower.contains("demand") {
            return .init(
                title: topic,
                subtitle: "Price and quantity meet at market equilibrium.",
                kind: .graph,
                style: .economics,
                center: "Market equilibrium",
                items: [
                    graphItem("Demand", "Quantity demanded falls as price rises", 82),
                    graphItem("Equilibrium", "Supply and demand intersect", 58),
                    graphItem("Supply", "Quantity supplied rises as price rises", 76),
                    graphItem("Price", "Vertical-axis market price", 48),
                    graphItem("Quantity", "Horizontal-axis market quantity", 66)
                ]
            )
        }

        if lower.contains("french revolution") {
            return .init(
                title: topic,
                subtitle: "Major stages of the French Revolution.",
                kind: .process,
                style: .timeline,
                center: "French Revolution",
                items: [
                    item("1789", "Estates-General and National Assembly"),
                    item("Bastille", "Paris uprising accelerates revolution"),
                    item("1791", "Constitutional monarchy established"),
                    item("1792", "Republic proclaimed"),
                    item("1793–94", "Reign of Terror"),
                    item("1799", "Napoleon seizes power")
                ]
            )
        }

        if lower.contains("machine learning") || lower.contains("classification") || lower.contains("regression") || lower.contains("transformer") {
            return .init(
                title: topic,
                subtitle: "How information moves through a learning system.",
                kind: .labelled,
                style: .machineLearning,
                center: "Model",
                items: [
                    item("Input data", "Examples supplied to the model"),
                    item("Features", "Useful signals extracted from data"),
                    item("Model", "Learns patterns from examples"),
                    item("Loss", "Measures prediction error"),
                    item("Optimizer", "Updates parameters to reduce loss"),
                    item("Prediction", "Output produced for new data")
                ]
            )
        }

        if lower.contains("algorithm") || lower.contains("computer") || lower.contains("data structure") || lower.contains("cpu") || lower.contains("memory") || lower.contains("database") || lower.contains("operating system") {
            return .init(
                title: topic,
                subtitle: "A clear map of the main computing parts and flow.",
                kind: .labelled,
                style: .computing,
                center: topic,
                items: [
                    item("Input", "Information entering the system"),
                    item("Processing", "Rules or operations transform data"),
                    item("State", "Information kept during execution"),
                    item("Decision", "Logic chooses the next action"),
                    item("Output", "Result produced by the system")
                ]
            )
        }

        if lower.contains("derivative") || lower.contains("integral") || lower.contains("function") || lower.contains("calculus") || lower.contains("probability") {
            return .init(
                title: topic,
                subtitle: "The key mathematical relationships at a glance.",
                kind: .concept,
                style: .math,
                center: topic,
                items: [
                    item("Definition", "Core mathematical meaning"),
                    item("Representation", "Equation, graph, or notation"),
                    item("Relationship", "How quantities change together"),
                    item("Interpretation", "What the result means"),
                    item("Example", "A simple worked application")
                ]
            )
        }

        let stopwords: Set<String> = [
            "this", "that", "with", "from", "have", "will", "into", "where",
            "when", "what", "which", "their", "there", "about", "because", "these",
            "those", "then", "than", "also", "only", "your", "current", "notes",
            "notebook", "page", "lecture", "student", "using", "used", "does", "make"
        ]
        var seen = Set<String>()
        let topicWords = Set(topic.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted))
        let contextTerms = notebookContext
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { word in
                word.count >= 4 && word.count <= 18 && !stopwords.contains(word) && !topicWords.contains(word)
            }
            .filter { word in
                guard !seen.contains(word) else { return false }
                seen.insert(word)
                return true
            }

        var labels = Array(contextTerms.prefix(6))
        if labels.count < 4 {
            labels.append(contentsOf: ["meaning", "components", "relationship", "example"])
        }
        labels = Array(labels.prefix(6))

        return .init(
            title: topic,
            subtitle: "A visual map built from the current study context.",
            kind: .concept,
            style: .general,
            center: topic,
            items: labels.map { word in
                let display = word.prefix(1).uppercased() + String(word.dropFirst())
                return item(display, "Key idea connected to this topic")
            }
        )
    }

    private static func qualityIssues(in spec: NoviGeneratedVisualSpec, topic: String) -> [String] {
        var issues: [String] = []
        let forbidden = Set(["core", "structure", "function", "application"])
        let labels = spec.items.map { $0.label.lowercased() }
        let lower = topic.lowercased()
        let cellTerms = ["cell", "nucleus", "nuclei", "membrane", "cytoplasm", "mitochond", "ribosome", "golgi", "lysosome", "reticulum", "chloroplast", "organelle", "vacuole", "chromosome"]
        let anatomyTerms = ["heart", "lung", "brain", "kidney", "stomach", "liver", "bone", "muscle", "artery", "vein", "body"]

        if Set(labels).isSuperset(of: forbidden) { issues.append("generic fallback") }
        let allowedRange: ClosedRange<Int>
        switch spec.detailLevel {
        case .simplified: allowedRange = 3...5
        case .standard: allowedRange = 5...8
        case .detailed: allowedRange = 7...10
        }
        if !allowedRange.contains(spec.items.count) { issues.append("component count") }
        if spec.items.contains(where: { $0.label.count > 28 || $0.detail.count > 80 }) { issues.append("label length") }
        if Set(labels).count != labels.count { issues.append("duplicate labels") }
        if spec.kind == .graph && spec.items.contains(where: { $0.value == nil }) { issues.append("graph data") }
        if [.cell, .atom, .molecule, .circuit, .force, .anatomy].contains(spec.style) && spec.kind != .labelled { issues.append("wrong grammar") }
        if cellTerms.contains(where: { lower.contains($0) }) && spec.style != .cell { issues.append("wrong cell style") }
        if spec.style == .anatomy && !anatomyTerms.contains(where: { lower.contains($0) }) { issues.append("irrelevant anatomy") }
        if spec.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append("missing title") }
        return issues
    }
}

struct NoviVisual2Canvas: View {
    let spec: NoviGeneratedVisualSpec

    private var displayItems: [NoviGeneratedVisualSpec.Item] {
        let maxCount: Int
        switch spec.detailLevel {
        case .simplified: maxCount = 4
        case .standard: maxCount = 7
        case .detailed: maxCount = 8
        }
        return Array(spec.items.prefix(maxCount))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 5) {
                Text(spec.title)
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.black.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.78)
                    .frame(maxWidth: .infinity)

                if !spec.subtitle.isEmpty {
                    Text(spec.subtitle)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(Color.black.opacity(0.56))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 2)

            Rectangle()
                .fill(Color.blue.opacity(0.16))
                .frame(height: 1)

            Group {
                switch spec.kind {
                case .labelled:
                    labelledDiagram
                case .process:
                    processDiagram
                case .graph:
                    graphDiagram
                case .concept:
                    conceptDiagram
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 22)
        .background(Color.white)
        .foregroundStyle(Color.black)
    }

    private var labelledDiagram: some View {
        GeometryReader { geo in
            ZStack {
                centralIllustration(size: geo.size)

                ForEach(Array(displayItems.enumerated()), id: \.element.id) { index, item in
                    let labelPoint = calloutPoint(index: index, count: displayItems.count, size: geo.size)
                    let isLeft = index.isMultiple(of: 2)
                    let anchor = anchorPoint(item: item, index: index, size: geo.size)
                    let edgeX = labelPoint.x + (isLeft ? geo.size.width * 0.085 : -geo.size.width * 0.085)

                    Path { path in
                        path.move(to: anchor)
                        path.addCurve(
                            to: CGPoint(x: edgeX, y: labelPoint.y),
                            control1: CGPoint(x: (anchor.x + edgeX) / 2, y: anchor.y),
                            control2: CGPoint(x: (anchor.x + edgeX) / 2, y: labelPoint.y)
                        )
                    }
                    .stroke(
                        Color.blue.opacity(0.34),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                    )

                    callout(item, isLeft: isLeft)
                        .frame(width: geo.size.width * 0.215)
                        .position(labelPoint)
                }
            }
        }
    }

    @ViewBuilder
    private func centralIllustration(size: CGSize) -> some View {
        switch spec.style {
        case .cell:
            NoviCellIllustration()
                .frame(width: size.width * 0.57, height: size.height * 0.75)
                .position(x: size.width / 2, y: size.height / 2)
        case .atom:
            NoviAtomIllustration()
                .frame(width: size.width * 0.54, height: size.height * 0.69)
                .position(x: size.width / 2, y: size.height / 2)
        case .molecule:
            NoviMoleculeIllustration(count: displayItems.count)
                .frame(width: size.width * 0.54, height: size.height * 0.66)
                .position(x: size.width / 2, y: size.height / 2)
        case .circuit:
            NoviCircuitIllustration()
                .frame(width: size.width * 0.55, height: size.height * 0.66)
                .position(x: size.width / 2, y: size.height / 2)
        case .force:
            NoviForceIllustration(center: spec.center)
                .frame(width: size.width * 0.49, height: size.height * 0.62)
                .position(x: size.width / 2, y: size.height / 2)
        case .anatomy:
            NoviAnatomyIllustration()
                .frame(width: size.width * 0.43, height: size.height * 0.68)
                .position(x: size.width / 2, y: size.height / 2)
        case .machineLearning, .computing, .math, .data:
            NoviSystemIllustration(center: spec.center, items: displayItems, representation: spec.representation)
                .frame(width: size.width * 0.56, height: size.height * 0.68)
                .position(x: size.width / 2, y: size.height / 2)
        default:
            NoviSystemIllustration(center: spec.center, items: displayItems, representation: spec.representation)
                .frame(width: size.width * 0.56, height: size.height * 0.69)
                .position(x: size.width / 2, y: size.height / 2)
        }
    }

    @ViewBuilder
    private func callout(_ item: NoviGeneratedVisualSpec.Item, isLeft: Bool) -> some View {
        let accent = accentColor(for: item.label)
        HStack(alignment: .top, spacing: 9) {
            Circle()
                .fill(accent)
                .frame(width: 11, height: 11)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.label)
                    .font(.system(size: 16.5, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.90))
                    .lineLimit(2)
                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(Color.black.opacity(0.62))
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.98), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(accent.opacity(0.30), lineWidth: 1.2)
        )
        .shadow(color: Color.black.opacity(0.045), radius: 5, y: 2)
    }

    private func accentColor(for label: String) -> Color {
        let lower = label.lowercased()
        if lower.contains("nucleus") || lower.contains("nucleol") { return .purple }
        if lower.contains("ribosome") { return .pink }
        if lower.contains("mitochond") { return .orange }
        if lower.contains("lysosome") || lower.contains("vesicle") { return .yellow }
        if lower.contains("membrane") { return .blue }
        if lower.contains("cytoplasm") { return .cyan }
        if lower.contains("reticulum") || lower == "er" || lower.contains(" er") { return .green }
        if lower.contains("golgi") { return .indigo }
        if lower.contains("input") { return .blue }
        if lower.contains("output") || lower.contains("prediction") { return .green }
        if lower.contains("loss") || lower.contains("error") { return .orange }
        return .blue
    }

    private func calloutPoint(index: Int, count: Int, size: CGSize) -> CGPoint {
        let left = index.isMultiple(of: 2)
        let row = index / 2
        let leftCount = (count + 1) / 2
        let rightCount = count / 2
        let rowsOnSide = max(1, left ? leftCount : rightCount)
        let y = size.height * CGFloat(row + 1) / CGFloat(rowsOnSide + 1)
        return CGPoint(
            x: size.width * (left ? 0.115 : 0.885),
            y: max(size.height * 0.13, min(size.height * 0.87, y))
        )
    }

    private func anchorPoint(item: NoviGeneratedVisualSpec.Item, index: Int, size: CGSize) -> CGPoint {
        if spec.style == .cell {
            return cellAnchor(label: item.label, fallbackIndex: index, size: size)
        }

        let angle = (Double(index) / Double(max(displayItems.count, 1))) * Double.pi * 2 - Double.pi / 2
        return CGPoint(
            x: size.width / 2 + CGFloat(cos(angle)) * size.width * 0.16,
            y: size.height / 2 + CGFloat(sin(angle)) * size.height * 0.22
        )
    }

    private func cellAnchor(label: String, fallbackIndex: Int, size: CGSize) -> CGPoint {
        let lower = label.lowercased()
        let x: CGFloat
        let y: CGFloat

        if lower.contains("nucleus") || lower.contains("nucleol") {
            x = 0.49; y = 0.45
        } else if lower.contains("membrane") {
            x = 0.72; y = 0.50
        } else if lower.contains("cytoplasm") {
            x = 0.58; y = 0.61
        } else if lower.contains("mitochond") {
            x = 0.66; y = 0.70
        } else if lower.contains("ribosome") {
            x = 0.38; y = 0.38
        } else if lower.contains("golgi") {
            x = 0.66; y = 0.76
        } else if lower.contains("lysosome") || lower.contains("vesicle") {
            x = 0.78; y = 0.47
        } else if lower.contains("reticulum") || lower == "er" || lower.contains(" er") {
            x = 0.39; y = 0.58
        } else if lower.contains("centriole") {
            x = 0.45; y = 0.81
        } else {
            let presets: [(CGFloat, CGFloat)] = [
                (0.40, 0.34), (0.60, 0.34), (0.39, 0.55), (0.62, 0.55),
                (0.42, 0.73), (0.62, 0.73), (0.50, 0.28), (0.50, 0.82)
            ]
            let p = presets[fallbackIndex % presets.count]
            x = p.0; y = p.1
        }
        return CGPoint(x: size.width * x, y: size.height * y)
    }

    private var processDiagram: some View {
        GeometryReader { geo in
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.08))
                    path.addLine(to: CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.92))
                }
                .stroke(Color.blue.opacity(0.22), style: StrokeStyle(lineWidth: 3, lineCap: .round))

                ForEach(Array(displayItems.enumerated()), id: \.element.id) { index, item in
                    let y = geo.size.height * CGFloat(index + 1) / CGFloat(displayItems.count + 1)
                    let left = index.isMultiple(of: 2)
                    let x = geo.size.width * (left ? 0.29 : 0.71)

                    Circle()
                        .fill(Color.blue.opacity(0.88))
                        .frame(width: 24, height: 24)
                        .overlay(Text("\(index + 1)").font(.caption2.bold()).foregroundStyle(.white))
                        .position(x: geo.size.width / 2, y: y)

                    VStack(alignment: left ? .trailing : .leading, spacing: 2) {
                        Text(item.label)
                            .font(.system(size: 16, weight: .semibold))
                        if !item.detail.isEmpty {
                            Text(item.detail)
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(Color.black.opacity(0.54))
                                .lineLimit(2)
                        }
                    }
                    .multilineTextAlignment(left ? .trailing : .leading)
                    .frame(width: geo.size.width * 0.30, alignment: left ? .trailing : .leading)
                    .position(x: x, y: y)
                }
            }
        }
    }

    private var graphDiagram: some View {
        GeometryReader { geo in
            let validItems = Array(displayItems.filter { $0.value != nil }.prefix(6))
            let chart = CGRect(
                x: geo.size.width * 0.10,
                y: geo.size.height * 0.08,
                width: geo.size.width * 0.82,
                height: geo.size.height * 0.72
            )

            ZStack {
                ForEach(1..<5, id: \.self) { row in
                    let y = chart.maxY - chart.height * CGFloat(row) / 5
                    Path { path in
                        path.move(to: CGPoint(x: chart.minX, y: y))
                        path.addLine(to: CGPoint(x: chart.maxX, y: y))
                    }
                    .stroke(Color.black.opacity(0.07), lineWidth: 1)
                }

                Path { path in
                    path.move(to: CGPoint(x: chart.minX, y: chart.minY))
                    path.addLine(to: CGPoint(x: chart.minX, y: chart.maxY))
                    path.addLine(to: CGPoint(x: chart.maxX, y: chart.maxY))
                }
                .stroke(Color.black.opacity(0.56), lineWidth: 2)

                if validItems.count >= 2 {
                    Path { path in
                        for index in validItems.indices {
                            let p = graphPoint(index: index, items: validItems, chart: chart)
                            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                    }
                    .stroke(Color.blue, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))

                    ForEach(Array(validItems.enumerated()), id: \.element.id) { index, item in
                        let p = graphPoint(index: index, items: validItems, chart: chart)
                        Circle().fill(Color.blue).frame(width: 11, height: 11).position(p)
                        Text(item.label)
                            .font(.system(size: 11, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .frame(width: max(66, chart.width / CGFloat(max(validItems.count, 1))))
                            .position(x: p.x, y: chart.maxY + 30)
                    }
                }
            }
        }
    }

    private func graphPoint(index: Int, items: [NoviGeneratedVisualSpec.Item], chart: CGRect) -> CGPoint {
        let fractionX = items.count <= 1 ? 0.5 : CGFloat(index) / CGFloat(items.count - 1)
        let value = CGFloat(max(0, min(100, items[index].value ?? 0)))
        return CGPoint(
            x: chart.minX + chart.width * fractionX,
            y: chart.maxY - chart.height * value / 100
        )
    }

    private var conceptDiagram: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.blue.opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.blue.opacity(0.28), lineWidth: 1.5)
                    )
                    .frame(width: geo.size.width * 0.28, height: 72)
                    .overlay(
                        Text(spec.center)
                            .font(.system(size: 17, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .padding(7)
                    )
                    .position(x: geo.size.width / 2, y: geo.size.height * 0.18)

                ForEach(Array(displayItems.enumerated()), id: \.element.id) { index, item in
                    let p = conceptPoint(index: index, count: displayItems.count, size: geo.size)
                    Path { path in
                        path.move(to: CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.24))
                        path.addLine(to: p)
                    }
                    .stroke(Color.blue.opacity(0.18), lineWidth: 1.3)

                    VStack(spacing: 3) {
                        NoviVisualComponentIcon(label: item.label)
                            .frame(width: 28, height: 28)
                        Text(item.label)
                            .font(.system(size: 14, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        if !item.detail.isEmpty {
                            Text(item.detail)
                                .font(.system(size: 10.5, weight: .regular))
                                .foregroundStyle(Color.black.opacity(0.50))
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        }
                    }
                    .frame(width: geo.size.width * 0.25)
                    .position(p)
                }
            }
        }
    }

    private func conceptPoint(index: Int, count: Int, size: CGSize) -> CGPoint {
        let angle = (Double(index) / Double(max(count, 1))) * Double.pi * 2 - Double.pi / 2
        return CGPoint(
            x: size.width / 2 + CGFloat(cos(angle)) * size.width * 0.31,
            y: size.height * 0.57 + CGFloat(sin(angle)) * size.height * 0.25
        )
    }
}

private struct NoviVisualComponentIcon: View {
    let label: String

    private var normalized: String { label.lowercased() }

    private var palette: (Color, Color) {
        if normalized.contains("nucleus") || normalized.contains("nucleol") { return (.purple, .indigo) }
        if normalized.contains("mitochond") { return (.orange, .red) }
        if normalized.contains("golgi") { return (.green, .teal) }
        if normalized.contains("lysosome") || normalized.contains("vesicle") { return (.pink, .purple) }
        if normalized.contains("ribosome") { return (.orange, .yellow) }
        if normalized.contains("membrane") || normalized.contains("cytoplasm") { return (.blue, .cyan) }
        if normalized.contains("reticulum") || normalized.contains(" er") || normalized == "er" { return (.blue, .indigo) }
        if normalized.contains("centriole") { return (.yellow, .orange) }
        return (.blue, .teal)
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [palette.0.opacity(0.24), palette.1.opacity(0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Circle().stroke(palette.0.opacity(0.45), lineWidth: 1)

            if normalized.contains("mitochond") {
                Capsule().stroke(palette.0, lineWidth: 3)
                    .frame(width: 25, height: 15)
                    .rotationEffect(.degrees(-18))
            } else if normalized.contains("ribosome") {
                HStack(spacing: 2) {
                    Circle().fill(palette.0).frame(width: 6, height: 6)
                    Circle().fill(palette.1).frame(width: 5, height: 5)
                    Circle().fill(palette.0.opacity(0.8)).frame(width: 4, height: 4)
                }
            } else if normalized.contains("golgi") {
                VStack(spacing: 2) {
                    Capsule().fill(palette.0).frame(width: 24, height: 4)
                    Capsule().fill(palette.0.opacity(0.8)).frame(width: 20, height: 4)
                    Capsule().fill(palette.1.opacity(0.8)).frame(width: 16, height: 4)
                }
            } else if normalized.contains("membrane") {
                VStack(spacing: 3) {
                    Capsule().fill(palette.0).frame(width: 26, height: 4)
                    Capsule().fill(palette.1).frame(width: 26, height: 4)
                }
            } else if normalized.contains("centriole") {
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2).fill(palette.0)
                        .frame(width: 7, height: 23).rotationEffect(.degrees(25))
                    RoundedRectangle(cornerRadius: 2).fill(palette.1)
                        .frame(width: 7, height: 23).rotationEffect(.degrees(-25))
                }
            } else {
                Circle().fill(palette.0.opacity(0.72))
                    .frame(width: 18, height: 18)
                    .overlay(Circle().stroke(Color.white.opacity(0.7), lineWidth: 2))
            }
        }
    }
}

private struct NoviCellIllustration: View {
    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Cell boundary + cytoplasm
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: [Color.cyan.opacity(0.16), Color.blue.opacity(0.10)],
                            center: .center,
                            startRadius: 4,
                            endRadius: geo.size.width * 0.55
                        )
                    )
                    .overlay(
                        Ellipse()
                            .stroke(Color.blue.opacity(0.70), lineWidth: 5)
                    )

                // Nucleus
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.purple.opacity(0.72), Color.indigo.opacity(0.40)],
                            center: .center,
                            startRadius: 3,
                            endRadius: geo.size.width * 0.18
                        )
                    )
                    .overlay(Circle().stroke(Color.indigo.opacity(0.75), lineWidth: 3))
                    .frame(width: geo.size.width * 0.34, height: geo.size.width * 0.34)
                    .position(x: geo.size.width * 0.47, y: geo.size.height * 0.42)

                Circle()
                    .fill(Color.purple.opacity(0.95))
                    .frame(width: geo.size.width * 0.105, height: geo.size.width * 0.105)
                    .position(x: geo.size.width * 0.47, y: geo.size.height * 0.42)

                // Rough ER around nucleus
                ForEach(0..<4, id: \.self) { index in
                    Capsule()
                        .fill(Color.blue.opacity(0.52))
                        .frame(width: geo.size.width * (0.34 - CGFloat(index) * 0.025), height: 13)
                        .rotationEffect(.degrees(index.isMultiple(of: 2) ? 8 : -8))
                        .position(
                            x: geo.size.width * 0.40,
                            y: geo.size.height * (0.56 + CGFloat(index) * 0.045)
                        )
                }

                // Ribosomes: small dots on rough ER + free ribosomes
                ForEach(0..<18, id: \.self) { index in
                    Circle()
                        .fill(Color.orange.opacity(0.88))
                        .frame(width: 6.5, height: 6.5)
                        .position(
                            x: geo.size.width * (0.24 + CGFloat(index % 6) * 0.065),
                            y: geo.size.height * (0.55 + CGFloat(index / 6) * 0.06)
                        )
                }

                // Smooth ER
                ForEach(0..<4, id: \.self) { index in
                    Capsule()
                        .fill(Color.cyan.opacity(0.42))
                        .overlay(Capsule().stroke(Color.blue.opacity(0.45), lineWidth: 1.2))
                        .frame(width: geo.size.width * 0.17, height: 12)
                        .rotationEffect(.degrees([-32.0, 22.0, -12.0, 35.0][index]))
                        .position(
                            x: geo.size.width * ([0.67, 0.72, 0.66, 0.74][index]),
                            y: geo.size.height * ([0.42, 0.47, 0.52, 0.56][index])
                        )
                }

                // Mitochondria
                ForEach(0..<3, id: \.self) { index in
                    ZStack {
                        Capsule()
                            .fill(Color.orange.opacity(0.84))
                            .overlay(Capsule().stroke(Color.deepOrangeFallback, lineWidth: 2))
                        HStack(spacing: 3) {
                            Capsule().fill(Color.yellow.opacity(0.72)).frame(width: 5)
                            Capsule().fill(Color.yellow.opacity(0.72)).frame(width: 5)
                            Capsule().fill(Color.yellow.opacity(0.72)).frame(width: 5)
                        }
                        .padding(.vertical, 5)
                    }
                    .frame(width: geo.size.width * 0.18, height: geo.size.height * 0.085)
                    .rotationEffect(.degrees([24.0, -22.0, 8.0][index]))
                    .position(
                        x: geo.size.width * ([0.73, 0.69, 0.30][index]),
                        y: geo.size.height * ([0.27, 0.69, 0.77][index])
                    )
                }

                // Golgi apparatus
                VStack(spacing: 4) {
                    Capsule().fill(Color.green.opacity(0.72)).frame(width: geo.size.width * 0.20, height: 12)
                    Capsule().fill(Color.green.opacity(0.66)).frame(width: geo.size.width * 0.18, height: 12)
                    Capsule().fill(Color.green.opacity(0.60)).frame(width: geo.size.width * 0.16, height: 12)
                    Capsule().fill(Color.green.opacity(0.54)).frame(width: geo.size.width * 0.14, height: 12)
                }
                .rotationEffect(.degrees(-10))
                .position(x: geo.size.width * 0.68, y: geo.size.height * 0.76)

                // Lysosomes / vesicles
                Circle()
                    .fill(Color.pink.opacity(0.78))
                    .overlay(Circle().stroke(Color.red.opacity(0.55), lineWidth: 1.5))
                    .frame(width: geo.size.width * 0.085, height: geo.size.width * 0.085)
                    .position(x: geo.size.width * 0.82, y: geo.size.height * 0.49)

                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(Color.purple.opacity(0.46))
                        .frame(width: 12, height: 12)
                        .position(
                            x: geo.size.width * (0.56 + CGFloat(index) * 0.07),
                            y: geo.size.height * (0.84 - CGFloat(index % 2) * 0.035)
                        )
                }

                // Centrioles
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.yellow.opacity(0.88))
                        .frame(width: 12, height: geo.size.height * 0.10)
                        .rotationEffect(.degrees(28))
                    RoundedRectangle(cornerRadius: 3).fill(Color.yellow.opacity(0.88))
                        .frame(width: 12, height: geo.size.height * 0.10)
                        .rotationEffect(.degrees(-28))
                }
                .position(x: geo.size.width * 0.44, y: geo.size.height * 0.82)

                // A few free ribosomes
                ForEach(0..<10, id: \.self) { index in
                    Circle()
                        .fill(Color.orange.opacity(0.72))
                        .frame(width: 5.5, height: 5.5)
                        .position(
                            x: geo.size.width * (0.20 + CGFloat((index * 17) % 64) / 100),
                            y: geo.size.height * (0.20 + CGFloat((index * 23) % 64) / 100)
                        )
                }
            }
        }
    }
}

private extension Color {
    static var deepOrangeFallback: Color { Color(red: 0.82, green: 0.34, blue: 0.06) }
}

private struct NoviAtomIllustration: View {
    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(
                    [-52.0, 0.0, 52.0],
                    id: \.self
                ) { angle in
                    Ellipse()
                        .stroke(
                            Color.blue.opacity(0.38),
                            lineWidth: 3
                        )
                        .frame(
                            width: geo.size.width * 0.84,
                            height: geo.size.height * 0.32
                        )
                        .rotationEffect(.degrees(angle))
                }

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.orange.opacity(0.88),
                                Color.red.opacity(0.72)
                            ],
                            center: .center,
                            startRadius: 2,
                            endRadius: 60
                        )
                    )
                    .frame(
                        width: min(
                            geo.size.width,
                            geo.size.height
                        ) * 0.24
                    )

                ForEach(0..<6, id: \.self) { index in
                    let angle = Double(index) / 6
                        * Double.pi * 2
                    Circle()
                        .fill(Color.black.opacity(0.55))
                        .frame(width: 15, height: 15)
                        .position(
                            x: geo.size.width / 2
                                + CGFloat(cos(angle))
                                    * geo.size.width * 0.36,
                            y: geo.size.height / 2
                                + CGFloat(sin(angle))
                                    * geo.size.height * 0.22
                        )
                }
            }
        }
    }
}

private struct NoviMoleculeIllustration: View {
    let count: Int

    var body: some View {
        GeometryReader { geo in
            let points: [CGPoint] = [
                CGPoint(x: 0.25, y: 0.48),
                CGPoint(x: 0.43, y: 0.30),
                CGPoint(x: 0.56, y: 0.54),
                CGPoint(x: 0.74, y: 0.35),
                CGPoint(x: 0.70, y: 0.70),
                CGPoint(x: 0.38, y: 0.73)
            ]

            ZStack {
                Path { path in
                    for index in 0..<min(
                        points.count - 1,
                        max(2, count - 1)
                    ) {
                        let a = points[index]
                        let b = points[index + 1]
                        path.move(
                            to: CGPoint(
                                x: a.x * geo.size.width,
                                y: a.y * geo.size.height
                            )
                        )
                        path.addLine(
                            to: CGPoint(
                                x: b.x * geo.size.width,
                                y: b.y * geo.size.height
                            )
                        )
                    }
                }
                .stroke(
                    Color.secondary.opacity(0.55),
                    lineWidth: 6
                )

                ForEach(
                    0..<min(points.count, max(3, count)),
                    id: \.self
                ) { index in
                    Circle()
                        .fill(
                            [
                                Color.blue,
                                Color.orange,
                                Color.teal,
                                Color.purple,
                                Color.cyan,
                                Color.indigo
                            ][index % 6]
                            .opacity(0.82)
                        )
                        .frame(
                            width: geo.size.width * 0.15,
                            height: geo.size.width * 0.15
                        )
                        .position(
                            x: points[index].x
                                * geo.size.width,
                            y: points[index].y
                                * geo.size.height
                        )
                }
            }
        }
    }
}

private struct NoviCircuitIllustration: View {
    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 20)
                    .stroke(
                        Color.blue.opacity(0.60),
                        lineWidth: 5
                    )
                    .padding(
                        .horizontal,
                        geo.size.width * 0.11
                    )
                    .padding(
                        .vertical,
                        geo.size.height * 0.18
                    )

                Image(systemName: "battery.100percent")
                    .font(.system(size: 46))
                    .foregroundStyle(Color.blue.opacity(0.78))
                    .position(
                        x: geo.size.width * 0.20,
                        y: geo.size.height * 0.50
                    )

                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(Color.orange.opacity(0.92))
                    .position(
                        x: geo.size.width * 0.80,
                        y: geo.size.height * 0.50
                    )

                Text("R")
                    .font(.title.bold())
                    .foregroundStyle(Color.black.opacity(0.82))
                    .padding(10)
                    .background(
                        Color.blue.opacity(0.10),
                        in: RoundedRectangle(
                            cornerRadius: 8
                        )
                    )
                    .position(
                        x: geo.size.width * 0.50,
                        y: geo.size.height * 0.24
                    )

                Image(systemName: "switch.2")
                    .font(.system(size: 36))
                    .foregroundStyle(Color.blue.opacity(0.78))
                    .position(
                        x: geo.size.width * 0.50,
                        y: geo.size.height * 0.76
                    )
            }
        }
    }
}

private struct NoviForceIllustration: View {
    let center: String

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 18)
                    .fill(Color.blue.opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18)
                            .stroke(
                                Color.blue.opacity(0.55),
                                lineWidth: 3
                            )
                    )
                    .frame(
                        width: geo.size.width * 0.34,
                        height: geo.size.height * 0.26
                    )

                Text(center)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .frame(
                        width: geo.size.width * 0.28
                    )

                NoviForceArrow(
                    rotation: 0,
                    position: CGPoint(
                        x: geo.size.width * 0.76,
                        y: geo.size.height * 0.50
                    )
                )
                NoviForceArrow(
                    rotation: 180,
                    position: CGPoint(
                        x: geo.size.width * 0.24,
                        y: geo.size.height * 0.50
                    )
                )
                NoviForceArrow(
                    rotation: -90,
                    position: CGPoint(
                        x: geo.size.width * 0.50,
                        y: geo.size.height * 0.20
                    )
                )
                NoviForceArrow(
                    rotation: 90,
                    position: CGPoint(
                        x: geo.size.width * 0.50,
                        y: geo.size.height * 0.80
                    )
                )
            }
        }
    }
}

private struct NoviForceArrow: View {
    let rotation: Double
    let position: CGPoint

    var body: some View {
        Image(systemName: "arrow.right")
            .font(.system(size: 50, weight: .bold))
            .foregroundStyle(Color.blue.opacity(0.78))
            .rotationEffect(.degrees(rotation))
            .position(position)
    }
}

private struct NoviAnatomyIllustration: View {
    var body: some View {
        ZStack {
            Image(systemName: "figure.stand")
                .resizable()
                .scaledToFit()
                .foregroundStyle(
                    LinearGradient(
                        colors: [
                            Color.blue.opacity(0.80),
                            Color.cyan.opacity(0.55)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .padding(8)

            VStack(spacing: 26) {
                Circle()
                    .fill(Color.red.opacity(0.75))
                    .frame(width: 18, height: 18)
                Circle()
                    .fill(Color.black.opacity(0.18))
                    .frame(width: 22, height: 22)
                Circle()
                    .fill(Color.green.opacity(0.72))
                    .frame(width: 20, height: 20)
            }
            .offset(y: -12)
        }
    }
}

private struct NoviSystemIllustration: View {
    let center: String
    let items: [NoviGeneratedVisualSpec.Item]
    let representation: NoviVisualRepresentation

    var body: some View {
        GeometryReader { geo in
            Group {
                switch representation {
                case .network:
                    network(size: geo.size)
                case .architecture:
                    architecture(size: geo.size)
                case .hierarchy:
                    hierarchy(size: geo.size)
                default:
                    radial(size: geo.size)
                }
            }
        }
    }

    private func network(size: CGSize) -> some View {
        let inputY: [CGFloat] = [0.26, 0.50, 0.74]
        let hiddenY: [CGFloat] = [0.20, 0.40, 0.60, 0.80]
        let outputY: [CGFloat] = [0.36, 0.64]

        return ZStack {
            ForEach(inputY.indices, id: \.self) { i in
                ForEach(hiddenY.indices, id: \.self) { j in
                    Path { path in
                        path.move(to: CGPoint(x: size.width * 0.20, y: size.height * inputY[i]))
                        path.addLine(to: CGPoint(x: size.width * 0.50, y: size.height * hiddenY[j]))
                    }
                    .stroke(Color.blue.opacity(0.14), lineWidth: 1.2)
                }
            }

            ForEach(hiddenY.indices, id: \.self) { i in
                ForEach(outputY.indices, id: \.self) { j in
                    Path { path in
                        path.move(to: CGPoint(x: size.width * 0.50, y: size.height * hiddenY[i]))
                        path.addLine(to: CGPoint(x: size.width * 0.80, y: size.height * outputY[j]))
                    }
                    .stroke(Color.blue.opacity(0.18), lineWidth: 1.2)
                }
            }

            ForEach(inputY.indices, id: \.self) { i in
                Circle()
                    .fill(Color.cyan.opacity(0.85))
                    .overlay(Circle().stroke(Color.blue.opacity(0.35), lineWidth: 1))
                    .frame(width: 28, height: 28)
                    .position(x: size.width * 0.20, y: size.height * inputY[i])
            }
            ForEach(hiddenY.indices, id: \.self) { i in
                Circle()
                    .fill(Color.blue.opacity(0.82))
                    .frame(width: 31, height: 31)
                    .position(x: size.width * 0.50, y: size.height * hiddenY[i])
            }
            ForEach(outputY.indices, id: \.self) { i in
                Circle()
                    .fill(Color.indigo.opacity(0.80))
                    .frame(width: 29, height: 29)
                    .position(x: size.width * 0.80, y: size.height * outputY[i])
            }

            Text("Input")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.black.opacity(0.60))
                .position(x: size.width * 0.20, y: size.height * 0.08)
            Text("Hidden")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.black.opacity(0.60))
                .position(x: size.width * 0.50, y: size.height * 0.08)
            Text("Output")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.black.opacity(0.60))
                .position(x: size.width * 0.80, y: size.height * 0.08)
        }
    }

    private func architecture(size: CGSize) -> some View {
        let shown = Array(items.prefix(4))
        return ZStack {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                let y = size.height * CGFloat(index + 1) / CGFloat(shown.count + 1)
                if index < shown.count - 1 {
                    Path { path in
                        path.move(to: CGPoint(x: size.width / 2, y: y + 28))
                        let nextY = size.height * CGFloat(index + 2) / CGFloat(shown.count + 1)
                        path.addLine(to: CGPoint(x: size.width / 2, y: nextY - 28))
                    }
                    .stroke(Color.blue.opacity(0.30), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }

                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(index == 0 ? Color.blue.opacity(0.12) : Color.black.opacity(0.035))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.blue.opacity(index == 0 ? 0.34 : 0.18), lineWidth: 1.2)
                    )
                    .frame(width: size.width * 0.62, height: 54)
                    .overlay(
                        Text(item.label)
                            .font(.system(size: 14.5, weight: .semibold))
                            .lineLimit(1)
                    )
                    .position(x: size.width / 2, y: y)
            }
        }
    }

    private func hierarchy(size: CGSize) -> some View {
        let children = Array(items.prefix(4))
        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.blue.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.blue.opacity(0.28), lineWidth: 1.3))
                .frame(width: size.width * 0.42, height: 54)
                .overlay(
                    Text(center)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(5)
                )
                .position(x: size.width / 2, y: size.height * 0.25)

            ForEach(Array(children.enumerated()), id: \.element.id) { index, item in
                let fraction = CGFloat(index + 1) / CGFloat(children.count + 1)
                let x = size.width * (0.12 + 0.76 * fraction)
                Path { path in
                    path.move(to: CGPoint(x: size.width / 2, y: size.height * 0.32))
                    path.addLine(to: CGPoint(x: x, y: size.height * 0.66))
                }
                .stroke(Color.blue.opacity(0.20), lineWidth: 1.4)

                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.blue.opacity(0.28), lineWidth: 1.3))
                    .frame(width: 60, height: 60)
                    .overlay(
                        Text(item.label)
                            .font(.system(size: 11.5, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(5)
                    )
                    .position(x: x, y: size.height * 0.72)
            }
        }
    }

    private func radial(size: CGSize) -> some View {
        let shown = Array(items.prefix(6))
        return ZStack {
            Circle()
                .fill(Color.blue.opacity(0.09))
                .overlay(Circle().stroke(Color.blue.opacity(0.30), lineWidth: 1.5))
                .frame(width: min(size.width, size.height) * 0.36)
                .overlay(
                    Text(center)
                        .font(.system(size: 16, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(8)
                )
                .position(x: size.width / 2, y: size.height / 2)

            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                let angle = (Double(index) / Double(max(shown.count, 1))) * Double.pi * 2 - Double.pi / 2
                let x = size.width / 2 + CGFloat(cos(angle)) * size.width * 0.34
                let y = size.height / 2 + CGFloat(sin(angle)) * size.height * 0.34

                Path { path in
                    path.move(to: CGPoint(x: size.width / 2, y: size.height / 2))
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                .stroke(Color.blue.opacity(0.17), lineWidth: 1.2)

                Circle()
                    .fill([Color.blue, Color.cyan, Color.indigo, Color.teal, Color.purple, Color.blue][index % 6].opacity(0.70))
                    .frame(width: 28, height: 28)
                    .position(x: x, y: y)
            }
        }
    }
}


private struct NoviVisualStudioResponseCard: View {
    let title: String
    let icon: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.blue)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(14)
        .background(Color.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.blue.opacity(0.12), lineWidth: 1)
        )
    }
}

private struct NoviVisualDomainBadge: View {
    let domain: NoviVisualDomain

    private var label: String {
        switch domain {
        case .biology: return "Biology"
        case .chemistry: return "Chemistry"
        case .physics: return "Physics"
        case .mathematics: return "Math"
        case .statistics: return "Statistics"
        case .computerScience: return "Computer Science"
        case .machineLearning: return "Machine Learning"
        case .economics: return "Economics"
        case .history: return "History"
        case .geography: return "Geography"
        case .engineering: return "Engineering"
        case .anatomy: return "Anatomy"
        case .general: return "Study Visual"
        }
    }

    private var icon: String {
        switch domain {
        case .biology, .anatomy: return "leaf.fill"
        case .chemistry: return "flask.fill"
        case .physics: return "atom"
        case .mathematics, .statistics: return "function"
        case .computerScience, .machineLearning: return "cpu.fill"
        case .economics: return "chart.line.uptrend.xyaxis"
        case .history: return "clock.fill"
        case .geography: return "globe.europe.africa.fill"
        case .engineering: return "gearshape.fill"
        case .general: return "sparkles"
        }
    }

    var body: some View {
        Label(label, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.green)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.green.opacity(0.10), in: Capsule())
    }
}

private struct NoviVisualInternetResultCard: View {
    let result: NoviInternetVisual
    let isAdded: Bool
    let isDisabled: Bool
    let destinationName: String
    let onAdd: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            AsyncImage(url: result.previewURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                case .failure:
                    ZStack {
                        Color(uiColor: .tertiarySystemGroupedBackground)
                        Image(systemName: "photo")
                            .font(.title)
                            .foregroundStyle(.secondary)
                    }
                default:
                    ZStack {
                        Color(uiColor: .tertiarySystemGroupedBackground)
                        ProgressView()
                    }
                }
            }
            .frame(width: 300, height: 190)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            Text(result.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)

            HStack(spacing: 5) {
                Text(result.provider)
                if let license = result.license, !license.isEmpty {
                    Text("· \(license)")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            HStack {
                Link("Source", destination: result.sourceURL)
                    .font(.caption)
                Spacer()
                Button(isAdded ? "Added" : destinationName, systemImage: isAdded ? "checkmark" : "plus") {
                    onAdd()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isDisabled)
            }
        }
        .padding(12)
        .frame(width: 324)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.black.opacity(0.06), lineWidth: 1)
        )
    }
}

private struct NoviVisualFormatMiniature: View {
    let kind: NoviGeneratedVisualSpec.Kind

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.blue.opacity(0.06))
            switch kind {
            case .labelled:
                HStack(spacing: 6) {
                    VStack(spacing: 5) {
                        Capsule().fill(Color.blue.opacity(0.75)).frame(width: 24, height: 7)
                        Capsule().fill(Color.purple.opacity(0.65)).frame(width: 24, height: 7)
                    }
                    Circle().fill(Color.orange.opacity(0.75)).frame(width: 23, height: 23)
                    VStack(spacing: 5) {
                        Capsule().fill(Color.green.opacity(0.75)).frame(width: 24, height: 7)
                        Capsule().fill(Color.cyan.opacity(0.75)).frame(width: 24, height: 7)
                    }
                }
            case .process:
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle().fill([Color.blue, .cyan, .green][index]).frame(width: 13, height: 13)
                        if index < 2 { Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.secondary) }
                    }
                }
            case .graph:
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(.blue)
            case .concept:
                ZStack {
                    Circle().fill(Color.orange.opacity(0.75)).frame(width: 14, height: 14)
                    ForEach(0..<4, id: \.self) { index in
                        let angle = Double(index) * .pi / 2
                        Circle()
                            .fill([Color.blue, .purple, .green, .pink][index])
                            .frame(width: 11, height: 11)
                            .offset(x: CGFloat(cos(angle)) * 26, y: CGFloat(sin(angle)) * 17)
                    }
                }
            }
        }
    }
}

struct NoviGeneratedVisualSheet: View {
    @EnvironmentObject var store: NoviStore
    @Environment(\.dismiss) private var dismiss

    let bookID: UUID
    let pageID: UUID
    var initialRequest: NoviSmartVisualRequest? = nil

    @State private var topic = ""
    @State private var generated: NoviGeneratedVisualSpec?
    @State private var isGenerating = false
    @State private var status = ""
    @State private var errorMessage = ""
    @State private var saved = false
    @State private var isAddingVisual = false
    @State private var savedInternetVisualID: UUID? = nil
    @State private var saveConfirmation = ""
    @State private var choosingAnotherConcept = false
    @State private var internetResults: [NoviInternetVisual] = []
    @State private var isSearching = false
    @State private var detailLevel: NoviVisualDetailLevel = .detailed
    @State private var smartExplanation = ""
    @State private var smartQuiz = ""
    @State private var selectedKindOverride: NoviGeneratedVisualSpec.Kind? = nil

    private var currentPageContext: String {
        guard let book = store.notebook(bookID),
              let page = book.pages.first(where: { $0.id == pageID }) else {
            return ""
        }

        let pieces = [
            page.aiText,
            page.notes,
            page.aiNote?.plainText
        ]
        .compactMap { $0 }
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }

        return pieces.joined(separator: "\n\n")
    }

    private func combinedVisualContext(fullNotebookContext: String) -> String {
        let page = currentPageContext.trimmingCharacters(in: .whitespacesAndNewlines)
        let book = fullNotebookContext.trimmingCharacters(in: .whitespacesAndNewlines)

        if page.isEmpty { return representativeVisualExcerpt(book, limit: 7_600) }
        if book.isEmpty { return "CURRENT PAGE:\n\(page)" }

        return "CURRENT PAGE (read as a whole):\n\(representativeVisualExcerpt(page, limit: 4_400))\n\nREST OF NOTEBOOK CONTEXT:\n\(representativeVisualExcerpt(book, limit: 4_200))"
    }

    private func representativeVisualExcerpt(_ raw: String, limit: Int) -> String {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > limit else { return clean }
        let head = limit / 2
        let tail = limit - head
        return String(clean.prefix(head)) + "\n…\n" + String(clean.suffix(tail))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    visualStudioHeader
                    visualStudioTopicAndActions
                    visualStudioStatus
                    visualStudioContent
                    visualStudioFooter
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
            .task { await prepareInitialState() }
        }
    }

    private var visualStudioHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.blue.opacity(0.10))
                Image(systemName: "sparkles")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.blue)
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 2) {
                Text("Generate Visual")
                    .font(.system(size: 24, weight: .bold))
                Text("Find a strong visual for the exact topic you are studying")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
    }

    private var visualStudioTopicAndActions: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                if choosingAnotherConcept {
                    TextField("What should Novi visualise?", text: $topic)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3.weight(.semibold))
                } else {
                    Text(topic.isEmpty ? "Novi is reading this notebook…" : "A visual would help: \(topic)")
                        .font(.system(size: 23, weight: .bold))
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                if initialRequest == nil {
                    Button {
                        choosingAnotherConcept.toggle()
                    } label: {
                        Label(choosingAnotherConcept ? "Use topic" : "Change topic", systemImage: choosingAnotherConcept ? "checkmark" : "pencil")
                    }
                    .buttonStyle(.bordered)
                } else {
                    Label("Topic locked", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button { generateFromInternet() } label: {
                    Label((isSearching || isAddingVisual) ? "Generating…" : "Generate", systemImage: "sparkles")
                        .frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .disabled(topic.isEmpty || isSearching || isGenerating || isAddingVisual)

                Spacer()

                if initialRequest != nil {
                    Button {
                        smartExplanation = "This Smart Visual keeps its locked topic, source, and revision history."
                        smartQuiz = ""
                    } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private var visualStudioStatus: some View {
        if !status.isEmpty || !errorMessage.isEmpty || !smartExplanation.isEmpty || !smartQuiz.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !status.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(status).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if !errorMessage.isEmpty {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
                if !smartExplanation.isEmpty {
                    NoviVisualStudioResponseCard(title: "Explain", icon: "lightbulb.fill", text: smartExplanation)
                }
                if !smartQuiz.isEmpty {
                    NoviVisualStudioResponseCard(title: "Quick quiz", icon: "questionmark.bubble.fill", text: smartQuiz)
                }
            }
        }
    }

    @ViewBuilder
    private var visualStudioContent: some View {
        if let generated {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(generated.title)
                            .font(.system(size: 25, weight: .bold))
                        if !generated.subtitle.isEmpty {
                            Text(generated.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    NoviVisualDomainBadge(domain: generated.domain)
                    Menu {
                        Button("Regenerate", systemImage: "arrow.clockwise") { generate(detailLevel: generated.detailLevel, forcedKind: selectedKindOverride) }
                        Button("Simplify", systemImage: "list.bullet") { generate(detailLevel: .simplified, forcedKind: selectedKindOverride) }
                        Button("More detail", systemImage: "magnifyingglass") { generate(detailLevel: .detailed, forcedKind: selectedKindOverride) }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 34, height: 34)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                NoviVisual2Canvas(spec: generated)
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.black.opacity(0.07), lineWidth: 1)
                    )
            }
            .padding(18)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: Color.black.opacity(0.08), radius: 18, y: 7)
        } else if !internetResults.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Best web visuals")
                        .font(.title3.bold())
                    Spacer()
                    Text("\(internetResults.count) distinct results")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(internetResults) { result in
                            NoviVisualInternetResultCard(
                                result: result,
                                isAdded: savedInternetVisualID == result.id,
                                isDisabled: savedInternetVisualID != nil || isAddingVisual,
                                destinationName: store.notebook(bookID)?.effectiveKind == .whiteboard ? "Add to Whiteboard" : "Add to Page",
                                onAdd: { addInternetVisual(result) }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else {
            VStack(spacing: 16) {
                ZStack {
                    Circle().fill(Color.blue.opacity(0.10))
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.blue)
                }
                .frame(width: 76, height: 76)
                Text("Generate a study visual")
                    .font(.title2.bold())
                Text("Press Generate to search the web for strong visuals for this exact topic, then choose the one you want to add.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 620)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 70)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    @ViewBuilder
    private var visualStudioOtherFormats: some View {
        if let generated {
            VStack(alignment: .leading, spacing: 10) {
                Text("Other formats")
                    .font(.headline)
                HStack(spacing: 12) {
                    ForEach(alternativeKinds(for: generated.kind), id: \.self) { kind in
                        Button {
                            selectedKindOverride = kind
                            generate(detailLevel: generated.detailLevel, forcedKind: kind)
                        } label: {
                            HStack(spacing: 12) {
                                NoviVisualFormatMiniature(kind: kind)
                                    .frame(width: 86, height: 52)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(kind.rawValue)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(formatDescription(kind))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var visualStudioFooter: some View {
        HStack(spacing: 12) {
            Spacer()

            if !saveConfirmation.isEmpty {
                Label(saveConfirmation, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
            }

            if let generated {
                let destination = store.notebook(bookID)?.effectiveKind == .whiteboard ? "Add to Whiteboard" : "Add to Page"
                Button {
                    addVisual(generated)
                } label: {
                    Label(saved ? "Added" : destination, systemImage: saved ? "checkmark" : "plus")
                        .frame(minWidth: 138)
                }
                .buttonStyle(.borderedProminent)
                .disabled(saved || isAddingVisual)
            }
        }
        .padding(.top, 2)
    }

    private func alternativeKinds(for current: NoviGeneratedVisualSpec.Kind) -> [NoviGeneratedVisualSpec.Kind] {
        switch current {
        case .labelled: return [.concept, .process]
        case .process: return [.labelled, .concept]
        case .graph: return [.concept, .process]
        case .concept: return [.labelled, .process]
        }
    }

    private func formatDescription(_ kind: NoviGeneratedVisualSpec.Kind) -> String {
        switch kind {
        case .labelled: return "See the important parts in context"
        case .process: return "See how the idea unfolds step by step"
        case .graph: return "See a quantitative relationship"
        case .concept: return "See how the key ideas connect"
        }
    }

    private func prepareInitialState() async {
        if let request = initialRequest {
            topic = request.metadata.topicLock.requestedTopic
            choosingAnotherConcept = false
            switch request.action {
            case .makeMoreDetailed:
                detailLevel = .detailed
                generate(detailLevel: .detailed)
            case .simplify:
                detailLevel = .simplified
                generate(detailLevel: .simplified)
            case .regenerate:
                detailLevel = request.metadata.detailLevel
                generate(detailLevel: request.metadata.detailLevel)
            case .findBetterOnline:
                detailLevel = request.metadata.detailLevel
                searchInternet()
            case .explain:
                detailLevel = request.metadata.detailLevel
                await explainCurrentTopic()
            }
            return
        }
        await detectUsefulConcept()
    }

    private func explainCurrentTopic() async {
        guard !topic.isEmpty, NoviAI.isAvailable else { return }
        isGenerating = true
        status = "Explaining this visual…"
        defer { isGenerating = false; status = "" }
        do {
            let context = try await NoviAI.prepareNotebook(
                store: store,
                bookID: bookID,
                progress: { status = $0 }
            )
            smartExplanation = try await NoviAI.performResponse(
                instructions: "Explain the locked topic clearly for the student's current level. Keep the exact topic scope. Use concise connected prose and focus on what the visual is showing.",
                prompt: "LOCKED TOPIC: \(topic)\nNOTEBOOK CONTEXT:\n\(combinedVisualContext(fullNotebookContext: context))"
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func quizCurrentTopic() async {
        guard !topic.isEmpty, NoviAI.isAvailable else { return }
        isGenerating = true
        status = "Building a quick visual quiz…"
        smartQuiz = ""
        defer { isGenerating = false; status = "" }
        do {
            let context = try await NoviAI.prepareNotebook(
                store: store,
                bookID: bookID,
                progress: { status = $0 }
            )
            smartQuiz = try await NoviAI.performResponse(
                instructions: "Create exactly three concise study questions about the locked visual topic. Questions should test understanding of the relationships shown by the visual, not trivia. Return only the three numbered questions.",
                prompt: "LOCKED TOPIC: \(topic)\nNOTEBOOK CONTEXT:\n\(combinedVisualContext(fullNotebookContext: context))"
            )
            smartExplanation = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func detectUsefulConcept() async {
        guard topic.isEmpty, NoviAI.isAvailable else { return }
        isGenerating = true
        status = "Scanning this notebook…"
        errorMessage = ""
        defer { isGenerating = false; status = "" }

        let scan = await NoviNotebookContextScanner.scan(
            store: store,
            bookID: bookID,
            currentPageID: pageID,
            maximumDuration: 10,
            progress: { status = $0 }
        )
        guard scan.hasMeaningfulContent else {
            choosingAnotherConcept = true
            errorMessage = NoviNotebookContextScanner.emptyMessage
            return
        }

        do {
            let focusedContext = combinedVisualContext(fullNotebookContext: scan.context)
            let suggested = try await NoviGeneratedVisualEngine.suggestConcept(
                notebookContext: focusedContext,
                notebookName: store.notebook(bookID)?.name ?? "Current notebook"
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !suggested.isEmpty else {
                choosingAnotherConcept = true
                errorMessage = "Novi couldn’t identify a clear topic from this notebook. Describe what you want to visualise."
                return
            }
            topic = NoviVisualTopicNormalizer.normalize(suggested)
        } catch {
            choosingAnotherConcept = true
            errorMessage = "Novi couldn’t identify a clear topic from this notebook. Describe what you want to visualise."
        }
    }

    private func searchInternet() {
        let canonicalTopic = NoviVisualTopicNormalizer.normalize(topic)
        if canonicalTopic != topic { topic = canonicalTopic }
        NoviVisualSearchMetrics.shared.recordSearch(topic: canonicalTopic)
        isSearching = true
        generated = nil
        errorMessage = ""
        saveConfirmation = ""
        savedInternetVisualID = nil
        isAddingVisual = false
        status = "Searching the broad web and ranking the strongest visuals…"

        Task { @MainActor in
            defer { isSearching = false; status = "" }
            do {
                internetResults = try await NoviEducationalImageSearch.search(canonicalTopic)
                if internetResults.isEmpty {
                    errorMessage = "Novi searched the broad web but did not find a visual strong enough to recommend. Try a more specific phrase."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func generateFromInternet() {
        guard !topic.isEmpty, !isSearching, !isGenerating, !isAddingVisual else { return }
        let canonicalTopic = NoviVisualTopicNormalizer.normalize(topic)
        if canonicalTopic != topic { topic = canonicalTopic }
        NoviVisualSearchMetrics.shared.recordSearch(topic: canonicalTopic)
        isSearching = true
        generated = nil
        internetResults = []
        errorMessage = ""
        saveConfirmation = ""
        savedInternetVisualID = nil
        saved = false
        status = "Searching the broad web and ranking the strongest visuals…"

        Task { @MainActor in
            defer {
                isSearching = false
                status = ""
            }
            do {
                internetResults = try await NoviEducationalImageSearch.search(canonicalTopic)
                if internetResults.isEmpty {
                    errorMessage = "Novi searched the broad web but did not find a visual strong enough to recommend. Try changing the topic slightly."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func addInternetVisual(_ result: NoviInternetVisual) {
        guard !isAddingVisual, savedInternetVisualID == nil else { return }
        isAddingVisual = true
        Task { @MainActor in
            defer { isAddingVisual = false }
            do {
                try await insertInternetVisual(result)
            } catch {
                errorMessage = "The selected source image could not be added."
            }
        }
    }

    private func insertInternetVisual(_ result: NoviInternetVisual) async throws {
        let data = try await downloadInternetVisualData(result)
        let canonicalTopic = NoviVisualTopicNormalizer.normalize(topic)
        let domain = NoviVisualHeuristics.domain(for: canonicalTopic)
        let representation = NoviVisualHeuristics.representation(for: canonicalTopic, domain: domain)
        let metadata = NoviSmartVisualMetadata.internet(
            topic: canonicalTopic,
            domain: domain,
            representation: representation,
            title: result.title,
            provider: result.provider,
            sourcePageURL: result.sourceURL,
            imageURL: result.imageURL,
            creator: result.creator,
            license: result.license
        )
        let inserted: UUID?
        if store.notebook(bookID)?.effectiveKind == .whiteboard {
            inserted = store.addGeneratedVisualToWhiteboard(
                bookID: bookID,
                pageID: pageID,
                title: result.title,
                imageData: data,
                objectKind: .smartVisual,
                smartMetadata: metadata
            )
        } else {
            inserted = store.addGeneratedVisualToPage(
                bookID: bookID,
                pageID: pageID,
                title: result.title,
                imageData: data,
                objectKind: .smartVisual,
                smartMetadata: metadata
            )
        }
        saved = inserted.map { insertedVisualExists(id: $0) } ?? false
        if saved {
            NoviVisualSearchMetrics.shared.recordInsert()
            savedInternetVisualID = result.id
            saveConfirmation = store.notebook(bookID)?.effectiveKind == .whiteboard
                ? "Added to whiteboard."
                : "Added to page."
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else {
            saved = false
            throw NSError(
                domain: "NoviGeneratedVisual",
                code: 21,
                userInfo: [NSLocalizedDescriptionKey: "Novi could not confirm that the visual was saved to this page."]
            )
        }
    }

    private func downloadInternetVisualData(_ result: NoviInternetVisual) async throws -> Data {
        let candidates = [result.imageURL, result.previewURL]
        var lastError: Error = URLError(.cannotLoadFromNetwork)

        for url in candidates {
            guard NoviRemoteResourceSafety.isSafePublicHTTPSURL(url) else { continue }
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 18
                request.setValue(
                    "Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                    forHTTPHeaderField: "User-Agent"
                )
                request.setValue(result.sourceURL.absoluteString, forHTTPHeaderField: "Referer")
                request.setValue("image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200..<400).contains(http.statusCode),
                      data.count <= NoviRemoteResourceSafety.maximumImageBytes,
                      UIImage(data: data) != nil else {
                    throw URLError(.cannotDecodeContentData)
                }
                return data
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    private func generate(
        detailLevel requestedDetailLevel: NoviVisualDetailLevel = .standard,
        forcedKind: NoviGeneratedVisualSpec.Kind? = nil
    ) {
        guard !isGenerating else { return }
        guard NoviAI.isAvailable else {
            errorMessage = "Apple Intelligence is unavailable on this device."
            return
        }

        let canonicalTopic = NoviVisualTopicNormalizer.normalize(topic)
        if canonicalTopic != topic { topic = canonicalTopic }
        detailLevel = requestedDetailLevel
        isGenerating = true
        saved = false
        isAddingVisual = false
        savedInternetVisualID = nil
        saveConfirmation = ""
        errorMessage = ""
        status = "Understanding the topic and choosing the best visual…"

        Task { @MainActor in
            defer {
                isGenerating = false
                status = ""
            }
            do {
                let notebookContext = try await NoviAI.prepareNotebook(
                    store: store,
                    bookID: bookID,
                    progress: { message in status = message }
                )
                status = "Drawing the visual…"
                generated = try await NoviGeneratedVisualEngine.generate(
                    topic: canonicalTopic,
                    notebookContext: combinedVisualContext(fullNotebookContext: notebookContext),
                    detailLevel: requestedDetailLevel,
                    forcedKind: forcedKind
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func addVisual(_ spec: NoviGeneratedVisualSpec) {
        guard !saved, !isAddingVisual else { return }
        isAddingVisual = true
        let view = NoviVisual2Canvas(spec: spec)
            .frame(width: 1500, height: 1120)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.8

        guard let image = renderer.uiImage,
              let png = image.pngData() else {
            isAddingVisual = false
            errorMessage = "Novi could not render that visual."
            return
        }

        var metadata = NoviSmartVisualMetadata.generated(
            topic: spec.lockedTopic.isEmpty ? topic : spec.lockedTopic,
            domain: spec.domain,
            representation: spec.representation,
            detailLevel: spec.detailLevel,
            nodes: spec.items.map {
                NoviVisualSemanticNode(label: $0.label, detail: $0.detail, importance: 1)
            }
        )
        if let previous = initialRequest?.metadata {
            metadata.previousRevisionID = previous.revisionID
            metadata.revisionNumber = previous.revisionNumber + 1
        }

        let semanticIssues = NoviVisualQualityGate.validate(
            topic: spec.lockedTopic.isEmpty ? topic : spec.lockedTopic,
            metadata: metadata,
            imageData: png
        )
        if let issue = semanticIssues.first {
            isAddingVisual = false
            errorMessage = "Novi stopped a weak visual before adding it: \(issue.message)"
            return
        }

        // Vision is a final, lightweight label check. It is kept outside SwiftUI rendering
        // and never changes the locked subject. A bad result asks for regeneration instead
        // of silently placing unreadable output on the page.
        Task { @MainActor in
            defer { isAddingVisual = false }
            let inspection = await NoviVisualImageInspector.inspect(
                imageData: png,
                expectedLabels: spec.items.map(\.label)
            )
            guard inspection.textCoverageIsPlausible else {
                errorMessage = "Novi's label check found this visual too difficult to read. Regenerate it rather than adding a broken diagram."
                return
            }

            guard let kind = store.notebook(bookID)?.effectiveKind else {
                errorMessage = "The notebook is no longer available."
                return
            }

            let inserted: UUID?
            switch kind {
            case .notebook:
                inserted = store.addGeneratedVisualToPage(
                    bookID: bookID,
                    pageID: pageID,
                    title: spec.title,
                    imageData: png,
                    objectKind: .smartVisual,
                    smartMetadata: metadata
                )
            case .whiteboard:
                inserted = store.addGeneratedVisualToWhiteboard(
                    bookID: bookID,
                    pageID: pageID,
                    title: spec.title,
                    imageData: png,
                    objectKind: .smartVisual,
                    smartMetadata: metadata
                )
            }

            if let inserted, insertedVisualExists(id: inserted) {
                saved = true
                saveConfirmation = kind == .whiteboard ? "Added to whiteboard." : "Added to page."
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                saved = false
                errorMessage = kind == .whiteboard
                    ? "This visual could not be placed on the whiteboard."
                    : "This visual could not be placed on the current page."
            }
        }
    }

    /// A success state is shown only after the store actually contains a newly inserted
    /// visual on the requested destination. This avoids optimistic/fake success states.
    private func insertedVisualExists(id: UUID) -> Bool {
        guard let book = store.notebook(bookID),
              let page = book.pages.first(where: { $0.id == pageID }) else { return false }
        if book.effectiveKind == .whiteboard {
            return (page.whiteboardVisuals ?? []).contains(where: { $0.id == id })
        }
        return (page.pageVisuals ?? []).contains(where: { $0.id == id })
    }
}

struct NoviGeneratedVisualPresentationModifier: ViewModifier {
    @Binding var isPresented: Bool
    let bookID: UUID
    let pageID: UUID

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            NoviGeneratedVisualSheet(bookID: bookID, pageID: pageID)
        }
    }
}

extension View {
    func noviGeneratedVisual(
        isPresented: Binding<Bool>,
        bookID: UUID,
        pageID: UUID
    ) -> some View {
        modifier(
            NoviGeneratedVisualPresentationModifier(
                isPresented: isPresented,
                bookID: bookID,
                pageID: pageID
            )
        )
    }
}
