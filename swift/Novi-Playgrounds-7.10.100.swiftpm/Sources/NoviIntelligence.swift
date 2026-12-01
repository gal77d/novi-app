import SwiftUI
import Foundation
@preconcurrency import PDFKit

// MARK: - Shared adaptive student context

struct NoviUserProfileSnapshot: Sendable {
    var level: String
    var preferences: [String]
    var identity: String
    var useCases: [String]
    var materials: [String]
    var helpGoals: [String]

    static var current: NoviUserProfileSnapshot {
        let defaults = UserDefaults.standard
        func list(_ key: String) -> [String] {
            let raw = defaults.string(forKey: key) ?? ""
            return raw.split(separator: "|")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        return NoviUserProfileSnapshot(
            level: defaults.string(forKey: "novi.profile.level") ?? "Not set",
            preferences: list("novi.profile.preferences"),
            identity: defaults.string(forKey: "novi.onboarding.identity") ?? "",
            useCases: list("novi.onboarding.useCases"),
            materials: list("novi.onboarding.materials"),
            helpGoals: list("novi.onboarding.helpGoals")
        )
    }

    var aiContext: String {
        var rows: [String] = []
        if level != "Not set" && !level.isEmpty {
            rows.append("Academic level: \(level)")
        } else if !identity.isEmpty {
            // Profile level is authoritative after onboarding so changing it later never
            // leaves Novi with two contradictory academic levels.
            rows.append("Learner identity: \(identity)")
        }
        if !useCases.isEmpty { rows.append("Uses Novi for: \(useCases.joined(separator: ", "))") }
        if !materials.isEmpty { rows.append("Study materials: \(materials.joined(separator: ", "))") }
        if !helpGoals.isEmpty { rows.append("Learning goals: \(helpGoals.joined(separator: ", "))") }
        if !preferences.isEmpty { rows.append("Explicit preferences: \(preferences.joined(separator: ", "))") }

        if rows.isEmpty {
            return "No reliable learner preferences have been set yet. Do not invent any."
        }
        return rows.joined(separator: "\n")
    }

    var adaptationRules: String {
        var rules: [String] = []
        let prefs = Set(preferences.map { $0.lowercased() })
        let goals = Set(helpGoals.map { $0.lowercased() })

        if prefs.contains("concise explanations") {
            rules.append("Prefer concise explanations unless the task needs depth.")
        }
        if prefs.contains("detailed explanations") {
            rules.append("Give enough detail to explain mechanisms and reasoning, not just answers.")
        }
        if prefs.contains("visual explanations") {
            rules.append("Use spatial descriptions, diagrams-to-draw, tables, or visual analogies when useful.")
        }
        if prefs.contains("step-by-step help") {
            rules.append("For genuine procedures or calculations, make the reasoning sequence explicit.")
        }
        if goals.contains("remembering") {
            rules.append("Emphasise retrieval cues, distinctions, and memorable relationships.")
        }
        if goals.contains("preparing for tests") {
            rules.append("Prioritise testable concepts, misconceptions, and transfer questions.")
        }
        if goals.contains("understanding") {
            rules.append("Prioritise why/how explanations over isolated facts.")
        }
        return rules.isEmpty
            ? "Adapt naturally to the learner's level and the subject without assuming unstated preferences."
            : rules.joined(separator: " ")
    }
}

enum NoviPreferenceBridge {
    static func persistOnboarding(
        identity: String,
        useCases: Set<String>,
        materials: Set<String>,
        helpGoals: Set<String>
    ) {
        let defaults = UserDefaults.standard
        defaults.set(identity, forKey: "novi.onboarding.identity")
        defaults.set(useCases.sorted().joined(separator: "|"), forKey: "novi.onboarding.useCases")
        defaults.set(materials.sorted().joined(separator: "|"), forKey: "novi.onboarding.materials")
        defaults.set(helpGoals.sorted().joined(separator: "|"), forKey: "novi.onboarding.helpGoals")

        let mappedLevel: String
        switch identity {
        case "Middle school student": mappedLevel = "Middle school"
        case "High school student": mappedLevel = "High school"
        case "University student": mappedLevel = "Undergraduate"
        case "Professional": mappedLevel = "Professional"
        case "Independent learner": mappedLevel = "Independent learner"
        default: mappedLevel = "Other"
        }
        defaults.set(mappedLevel, forKey: "novi.profile.level")

        var preferences = Set(
            (defaults.string(forKey: "novi.profile.preferences") ?? "")
                .split(separator: "|")
                .map { String($0) }
        )
        if materials.contains("Handwritten notes") { preferences.insert("Handwriting") }
        if materials.contains("Typed notes") { preferences.insert("Typing") }
        if materials.contains("Lecture recordings") { preferences.insert("Lecture recording") }
        if materials.contains("PDFs and worksheets") || materials.contains("Presentations") || materials.contains("Images or diagrams") {
            preferences.insert("Visual explanations")
        }
        if helpGoals.contains("Understanding") { preferences.insert("Detailed explanations") }
        if helpGoals.contains("Remembering") { preferences.insert("Practice questions") }
        if helpGoals.contains("Preparing for tests") { preferences.insert("Practice questions") }
        if useCases.contains("Teaching") { preferences.insert("Detailed explanations") }
        defaults.set(preferences.sorted().joined(separator: "|"), forKey: "novi.profile.preferences")
    }
}

// MARK: - Transcript interpretation

struct NoviTranscriptInterpretation: Sendable, Equatable {
    var interpretedText: String
    var uncertaintyNotes: [String]
}

@MainActor
enum NoviTranscriptUnderstandingEngine {
    static func interpret(
        rawTranscript: String,
        subjectContext: String
    ) async throws -> NoviTranscriptInterpretation {
        let raw = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            return NoviTranscriptInterpretation(interpretedText: "", uncertaintyNotes: [])
        }

        // Very short fragments do not justify a correction pass; preserve them as-is.
        if raw.split(whereSeparator: { $0.isWhitespace }).count < 12 {
            return NoviTranscriptInterpretation(interpretedText: raw, uncertaintyNotes: [])
        }

        let bounded = NoviAI.contextForRequest(
            raw,
            query: subjectContext,
            maxCharacters: 6_200
        )
        let context = subjectContext.trimmingCharacters(in: .whitespacesAndNewlines)

        let response = try await NoviAI.performResponse(
            instructions: """
            You are Novi's transcript-understanding layer. The raw text came from speech recognition and is EVIDENCE, not unquestionable fact.

            Reconstruct what the lecturer most likely meant while preserving the lecture's actual claims.
            Use surrounding sentences, repeated terminology, subject context, and ordinary academic knowledge only to resolve likely speech-to-text mistakes.

            Detect especially:
            - a technical term replaced by a similar-sounding word;
            - inconsistent names or terminology;
            - broken sentence fragments and punctuation that changes meaning;
            - one phrase that contradicts the surrounding explanation because it was probably misheard;
            - speech-recognition filler/artifacts.

            IMPORTANT SAFETY AGAINST HALLUCINATION:
            - Do not silently add facts the lecturer did not teach.
            - Correct a term only when the surrounding evidence makes the intended meaning substantially more likely.
            - If two or more interpretations remain realistic, preserve the ambiguity and list it under UNCERTAINTIES.
            - Do not rewrite the raw transcript in storage. This output is an interpreted understanding used only by Novi's AI features.

            Return exactly:
            INTERPRETED:
            <a coherent, faithful version of the lecture meaning; keep useful detail>
            UNCERTAINTIES:
            - <short note for each genuinely ambiguous or likely mistranscribed part>
            If there are no meaningful uncertainties, write: - None
            """,
            prompt: """
            SUBJECT / NOTEBOOK CONTEXT:
            \(context.isEmpty ? "[No extra context available.]" : context)

            RAW TRANSCRIPT:
            \(bounded)
            """,
            task: .small
        )

        let interpreted = section(
            named: "INTERPRETED:",
            until: "UNCERTAINTIES:",
            in: response
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let uncertaintyBlock = section(
            named: "UNCERTAINTIES:",
            until: nil,
            in: response
        ) ?? ""
        let notes = uncertaintyBlock
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { line -> String in
                if line.hasPrefix("-") || line.hasPrefix("•") {
                    return String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return line
            }
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare("None") != .orderedSame }

        return NoviTranscriptInterpretation(
            interpretedText: interpreted.isEmpty ? raw : interpreted,
            uncertaintyNotes: Array(notes.prefix(8))
        )
    }

    private static func section(named name: String, until next: String?, in text: String) -> String? {
        guard let startRange = text.range(of: name, options: [.caseInsensitive]) else { return nil }
        let tail = text[startRange.upperBound...]
        if let next,
           let endRange = tail.range(of: next, options: [.caseInsensitive]) {
            return String(tail[..<endRange.lowerBound])
        }
        return String(tail)
    }
}

@MainActor
enum NoviLectureConclusionEngine {
    static func generate(
        interpretedTranscript: String,
        subjectContext: String
    ) async throws -> String {
        let transcript = interpretedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard transcript.split(whereSeparator: { $0.isWhitespace }).count >= 12 else {
            throw NSError(
                domain: "NoviConclusion",
                code: 170,
                userInfo: [NSLocalizedDescriptionKey: "Novi needs a little more lecture speech before it can create a useful conclusion."]
            )
        }

        let context = NoviAI.contextForRequest(
            transcript,
            query: "major ideas key concepts final takeaway",
            maxCharacters: 5_600
        )
        return try await NoviAI.performResponse(
            instructions: """
            Write a concise, specific conclusion for ONE lecture from Novi's interpreted understanding of what was said.

            The conclusion must:
            - synthesise the major ideas rather than list random details;
            - name the key concepts that matter;
            - explain the overall takeaway and why the ideas connect;
            - preserve any real uncertainty instead of confidently inventing a correction;
            - be specific to this lecture;
            - never mention "the transcript", "the recording", or Novi.

            Use 3–6 natural sentences. No heading and no generic filler.
            """,
            prompt: """
            SUBJECT CONTEXT:
            \(subjectContext.isEmpty ? "[No extra context available.]" : subjectContext)

            INTERPRETED LECTURE:
            \(context)
            """
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Complete generated lessons

struct NoviTeachingPresentationResource: Codable, Equatable, Sendable {
    var title: String
    var source: String
    var url: String
    // Optional fields keep older saved generated lessons decodable.
    var topic: String? = nil
    var format: String? = nil
    var pageCount: Int? = nil
    var maximumPages: Int? = nil
    var retrievedAt: Date? = nil
    var origin: String? = nil
}

struct NoviGeneratedLessonPackage: Codable, Equatable, Sendable {
    // plan remains an internal generation artifact for backwards compatibility;
    // the finished lesson UI no longer exposes the raw plan to the user.
    var plan: String
    var slidesText: String
    var teachingScript: String
    var videoQuery: String
    var summary: String
    var presentation: NoviTeachingPresentationResource? = nil
}

enum NoviGeneratedLessonCodec {
    private static let prefix = "NOVI_COMPLETE_LESSON_V1:"

    static func encode(_ package: NoviGeneratedLessonPackage) -> String {
        guard let data = try? JSONEncoder().encode(package) else { return "" }
        return prefix + data.base64EncodedString()
    }

    static func decode(_ raw: String) -> NoviGeneratedLessonPackage? {
        guard raw.hasPrefix(prefix) else { return nil }
        let value = String(raw.dropFirst(prefix.count))
        guard let data = Data(base64Encoded: value) else { return nil }
        return try? JSONDecoder().decode(NoviGeneratedLessonPackage.self, from: data)
    }
}

enum NoviPresentationFinder {
    private struct SearchCandidate: Sendable {
        let url: URL
        let label: String
        let score: Int
    }

    private struct VerifiedCandidate: Sendable {
        let index: Int
        let candidate: SearchCandidate
        let url: URL
    }

    private struct RatedCandidate: Sendable {
        let verified: VerifiedCandidate
        let teachingQuality: Int

        var combinedScore: Int {
            verified.candidate.score + teachingQuality
        }
    }

    /// Search broadly like a normal web search, then VERIFY that the final resource is
    /// a real PDF presentation Novi can actually open. Academic domains are preferred,
    /// but a useful teaching deck is never rejected merely because it is hosted elsewhere.
    static func find(topic: String, audience: String, duration: String) async -> NoviTeachingPresentationResource? {
        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTopic.isEmpty else { return nil }

        let cleanAudience = audience.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxPages = maximumPages(for: duration)
        let queries = searchQueries(topic: cleanTopic, audience: cleanAudience)

        // Search engines are queried concurrently. One blocked engine must never make
        // Generate Lesson conclude that no presentations exist.
        let searchPages = await withTaskGroup(
            of: String?.self,
            returning: [String].self
        ) { group in
            for query in queries {
                for url in searchURLs(for: query) {
                    group.addTask {
                        await fetchText(url, timeout: 7)
                    }
                }
            }

            var pages: [String] = []
            for await page in group {
                if let page, !page.isEmpty {
                    pages.append(page)
                }
            }
            return pages
        }

        if Task.isCancelled { return nil }

        var byURL: [String: SearchCandidate] = [:]
        for html in searchPages {
            for rawCandidate in extractSearchCandidates(from: html) {
                guard let resolved = normalizeSearchResultURL(rawCandidate.url) else { continue }
                guard !isSearchEngineInternal(resolved) else { continue }

                let score = relevanceScore(
                    url: resolved,
                    label: rawCandidate.label,
                    topic: cleanTopic,
                    audience: cleanAudience
                )
                guard score >= 22 else { continue }

                let candidate = SearchCandidate(
                    url: resolved,
                    label: rawCandidate.label,
                    score: score
                )
                let key = canonicalKey(resolved)
                if let previous = byURL[key] {
                    if candidate.score > previous.score {
                        byURL[key] = candidate
                    }
                } else {
                    byURL[key] = candidate
                }
            }
        }

        var candidates = Array(byURL.values)
            .sorted {
                if $0.score == $1.score {
                    return $0.url.absoluteString < $1.url.absoluteString
                }
                return $0.score > $1.score
            }

        // Search HTML occasionally hides the useful URL in plain text rather than in an
        // anchor. Pull direct PDF / Google Slides URLs out as a second discovery path.
        for html in searchPages {
            for url in extractPlainPresentationURLs(from: html) {
                let key = canonicalKey(url)
                guard byURL[key] == nil else { continue }
                let score = relevanceScore(url: url, label: "", topic: cleanTopic, audience: cleanAudience) + 8
                guard score >= 22 else { continue }
                let candidate = SearchCandidate(url: url, label: "", score: score)
                byURL[key] = candidate
                candidates.append(candidate)
            }
        }

        candidates = Array(
            Dictionary(grouping: candidates, by: { canonicalKey($0.url) })
                .compactMap { $0.value.max(by: { $0.score < $1.score }) }
        )
        .sorted {
            if $0.score == $1.score {
                return $0.url.absoluteString < $1.url.absoluteString
            }
            return $0.score > $1.score
        }

        // Verify in score-ordered batches, then inspect the actual PDF before choosing it.
        // Novi no longer accepts the first relevant deck simply because it downloads.
        let bounded = Array(candidates.prefix(72))
        let batchSize = 9
        var index = 0
        var inspectedBatches = 0
        var bestFallback: RatedCandidate?

        while index < bounded.count && inspectedBatches < 4 {
            if Task.isCancelled { return nil }
            let end = min(index + batchSize, bounded.count)
            let batch = Array(bounded[index..<end])

            let verified = await withTaskGroup(
                of: VerifiedCandidate?.self,
                returning: [VerifiedCandidate].self
            ) { group in
                for (offset, candidate) in batch.enumerated() {
                    group.addTask {
                        guard let pdfURL = await resolveCandidateToPDF(
                            candidate,
                            topic: cleanTopic
                        ) else { return nil }
                        return VerifiedCandidate(
                            index: offset,
                            candidate: candidate,
                            url: pdfURL
                        )
                    }
                }

                var output: [VerifiedCandidate] = []
                for await value in group {
                    if let value { output.append(value) }
                }
                return output
            }

            // Inspect only the strongest few verified PDFs in each batch. This keeps
            // Generate Lesson responsive while still comparing several real presentations.
            let shortlist = Array(
                verified
                    .sorted { lhs, rhs in
                        if lhs.candidate.score == rhs.candidate.score {
                            return lhs.index < rhs.index
                        }
                        return lhs.candidate.score > rhs.candidate.score
                    }
                    .prefix(4)
            )

            let rated = await withTaskGroup(
                of: RatedCandidate?.self,
                returning: [RatedCandidate].self
            ) { group in
                for candidate in shortlist {
                    group.addTask {
                        let quality = await teachingQualityScore(
                            url: candidate.url,
                            topic: cleanTopic,
                            audience: cleanAudience,
                            maximumPages: maxPages
                        )
                        return RatedCandidate(
                            verified: candidate,
                            teachingQuality: quality
                        )
                    }
                }

                var output: [RatedCandidate] = []
                for await value in group {
                    if let value { output.append(value) }
                }
                return output
            }

            if let batchBest = rated.max(by: { $0.combinedScore < $1.combinedScore }) {
                if bestFallback == nil || batchBest.combinedScore > bestFallback!.combinedScore {
                    bestFallback = batchBest
                }

                // High-quality decks are accepted immediately. Dense/ugly decks make Novi
                // continue searching instead of settling for the first downloadable PDF.
                if batchBest.teachingQuality >= 38 {
                    return resource(from: batchBest, fallbackTopic: cleanTopic, maximumPages: maxPages)
                }
            }

            index = end
            inspectedBatches += 1
        }

        if let bestFallback, bestFallback.teachingQuality >= 12 {
            return resource(from: bestFallback, fallbackTopic: cleanTopic, maximumPages: maxPages)
        }

        return nil
    }

    private static func resource(
        from rated: RatedCandidate,
        fallbackTopic: String,
        maximumPages: Int
    ) -> NoviTeachingPresentationResource {
        let verified = rated.verified
        let sourceHost = verified.url.host
            ?? verified.candidate.url.host
            ?? "Presentation source"
        let title = verified.candidate.label
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return NoviTeachingPresentationResource(
            title: title.count >= 4
                ? cleanSearchLabel(title)
                : readableTitle(
                    for: verified.url,
                    fallback: fallbackTopic + " presentation"
                ),
            source: sourceHost,
            url: verified.url.absoluteString,
            topic: fallbackTopic,
            format: "PDF",
            pageCount: nil,
            maximumPages: maximumPages,
            retrievedAt: Date(),
            origin: "web"
        )
    }

    private static func teachingQualityScore(
        url: URL,
        topic: String,
        audience: String,
        maximumPages: Int
    ) async -> Int {
        if Task.isCancelled { return -100 }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadRevalidatingCacheData
        request.setValue(
            "Mozilla/5.0 (iPad; CPU OS 26_0 like Mac OS X) AppleWebKit/605.1.15 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<400).contains(http.statusCode),
                  data.count > 1_024,
                  data.count <= 30_000_000,
                  let originalDocument = PDFDocument(data: data) else {
                return -100
            }

            // A 15-minute high-school lesson must never silently become a 466-page
            // university text. Huge source documents are rejected before cleanup.
            let hardSourceLimit = max(60, maximumPages * 4)
            guard originalDocument.pageCount <= hardSourceLimit else { return -100 }

            guard let focusedData = NoviPresentationCleaner.focusedPDFData(
                data,
                topic: topic,
                maximumPages: maximumPages
            ),
                  let document = PDFDocument(data: focusedData),
                  document.pageCount >= 3 else {
                return -100
            }

            let pageCount = document.pageCount
            let sampleCount = min(pageCount, 10)
            var characterCounts: [Int] = []
            var lineCounts: [Int] = []
            var visualSignals = 0

            let visualWords = [
                "diagram", "figure", "graph", "chart", "workflow",
                "architecture", "example", "process", "model", "illustration"
            ]

            for index in 0..<sampleCount {
                guard let page = document.page(at: index) else { continue }
                let text = (page.string ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                characterCounts.append(text.count)
                lineCounts.append(
                    text.components(separatedBy: .newlines)
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        .count
                )
                let lower = text.lowercased()
                visualSignals += visualWords.filter { lower.contains($0) }.count
            }

            guard !characterCounts.isEmpty else { return -20 }

            let averageChars = characterCounts.reduce(0, +) / characterCounts.count
            let maxChars = characterCounts.max() ?? 0
            let overloaded = characterCounts.filter { $0 > 950 }.count
            let conciseVisualPages = characterCounts.filter { $0 >= 35 && $0 <= 430 }.count
            let averageLines = lineCounts.isEmpty ? 0 : lineCounts.reduce(0, +) / lineCounts.count

            var score = 0

            // A useful teaching deck normally has enough pages for progression,
            // but not hundreds of pages from an entire textbook.
            if (6...80).contains(pageCount) { score += 12 }
            else if (3...120).contains(pageCount) { score += 5 }
            else { score -= 8 }

            // Prefer one clear visual idea per slide. Dense paragraph-heavy decks lose heavily.
            switch averageChars {
            case 70...380: score += 30
            case 35..<70: score += 16
            case 381...620: score += 12
            case 621...900: score -= 8
            default:
                if averageChars > 900 { score -= 30 }
                else { score += 2 }
            }

            if maxChars > 1_600 { score -= 20 }
            if overloaded * 3 > characterCounts.count { score -= 24 }
            if conciseVisualPages * 2 >= characterCounts.count { score += 18 }
            if averageLines > 22 { score -= 12 }
            else if averageLines > 0 && averageLines <= 12 { score += 8 }

            // Text references to figures/examples are an imperfect but useful signal
            // that a deck teaches with diagrams/visual reasoning rather than prose only.
            score += min(visualSignals * 2, 16)

            // Confirm the sampled PDF still appears to be about the requested topic.
            let topicWords = meaningfulWords(topic)
            let sampleText = (0..<sampleCount)
                .compactMap { document.page(at: $0)?.string?.lowercased() }
                .joined(separator: " ")
            let topicHits = topicWords.filter { sampleText.contains($0) }.count
            if !topicWords.isEmpty {
                let ratio = Double(topicHits) / Double(topicWords.count)
                if ratio >= 0.7 { score += 18 }
                else if ratio >= 0.4 { score += 8 }
                else { score -= 18 }
            }

            let audienceLower = audience.lowercased()
            if audienceLower.contains("middle school") {
                let advancedSignals = [
                    "lepton", "boson", "higgs", "quantum field", "lagrangian",
                    "eigenvalue", "eigenvector", "vector space", "matrix decomposition",
                    "functional analysis", "abstract algebra", "graduate course", "undergraduate"
                ].filter { sampleText.contains($0) }.count
                score -= min(advancedSignals * 22, 66)
                if sampleText.contains("middle school") || sampleText.contains("ages 11") || sampleText.contains("ages 12") {
                    score += 22
                }
            } else if audienceLower.contains("high school") || audienceLower.contains("secondary") {
                let advancedSignals = [
                    "graduate course", "graduate students", "university course", "undergraduate",
                    "eigenvalue", "eigenvector", "vector space", "matrix decomposition",
                    "functional analysis", "abstract algebra", "research seminar"
                ].filter { sampleText.contains($0) }.count
                score -= min(advancedSignals * 16, 48)
                if sampleText.contains("high school") || sampleText.contains("secondary school") { score += 18 }
            }

            return score
        } catch {
            return -100
        }
    }

    private static func maximumPages(for duration: String) -> Int {
        let minutes = duration
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
            .first ?? 20
        // Keep a presentation teachable at the selected pace. A 15-minute lesson is
        // capped at about ten focused slides instead of exposing a 50-page source deck.
        return min(36, max(6, Int((Double(minutes) * 0.6).rounded()) + 1))
    }

    private static func searchQueries(topic: String, audience: String) -> [String] {
        var queries = [
            "\"\(topic)\" teaching slides filetype:pdf -syllabus -policy -orientation",
            "\"\(topic)\" lecture slides filetype:pdf -syllabus -policy",
            "site:.edu \"\(topic)\" lecture slides filetype:pdf",
            "site:.ac.uk \"\(topic)\" lecture slides filetype:pdf",
            "\"\(topic)\" course deck filetype:pdf",
            "\"\(topic)\" visual lesson slides diagrams pdf -syllabus",
            "\"\(topic)\" presentation filetype:pptx",
            "\"\(topic)\" lecture deck filetype:ppt",
            "\"\(topic)\" illustrated presentation diagrams pdf",
            "\"\(topic)\" Google Slides presentation"
        ]

        if !audience.isEmpty {
            queries.insert("\"\(topic)\" \(audience) teaching slides pdf -syllabus", at: 2)
            queries.append("\"\(topic)\" \(audience) lesson slides")
        }

        var seen = Set<String>()
        return queries.filter {
            let key = $0.lowercased()
            return seen.insert(key).inserted
        }
    }

    private static func searchURLs(for query: String) -> [URL] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        return [
            URL(string: "https://html.duckduckgo.com/html/?q=\(encoded)"),
            URL(string: "https://lite.duckduckgo.com/lite/?q=\(encoded)"),
            URL(string: "https://www.bing.com/search?q=\(encoded)&count=30"),
            URL(string: "https://search.yahoo.com/search?p=\(encoded)"),
            URL(string: "https://www.google.com/search?q=\(encoded)&num=30")
        ].compactMap { $0 }
    }

    private static func fetchText(_ url: URL, timeout: TimeInterval) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadRevalidatingCacheData
        request.setValue(
            "Mozilla/5.0 (iPad; CPU OS 26_0 like Mac OS X) AppleWebKit/605.1.15 Version/26.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue(
            "text/html,application/xhtml+xml,application/pdf;q=0.9,*/*;q=0.7",
            forHTTPHeaderField: "Accept"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<400).contains(http.statusCode),
                  data.count <= 5_000_000 else { return nil }
            return String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
        } catch {
            return nil
        }
    }

    private static func extractSearchCandidates(
        from html: String
    ) -> [(url: URL, label: String)] {
        let decoded = decodeHTMLEntities(html)
        guard let regex = try? NSRegularExpression(
            pattern: #"<a\b[^>]*href\s*=\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }

        let ns = decoded as NSString
        let matches = regex.matches(
            in: decoded,
            range: NSRange(location: 0, length: ns.length)
        )

        var output: [(URL, String)] = []
        var seen = Set<String>()

        for match in matches where match.numberOfRanges > 2 {
            var raw = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            raw = raw.replacingOccurrences(of: "\\/", with: "/")

            if raw.hasPrefix("//") {
                raw = "https:" + raw
            } else if raw.hasPrefix("/") && raw.contains("uddg=") {
                raw = "https://duckduckgo.com" + raw
            } else if raw.hasPrefix("/url?") {
                raw = "https://www.google.com" + raw
            }

            guard let rawURL = URL(string: raw) else { continue }

            let label = stripHTML(ns.substring(with: match.range(at: 2)))
            let key = rawURL.absoluteString.lowercased()
            if seen.insert(key).inserted {
                output.append((rawURL, label))
            }
        }

        return output
    }

    private static func extractPlainPresentationURLs(from html: String) -> [URL] {
        let decoded = decodeHTMLEntities(html)
        guard let regex = try? NSRegularExpression(
            pattern: #"https?://[^\s\"'<>]+"#,
            options: [.caseInsensitive]
        ) else { return [] }

        let ns = decoded as NSString
        var result: [URL] = []
        var seen = Set<String>()

        for match in regex.matches(
            in: decoded,
            range: NSRange(location: 0, length: ns.length)
        ) {
            var raw = ns.substring(with: match.range)
                .replacingOccurrences(of: "\\/", with: "/")
            while let last = raw.last, ".,);]}>".contains(last) {
                raw.removeLast()
            }
            guard let url = URL(string: raw) else { continue }
            let lower = url.absoluteString.lowercased()
            guard lower.contains(".pdf")
                    || lower.contains("docs.google.com/presentation/")
                    || lower.contains("slides.google.com") else { continue }
            let key = canonicalKey(url)
            if seen.insert(key).inserted { result.append(url) }
        }
        return result
    }

    private static func normalizeSearchResultURL(_ input: URL) -> URL? {
        var url = input
        let host = (url.host ?? "").lowercased()
        let raw = url.absoluteString

        // DuckDuckGo redirect wrapper.
        if host.contains("duckduckgo.com"),
           raw.contains("uddg="),
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let target = components.queryItems?.first(where: { $0.name == "uddg" })?.value,
           let decoded = target.removingPercentEncoding,
           let targetURL = URL(string: decoded) {
            url = targetURL
        }

        // Google /url?q=… wrapper.
        if (url.host ?? "").lowercased().contains("google."),
           url.path == "/url",
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let target = components.queryItems?.first(where: { $0.name == "q" || $0.name == "url" })?.value,
           let targetURL = URL(string: target) {
            url = targetURL
        }

        // Yahoo result redirect contains /RU=<encoded target>/RK=…
        let yahooRaw = url.absoluteString
        if (url.host ?? "").lowercased().contains("yahoo."),
           let ruRange = yahooRaw.range(of: "/RU=") {
            let tail = yahooRaw[ruRange.upperBound...]
            let encodedTarget = tail.components(separatedBy: "/RK=").first.map { String($0) } ?? String(tail)
            if let decoded = encodedTarget.removingPercentEncoding,
               let targetURL = URL(string: decoded) {
                url = targetURL
            }
        }

        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else { return nil }
        return url
    }

    private static func isSearchEngineInternal(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let searchHosts = [
            "google.com", "www.google.com",
            "bing.com", "www.bing.com",
            "duckduckgo.com", "html.duckduckgo.com", "lite.duckduckgo.com",
            "search.yahoo.com", "yahoo.com"
        ]
        return searchHosts.contains(host)
            || host.hasSuffix(".google.com")
            || host.hasSuffix(".bing.com")
            || host.hasSuffix(".duckduckgo.com")
            || host.hasSuffix(".yahoo.com")
    }

    private static func relevanceScore(
        url: URL,
        label: String,
        topic: String,
        audience: String = ""
    ) -> Int {
        let topicWords = meaningfulWords(topic)
        let combined = (label + " " + url.absoluteString)
            .lowercased()
            .replacingOccurrences(of: "%20", with: " ")

        var score = 0
        let normalizedTopic = topic.lowercased()
        if combined.contains(normalizedTopic) { score += 55 }

        var hits = 0
        for word in topicWords where combined.contains(word) {
            hits += 1
        }
        if !topicWords.isEmpty {
            score += Int((Double(hits) / Double(topicWords.count)) * 52.0)
        }

        let lower = url.absoluteString.lowercased()
        if lower.contains(".pdf") { score += 32 }
        if lower.contains("docs.google.com/presentation/") { score += 30 }
        if combined.contains("lecture slides") { score += 24 }
        if combined.contains("slides") { score += 15 }
        if combined.contains("presentation") { score += 15 }
        if combined.contains("lecture") { score += 9 }
        if combined.contains("deck") { score += 8 }

        let host = (url.host ?? "").lowercased()
        if isAcademicHost(host) { score += 18 }
        if host.contains("openstax.org") || host.contains("khanacademy.org") { score += 12 }
        if host.contains("slideshare.net") || host.contains("speakerdeck.com") { score += 5 }

        let audienceLower = audience.lowercased()
        if audienceLower.contains("high school") || audienceLower.contains("secondary") {
            if combined.contains("high school") || combined.contains("secondary school") || combined.contains("grade 9") || combined.contains("grade 10") || combined.contains("grade 11") || combined.contains("grade 12") { score += 28 }
            let advancedLabelTerms = ["graduate", "undergraduate", "university lecture", "research seminar", "applied linear algebra"]
            score -= advancedLabelTerms.filter { combined.contains($0) }.count * 34
            if normalizedTopic == "algebra" && combined.contains("linear algebra") { score -= 32 }
        }

        // Reject course-housekeeping decks before download when the search label/URL gives
        // us an obvious warning. These were the main source of lecturer/policy regressions.
        let adminCandidateTerms = [
            "syllabus", "course orientation", "course overview", "course introduction",
            "welcome", "grading policy", "academic integrity", "ai policy",
            "instructor information", "meet the professor", "meet the lecturer"
        ]
        score -= adminCandidateTerms.filter { combined.contains($0) }.count * 45

        // Search-result navigation and generic homepages are poor candidates.
        if url.path == "/" || url.path.isEmpty { score -= 20 }
        return score
    }

    private static func meaningfulWords(_ value: String) -> [String] {
        let stop: Set<String> = [
            "the", "a", "an", "and", "or", "of", "to", "in", "on", "for",
            "with", "from", "introduction", "intro", "basics", "basic", "course"
        ]
        var seen = Set<String>()
        return value.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { String($0) }
            .filter { $0.count >= 3 && !stop.contains($0) && seen.insert($0).inserted }
    }

    private static func isAcademicHost(_ host: String) -> Bool {
        host.hasSuffix(".edu")
            || host.contains(".edu.")
            || host.hasSuffix(".ac.uk")
            || host.contains(".ac.")
            || host.hasSuffix(".gov")
            || host.contains(".gov.")
            || host.hasSuffix(".edu.au")
            || host.hasSuffix(".edu.sg")
    }

    private static func resolveCandidateToPDF(
        _ candidate: SearchCandidate,
        topic: String
    ) async -> URL? {
        if Task.isCancelled { return nil }

        if let googlePDF = googleSlidesExportURL(candidate.url),
           let verified = await verifiedPDFURL(googlePDF) {
            return verified
        }

        if let verified = await verifiedPDFURL(candidate.url) {
            return verified
        }

        // Presentation landing pages often contain the actual PDF behind a "Download",
        // "Slides", or "View presentation" link. Follow that page instead of discarding it.
        let lower = (candidate.label + " " + candidate.url.absoluteString).lowercased()
        guard lower.contains("slide")
                || lower.contains("presentation")
                || lower.contains("lecture")
                || lower.contains("deck")
                || lower.contains("ppt") else {
            return nil
        }

        guard let html = await fetchText(candidate.url, timeout: 7) else { return nil }
        let pageLinks = extractPagePresentationLinks(
            html: html,
            baseURL: candidate.url,
            topic: topic
        )

        let bounded = Array(pageLinks.prefix(12))
        return await withTaskGroup(of: VerifiedCandidate?.self, returning: URL?.self) { group in
            for (index, url) in bounded.enumerated() {
                group.addTask {
                    let resolved: URL?
                    if let googlePDF = googleSlidesExportURL(url) {
                        resolved = await verifiedPDFURL(googlePDF)
                    } else {
                        resolved = await verifiedPDFURL(url)
                    }
                    guard let resolved else { return nil }
                    return VerifiedCandidate(
                        index: index,
                        candidate: candidate,
                        url: resolved
                    )
                }
            }

            var verified: [VerifiedCandidate] = []
            for await value in group {
                if let value { verified.append(value) }
            }
            return verified.sorted { $0.index < $1.index }.first?.url
        }
    }

    private static func extractPagePresentationLinks(
        html: String,
        baseURL: URL,
        topic: String
    ) -> [URL] {
        let decoded = decodeHTMLEntities(html)
        guard let regex = try? NSRegularExpression(
            pattern: #"href\s*=\s*[\"']([^\"']+)[\"']"#,
            options: [.caseInsensitive]
        ) else { return [] }

        let ns = decoded as NSString
        var scored: [(Int, URL)] = []
        var seen = Set<String>()

        for match in regex.matches(
            in: decoded,
            range: NSRange(location: 0, length: ns.length)
        ) where match.numberOfRanges > 1 {
            let raw = ns.substring(with: match.range(at: 1))
                .replacingOccurrences(of: "\\/", with: "/")
            let url: URL?
            if let absolute = URL(string: raw), absolute.scheme != nil {
                url = absolute
            } else {
                url = URL(string: raw, relativeTo: baseURL)?.absoluteURL
            }
            guard let url else { continue }

            let lower = url.absoluteString.lowercased()
            guard lower.contains(".pdf")
                    || lower.contains("docs.google.com/presentation/")
                    || lower.contains("slides.google.com") else { continue }

            let key = canonicalKey(url)
            guard seen.insert(key).inserted else { continue }
            scored.append((relevanceScore(url: url, label: "", topic: topic), url))
        }

        return scored
            .sorted { $0.0 > $1.0 }
            .map { $0.1 }
    }

    private static func googleSlidesExportURL(_ url: URL) -> URL? {
        let host = (url.host ?? "").lowercased()
        guard host == "docs.google.com" || host == "slides.google.com" else { return nil }

        let components = url.path
            .split(separator: "/")
            .map { String($0) }

        guard let presentationIndex = components.firstIndex(of: "presentation"),
              components.indices.contains(presentationIndex + 2),
              components[presentationIndex + 1] == "d" else {
            return nil
        }

        let documentID = components[presentationIndex + 2]
        guard !documentID.isEmpty else { return nil }
        return URL(string: "https://docs.google.com/presentation/d/\(documentID)/export/pdf")
    }

    private static func verifiedPDFURL(_ input: URL) async -> URL? {
        if Task.isCancelled { return nil }
        guard NoviRemoteResourceSafety.isSafePublicHTTPSURL(input) else { return nil }

        // First try HEAD: cheap and avoids downloading a large file simply to verify it.
        var head = URLRequest(url: input)
        head.httpMethod = "HEAD"
        head.timeoutInterval = 6
        head.cachePolicy = .reloadRevalidatingCacheData
        head.setValue(
            "Mozilla/5.0 (iPad; CPU OS 26_0 like Mac OS X) AppleWebKit/605.1.15 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )

        if let (_, response) = try? await URLSession.shared.data(for: head),
           let http = response as? HTTPURLResponse,
           (200..<400).contains(http.statusCode) {
            let finalURL = response.url ?? input
            let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let disposition = (http.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
            if type.contains("pdf")
                || disposition.contains(".pdf")
                || finalURL.pathExtension.lowercased() == "pdf" {
                return finalURL
            }
        }

        // Many university servers reject HEAD. Ask only for the first bytes and confirm
        // the PDF signature instead of giving up.
        var request = URLRequest(url: input)
        request.timeoutInterval = 8
        request.cachePolicy = .reloadRevalidatingCacheData
        request.setValue("bytes=0-8191", forHTTPHeaderField: "Range")
        request.setValue(
            "Mozilla/5.0 (iPad; CPU OS 26_0 like Mac OS X) AppleWebKit/605.1.15 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<400).contains(http.statusCode) else { return nil }

            let finalURL = response.url ?? input
            let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if type.contains("pdf") || data.prefix(4) == Data("%PDF".utf8) {
                return finalURL
            }
        } catch {
            return nil
        }

        return nil
    }

    private static func decodeHTMLEntities(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#x2F;", with: "/")
            .replacingOccurrences(of: "&#47;", with: "/")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    private static func stripHTML(_ value: String) -> String {
        let withoutTags = value.replacingOccurrences(
            of: #"<[^>]+>"#,
            with: " ",
            options: .regularExpression
        )
        return decodeHTMLEntities(withoutTags)
            .replacingOccurrences(
                of: #"\s+"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanSearchLabel(_ value: String) -> String {
        stripHTML(value)
            .replacingOccurrences(of: " PDF", with: "", options: [.caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func canonicalKey(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return (components?.url ?? url).absoluteString.lowercased()
    }

    private static func readableTitle(for url: URL, fallback: String) -> String {
        let raw = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? ""
        let clean = raw
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count >= 4 ? clean.capitalized : fallback
    }
}


enum NoviPresentationCleaner {
    private static let strongAdminPhrases = [
        "office hours", "office:", "contact information", "contact info",
        "email:", "e-mail:", "phone:", "zoom link", "instructor:", "professor:",
        "assistant professor", "associate professor", "department of", "lecturer:",
        "about the instructor", "about your instructor", "meet your instructor",
        "meet the lecturer", "meet the professor", "about me", "research interests",
        "grading policy", "grading scale", "grade breakdown", "grade distribution",
        "course grading", "assessment policy", "assessment overview", "attendance policy",
        "late policy", "late work", "homework policy", "assignment policy",
        "assignments", "homeworks", "coursework", "midterm", "final exam",
        "academic integrity", "academic honesty", "plagiarism", "cheating",
        "generative ai", "chatgpt", "artificial intelligence policy", "ai policy",
        "ai use policy", "acceptable use of ai", "technology policy",
        "required textbook", "required text", "recommended textbook",
        "course logistics", "course orientation", "course introduction", "course overview",
        "course information", "course description", "how this course works",
        "course schedule", "semester schedule", "important dates", "due dates",
        "course policies", "syllabus", "student responsibilities", "class expectations",
        "student expectations", "class rules", "learning management system",
        "canvas site", "blackboard site", "moodle", "course website",
        "prerequisites for this course", "accessibility statement", "accommodations",
        "learning objectives", "learning outcomes", "module overview", "agenda",
        "what we will cover", "what we'll cover", "today's objectives"
    ]

    private static let adminWords = [
        "office", "email", "instructor", "lecturer", "professor", "grading", "grade",
        "attendance", "homework", "assignment", "deadline", "policy", "syllabus",
        "textbook", "semester", "integrity", "plagiarism", "chatgpt", "zoom",
        "midterm", "exam", "coursework", "contact", "orientation", "logistics",
        "accommodation", "objectives", "outcomes"
    ]

    static func cleanedPDFData(
        _ data: Data,
        topic: String
    ) -> Data {
        guard let document = PDFDocument(data: data),
              document.pageCount >= 4 else {
            return data
        }

        let topicWords = meaningfulWords(topic)
        let total = document.pageCount
        let texts = (0..<total).map { index -> String in
            guard let page = document.page(at: index) else { return "" }
            return normalized(page.string ?? "")
        }

        var removeIndexes = Set<Int>()
        for index in 0..<total {
            if shouldRemove(
                text: texts[index],
                index: index,
                total: total,
                topicWords: topicWords
            ) {
                removeIndexes.insert(index)
            }
        }

        // The regression was caused by accepting a whole course deck whose real lesson did
        // not begin until well after orientation/policy pages. Find the first substantive
        // topic page and strip every non-teaching page before it. Novi should open on material,
        // not on the lecturer, syllabus, AI policy, or an agenda.
        let openingSearchLimit = min(total, 20)
        if let firstTeachingIndex = (0..<openingSearchLimit).first(where: { index in
            !removeIndexes.contains(index)
                && isSubstantiveTeachingText(texts[index], topicWords: topicWords)
        }) {
            for index in 0..<firstTeachingIndex {
                if !isSubstantiveTeachingText(texts[index], topicWords: topicWords) {
                    removeIndexes.insert(index)
                }
            }
        }

        // Never over-clean a deck into something unusable. In that case the focused-deck
        // gate below rejects the web deck and Novi uses its subject-specific generated deck.
        guard total - removeIndexes.count >= 3 else {
            return data
        }

        for index in removeIndexes.sorted(by: >) {
            document.removePage(at: index)
        }

        return document.dataRepresentation() ?? data
    }

    /// Returns only a deck that now starts with real teaching material. A web presentation
    /// that remains administrative after cleanup is deliberately rejected so the generated
    /// subject deck wins instead of showing irrelevant course housekeeping.
    static func focusedPDFData(
        _ data: Data,
        topic: String,
        maximumPages: Int? = nil
    ) -> Data? {
        let cleaned = cleanedPDFData(data, topic: topic)
        guard let document = PDFDocument(data: cleaned),
              document.pageCount >= 3 else { return nil }

        let topicWords = meaningfulWords(topic)
        let sampleCount = min(document.pageCount, 10)
        var substantive = 0
        var administrative = 0
        var topicPages = 0

        for index in 0..<sampleCount {
            let text = normalized(document.page(at: index)?.string ?? "")
            if shouldRemove(text: text, index: index, total: document.pageCount, topicWords: topicWords) {
                administrative += 1
            }
            if isSubstantiveTeachingText(text, topicWords: topicWords) {
                substantive += 1
            }
            if topicWords.contains(where: { text.contains($0) }) {
                topicPages += 1
            }
        }

        // At most one residual housekeeping page may survive in the first ten pages.
        guard administrative <= 1 else { return nil }

        // The cleaned opening must actually teach. This is intentionally stricter than the
        // old search score because a generic university course deck is worse than Novi's
        // own focused fallback slides.
        guard substantive >= min(3, sampleCount) else { return nil }
        if !topicWords.isEmpty, topicPages == 0 { return nil }

        let firstTwo = (0..<min(2, document.pageCount)).map {
            normalized(document.page(at: $0)?.string ?? "")
        }
        guard firstTwo.contains(where: { isSubstantiveTeachingText($0, topicWords: topicWords) }) else {
            return nil
        }

        if let maximumPages, document.pageCount > maximumPages {
            // Keep the lesson-sized opening after administrative cleanup. Retrieval should
            // respect the student's requested lesson length instead of exposing a textbook.
            for index in stride(from: document.pageCount - 1, through: maximumPages, by: -1) {
                document.removePage(at: index)
            }
        }
        return document.dataRepresentation() ?? cleaned
    }

    private static func shouldRemove(
        text: String,
        index: Int,
        total: Int,
        topicWords: [String]
    ) -> Bool {
        let topicHits = topicWords.filter { text.contains($0) }.count
        let phraseHits = strongAdminPhrases.filter { text.contains($0) }.count
        let adminWordHits = adminWords.filter { text.contains($0) }.count

        if phraseHits >= 2 { return true }
        if phraseHits >= 1 && adminWordHits >= 1 { return true }
        if adminWordHits >= 5 { return true }

        let biographySignals = [
            "assistant professor", "associate professor", "professor of", "department of",
            "research interests", "office:", "phone:", "email:", "office hours",
            "meet the lecturer", "meet the professor", "about the instructor"
        ].filter { text.contains($0) }.count
        if biographySignals >= 2 { return true }

        let policySignals = [
            "grading", "attendance", "assignment", "homework", "academic integrity",
            "chatgpt", "generative ai", "textbook", "semester schedule", "due date",
            "course policy", "late work", "accommodation", "assessment"
        ].filter { text.contains($0) }.count
        if policySignals >= 2 { return true }
        if policySignals >= 1 && index < min(total, 15) && text.count < 1_100 { return true }

        // Opening meta-slides are not lesson content. A real topic title can survive only if
        // it also contains enough actual explanatory content to qualify as substantive.
        if index < min(total, 10) {
            let fillerSignals = [
                "welcome", "course overview", "course information", "course description",
                "course objectives", "learning objectives", "learning outcomes", "module overview",
                "agenda", "what we will cover", "what we'll cover", "today's objectives",
                "administrative", "logistics", "orientation", "about the instructor"
            ].filter { text.contains($0) }.count
            if fillerSignals >= 1 { return true }
            if index == 0 && text.count < 170 { return true }
            if text.contains("introduction") && topicHits == 0 && text.count < 500 { return true }
        }

        if index >= max(0, total - 4) && text.count < 300 {
            let ending = [
                "thank you", "questions?", "any questions", "contact me", "office hours",
                "references", "acknowledgements"
            ].contains { text.contains($0) }
            if ending { return true }
        }

        return false
    }

    private static func isSubstantiveTeachingText(
        _ text: String,
        topicWords: [String]
    ) -> Bool {
        guard text.count >= 75 else { return false }
        let phraseHits = strongAdminPhrases.filter { text.contains($0) }.count
        let adminWordHits = adminWords.filter { text.contains($0) }.count
        guard phraseHits == 0, adminWordHits <= 2 else { return false }

        if topicWords.isEmpty { return text.count >= 120 }
        let topicHits = topicWords.filter { text.contains($0) }.count
        if topicHits >= 1 { return true }

        // Once a deck is clearly subject-focused, later mechanism/example slides may omit the
        // exact lesson title. Dense explanatory text with no administrative signal may stay.
        return text.count >= 220
    }

    private static func normalized(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(
                of: #"\s+"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func meaningfulWords(_ value: String) -> [String] {
        let stop: Set<String> = [
            "the", "and", "for", "with", "from", "into", "introduction",
            "intro", "course", "lesson", "basics", "basic", "overview"
        ]
        var seen = Set<String>()
        return value.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { String($0) }
            .filter {
                $0.count >= 4
                    && !stop.contains($0)
                    && seen.insert($0).inserted
            }
    }
}

struct NoviRemotePresentationView: View {
    let resource: NoviTeachingPresentationResource
    let title: String
    let fallbackSlides: [LessonSlide]

    @State private var localURL: URL?
    @State private var loadFailed = false

    var body: some View {
        Group {
            if let localURL {
                ImportedPresentationViewer(url: localURL, title: title)
            } else if loadFailed {
                VStack(spacing: 12) {
                    PresentationViewer(slides: fallbackSlides, title: title)
                    HStack(spacing: 10) {
                        Image(systemName: "network.slash")
                        Text("The retrieved presentation could not be loaded. The deck below is a clearly labelled Novi-generated fallback, not the web source.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 18)
                }
            } else {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("Loading teaching presentation…")
                        .font(.headline)
                    Text(resource.source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .task { await download() }
            }
        }
    }

    @MainActor
    private func download() async {
        guard let remote = URL(string: resource.url),
              NoviRemoteResourceSafety.isSafePublicHTTPSURL(remote) else {
            loadFailed = true
            return
        }
        var request = URLRequest(url: remote)
        request.timeoutInterval = 18
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<400).contains(http.statusCode),
                  data.count > 1024,
                  data.count < NoviRemoteResourceSafety.maximumPresentationBytes,
                  data.prefix(4) == Data("%PDF".utf8) else {
                loadFailed = true
                return
            }
            guard let cleanedData = NoviPresentationCleaner.focusedPDFData(
                data,
                topic: resource.topic ?? title,
                maximumPages: resource.maximumPages
            ) else {
                // Do not show a lecturer/syllabus/policy-heavy course deck merely because
                // it was downloadable. The subject-specific generated slides are better.
                loadFailed = true
                return
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("novi-teaching-\(UUID().uuidString).pdf")
            try cleanedData.write(to: url, options: .atomic)
            localURL = url
        } catch {
            loadFailed = true
        }
    }
}

private enum NoviCompleteLessonTab: String, CaseIterable, Identifiable {
    case slides = "Slides"
    case teach = "Teach"
    case video = "Video"
    case recap = "Recap"
    var id: String { rawValue }
}

struct NoviCompleteLessonView: View {
    let package: NoviGeneratedLessonPackage
    let title: String
    let audience: String
    @State private var tab: NoviCompleteLessonTab = .slides

    var body: some View {
        VStack(spacing: 0) {
            Picker("Lesson section", selection: $tab) {
                ForEach(NoviCompleteLessonTab.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            Divider()

            Group {
                switch tab {
                case .slides:
                    let fallbackSlides = LessonContentParser.slides(from: package.slidesText)
                    VStack(spacing: 0) {
                        if let presentation = package.presentation {
                            HStack(spacing: 8) {
                                Label("Found on Web", systemImage: "globe")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.accentColor)
                                Text(presentation.source)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if let format = presentation.format {
                                    Text(format)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(Color.secondary.opacity(0.10), in: Capsule())
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            Divider()
                            NoviRemotePresentationView(
                                resource: presentation,
                                title: title,
                                fallbackSlides: fallbackSlides
                            )
                        } else {
                            HStack {
                                Label("Generated by Novi", systemImage: "sparkles")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            Divider()
                            PresentationViewer(slides: fallbackSlides, title: title)
                        }
                    }
                case .teach:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Interactive teaching script", systemImage: "person.wave.2")
                                .font(.title2.bold())
                            Text(NoviDisplayText.clean(package.teachingScript))
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(24)
                        .frame(maxWidth: 900, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                case .video:
                    VideoLessonFinderView(
                        topic: package.videoQuery.isEmpty ? title : package.videoQuery,
                        audience: audience
                    )
                case .recap:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Conclusion & recap", systemImage: "checkmark.seal.fill")
                                .font(.title2.bold())
                            Text(NoviDisplayText.clean(package.summary))
                                .font(.body)
                                .lineSpacing(5)
                                .textSelection(.enabled)
                        }
                        .padding(24)
                        .frame(maxWidth: 900, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        }
    }
}
