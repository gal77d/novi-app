import SwiftUI
import UIKit
import PencilKit
import Foundation

// MARK: - AI Notes models

struct NoviAINoteBlock: Codable, Equatable {
    enum Kind: String, Codable {
        case section
        case bullet
        case definition
        case process
        case example
        case compare
        case formula
        case key
        case arrow
        case visual
    }

    var kind: Kind
    var text: String
}

struct NoviAINotePage: Codable, Equatable {
    var title: String
    var blocks: [NoviAINoteBlock]

    var plainText: String {
        var lines = [title]
        for block in blocks {
            switch block.kind {
            case .section:
                lines.append(block.text)
            case .bullet:
                lines.append("• " + block.text)
            case .definition:
                lines.append(block.text)
            case .process:
                lines.append(block.text)
            case .example:
                lines.append("Example: " + block.text)
            case .compare:
                lines.append(block.text)
            case .formula:
                lines.append(block.text)
            case .key:
                lines.append("Key: " + block.text)
            case .arrow:
                lines.append(block.text)
            case .visual:
                lines.append("Visual: " + block.text)
            }
        }
        return lines.joined(separator: "\n")
    }
}

struct NoviAINoteDocument: Codable, Equatable {
    var pages: [NoviAINotePage]
    var density: NoviAINoteDensity

    var plainText: String {
        pages.map(\.plainText).joined(separator: "\n\n")
    }
}

enum NoviAINoteDensity: String, CaseIterable, Identifiable, Codable {
    case concise = "Concise"
    case balanced = "Balanced"
    case detailed = "Detailed"

    var id: String { rawValue }

    var instruction: String {
        switch self {
        case .concise:
            return "Keep only the highest-yield 5-7 academic ideas. Use compact note fragments, not prose. Aim for a single elegant revision page with strong hierarchy and almost no repetition."
        case .balanced:
            return "Create complete everyday class notes: roughly 10-16 academic ideas, including the main definitions, mechanisms, relationships, examples, formulas, comparisons, and useful distinctions. Explain enough to study from later, but stay visually clean."
        case .detailed:
            return "Preserve EVERY distinct substantive academic idea stated in the lecture. Split combined ideas so details are not lost. Include definitions, facts, mechanisms, steps, examples, comparisons, formulas, caveats, exceptions, qualifications, and lecturer emphasis. Omit only filler, logistics, false starts, and true repetition. Use as many pages as needed."
        }
    }
}

// MARK: - Transcript -> high quality notes document

@MainActor
enum NoviAINotesEngine {
    private enum LedgerKind: String {
        case section
        case definition
        case fact
        case process
        case relation
        case example
        case compare
        case formula
        case key
    }

    private struct LedgerItem: Equatable {
        var kind: LedgerKind
        var text: String
    }

    private struct LedgerResult {
        var title: String
        var items: [LedgerItem]
    }

    private struct InterpretationResult {
        var title: String
        var items: [LedgerItem]
        var verificationQueries: [String]
    }

    private struct FlatResult {
        var title: String
        var blocks: [NoviAINoteBlock]
    }

    // MARK: Public entry point

    static func generate(from transcript: String, density: NoviAINoteDensity) async throws -> NoviAINoteDocument {
        let cleaned = normalizeTranscript(transcript)
        guard cleaned.split(whereSeparator: { $0.isWhitespace }).count >= 20 else {
            throw NSError(
                domain: "NoviAI",
                code: 140,
                userInfo: [NSLocalizedDescriptionKey: "Novi needs a little more lecture transcript before it can design useful notes."]
            )
        }

        // AI Notes deliberately uses its own comprehension pipeline instead of NoviAI.contextForModel.
        // contextForModel is excellent for chat, but it summarizes long input. Notes need to preserve
        // academic coverage while being able to reject coughs, false starts and ASR mistakes first.
        let verifiedLedger = try await buildVerifiedLedger(from: cleaned, density: density)
        return try await designDocument(from: verifiedLedger, density: density)
    }

    // MARK: Stage 1 — understand speech before making notes

    private static func buildVerifiedLedger(from transcript: String, density: NoviAINoteDensity) async throws -> LedgerResult {
        let chunkSize: Int
        switch density {
        case .concise: chunkSize = 5_600
        case .balanced: chunkSize = 4_900
        case .detailed: chunkSize = 4_300
        }

        let chunks = transcriptChunks(transcript, targetCharacters: chunkSize)
        var title = ""
        var allItems: [LedgerItem] = []

        for (index, chunk) in chunks.enumerated() {
            let interpretation = try await interpretChunk(
                chunk,
                chunkNumber: index + 1,
                chunkCount: chunks.count,
                density: density
            )
            if title.isEmpty, !interpretation.title.isEmpty { title = interpretation.title }

            // Ground only claims/terms the comprehension pass itself considers uncertain or
            // important enough to verify. Network lookup is best-effort; lack of internet never
            // breaks note generation. The second pass becomes more conservative if evidence is absent.
            let evidence = await webEvidence(
                for: interpretation.verificationQueries,
                subject: interpretation.title.isEmpty ? title : interpretation.title
            )

            let audited = try await auditInterpretation(
                sourceChunk: chunk,
                interpretation: interpretation,
                evidence: evidence,
                density: density
            )
            if title.isEmpty, !audited.title.isEmpty { title = audited.title }
            allItems.append(contentsOf: audited.items)
        }

        var merged = LedgerResult(
            title: bestTitle(title, fallback: firstLedgerHeading(allItems)),
            items: deduplicateLedger(allItems)
        )

        guard !merged.items.isEmpty else {
            throw NSError(
                domain: "NoviAI",
                code: 141,
                userInfo: [NSLocalizedDescriptionKey: "Novi could not identify enough reliable academic content in this lecture yet."]
            )
        }

        // Stage 3 — whole-lecture consistency audit. This is intentionally separate from the
        // chunk passes so a term that looked plausible locally but is wrong for the overall subject
        // can still be removed or corrected before it ever reaches the page.
        merged = try await globalAudit(merged, density: density)
        merged.items = deduplicateLedger(merged.items)
        return merged
    }

    private static func interpretChunk(
        _ source: String,
        chunkNumber: Int,
        chunkCount: Int,
        density: NoviAINoteDensity
    ) async throws -> InterpretationResult {
        let instructions = """
        You are the comprehension layer for Novi AI Notes. The input is AUTOMATIC SPEECH RECOGNITION from a live lecture, not a trustworthy manuscript.

        Your job is to understand the lecturer's intended academic meaning BEFORE any notes are written.

        CRITICAL RULES:
        - The transcript can contain coughs, throat-clearing, laughter, background voices, accidental sounds, half-words, repeated words, false starts, filler, and recognition hallucinations. NEVER turn those into academic content.
        - A word appearing in the transcript is not proof that it is a real term. Judge it against the surrounding sentence AND the overall academic subject.
        - Resolve obvious ASR errors only when the intended term is strongly supported by context. Example: in cell biology, a garbled word such as “vatoplasm” next to “reactions in the cell” is likely “cytoplasm”; “nuclear” used as the name of the DNA-containing cell structure is likely “nucleus”.
        - If you cannot identify a garbled word confidently, DROP that point rather than inventing a meaning.
        - Treat the lecturer as a useful source, not an infallible source. If a claim sounds scientifically/historically/mathematically wrong or internally inconsistent, flag it for verification instead of automatically preserving it.
        - Preserve exact numbers, formulas and named entities only when they are clear enough to trust.
        - Ignore lesson management: “today we’ll talk about…”, “next thing…”, “write this down…”, timestamps, recording comments, jokes unrelated to content, and conversational scaffolding.
        - Rewrite retained ideas in canonical academic language. Never copy the lecturer's spoken phrasing merely because it is grammatical.
        - Do not add a new academic fact merely because you know it. This pass is interpretation, not textbook expansion.

        Output ONLY these line types:
        SUBJECT: specific academic topic
        SECTION: short subtopic heading
        DEF: Term — concise meaning/role
        FACT: one academic fact
        PROCESS: one process step
        RELATION: A → B or another compact relationship
        EXAMPLE: example actually present in the lecture
        COMPARE: comparison actually supported by the lecture
        FORMULA: equation/rule actually present in the lecture
        KEY: strongly emphasized academic takeaway
        VERIFY: short search-style query for a term or claim that should be checked before it is trusted

        VERIFY is NOT a note. Use it for: suspicious terminology, likely ASR corrections, questionable factual claims, ambiguous named entities, or an important technical claim where external grounding would prevent a bad note.
        Use at most 4 VERIFY lines for this chunk. No markdown, commentary, confidence essays, IGNORE lines, or transcript quotations.
        """

        let coverage: String
        switch density {
        case .concise:
            coverage = "Extract the strongest academic ideas from this chunk. It is okay to omit low-value detail, but never preserve noise just to fill space."
        case .balanced:
            coverage = "Capture the important academic content thoroughly: definitions, mechanisms, relationships, examples, comparisons, formulas and useful distinctions."
        case .detailed:
            coverage = "Capture EVERY distinct substantive academic idea that can be understood reliably. Split compound statements so no real academic detail is lost. Omit only repetition, nonacademic speech and genuinely uncertain material."
        }

        let prompt = """
        LECTURE CHUNK \(chunkNumber) OF \(chunkCount)
        MODE: \(density.rawValue)
        COVERAGE: \(coverage)

        RAW ASR TRANSCRIPT:
        \(source)
        """

        let raw = try await NoviAI.performResponse(instructions: instructions, prompt: prompt)
        var result = parseInterpretation(raw)

        if result.items.isEmpty {
            let retry = try await NoviAI.performResponse(
                instructions: instructions,
                prompt: "The previous response was not parseable. Re-read the speech carefully and return only the required prefixed lines. Do not rescue uncertain/noisy words.\n\n" + source
            )
            result = parseInterpretation(retry)
        }

        guard !result.items.isEmpty else {
            throw NSError(
                domain: "NoviAI",
                code: 142,
                userInfo: [NSLocalizedDescriptionKey: "Novi could not reliably understand enough academic content in this part of the lecture. Tap Regenerate to try again."]
            )
        }
        return result
    }

    // MARK: Stage 2 — verify/correct, never blindly trust the transcript

    private static func auditInterpretation(
        sourceChunk: String,
        interpretation: InterpretationResult,
        evidence: String,
        density: NoviAINoteDensity
    ) async throws -> LedgerResult {
        let draftLedger = serializeLedger(LedgerResult(title: interpretation.title, items: interpretation.items))
        let evidenceText = evidence.isEmpty
            ? "[No external lookup result was available. Be conservative: omit anything you cannot validate from strong academic knowledge and context.]"
            : evidence

        let instructions = """
        You are Novi's academic verification editor. You receive (1) raw ASR speech, (2) a draft interpretation, and sometimes (3) short reference evidence retrieved from an external encyclopedia.

        Produce a CLEAN concept ledger that is safe to turn into study notes.

        PRIORITY ORDER:
        1. Established academic meaning and strong reference evidence.
        2. Clear intended meaning from the lecture context.
        3. Literal ASR wording LAST.

        NON-NEGOTIABLE QUALITY GATE:
        - Remove coughs, sound artifacts, nonsense words, accidental fragments, filler, duplicated ideas and irrelevant speech.
        - Never keep a malformed technical word simply because the transcript said it.
        - Correct an obvious recognition error when the intended standard term is unambiguous from subject + context + evidence.
        - If a term/claim remains uncertain after checking, OMIT IT. A missing uncertain bullet is better than a confidently wrong note.
        - If the lecturer states something clearly incorrect and the correction is basic, established and unambiguous, use the established correction. Do NOT add unrelated textbook facts.
        - If a claim is controversial, context-dependent, advanced enough that a simple correction would be unsafe, omit it rather than pretending certainty.
        - Never treat reference text as permission to expand the lecture. Reference evidence exists only to verify/correct what the lecture was trying to say.
        - Keep compact canonical study language, not spoken sentences.
        - Do not output an item whose grammar or terminology sounds broken.

        Return ONLY:
        TITLE: specific topic
        SECTION: short heading
        DEF: Term — meaning/role
        FACT: compact fact
        PROCESS: one process step
        RELATION: relationship
        EXAMPLE: source-supported example
        COMPARE: source-supported comparison
        FORMULA: source-supported formula/rule
        KEY: important takeaway

        No VERIFY lines, markdown, commentary, warnings, or citations in the notes.
        """

        let prompt = """
        MODE: \(density.rawValue)

        RAW ASR SPEECH (may contain errors/noise):
        \(sourceChunk)

        DRAFT INTERPRETATION:
        \(draftLedger)

        REFERENCE EVIDENCE (verification only; never use it to add unrelated content):
        \(evidenceText)
        """

        let raw = try await NoviAI.performResponse(instructions: instructions, prompt: prompt)
        var result = parseLedger(raw)

        if result.items.isEmpty {
            // Fail safe: use the already interpreted ledger rather than falling back to raw speech.
            result = LedgerResult(title: interpretation.title, items: interpretation.items)
        }
        result.items = result.items.filter { item in
            !isLectureMeta(item.text) && !looksLikeObviousNoise(item.text)
        }
        result.items = deduplicateLedger(result.items)
        return result
    }

    // MARK: Stage 3 — whole lecture audit

    private static func globalAudit(_ ledger: LedgerResult, density: NoviAINoteDensity) async throws -> LedgerResult {
        let compact = serializeLedger(ledger)
        let chunks = textChunks(compact, targetCharacters: 7_200)
        var auditedItems: [LedgerItem] = []
        var title = ledger.title

        for chunk in chunks {
            let instructions = """
            You are the final quality-control editor for generated academic notes. The input has already been interpreted and verified once.

            Inspect it for failures that only become obvious when seeing the broader subject:
            - malformed or invented-looking technical words
            - one-off nonsense likely caused by a cough/background sound
            - a term that is grammatically possible but wrong for this subject
            - contradictions between nearby items
            - duplicated ideas
            - sentence fragments that do not make academic sense
            - generic filler or claims that merely describe the lesson

            Correct only high-confidence standard terminology. Otherwise remove the questionable item. Never add new subject matter. Preserve all reliable academic ideas, especially in Detailed mode.

            Return ONLY TITLE / SECTION / DEF / FACT / PROCESS / RELATION / EXAMPLE / COMPARE / FORMULA / KEY lines. No commentary.
            """

            let raw = try await NoviAI.performResponse(
                instructions: instructions,
                prompt: "MODE: \(density.rawValue)\n\nVERIFIED LEDGER TO AUDIT:\n\(chunk)"
            )
            let parsed = parseLedger(raw)
            if !parsed.title.isEmpty { title = parsed.title }
            auditedItems.append(contentsOf: parsed.items)
        }

        let cleaned = deduplicateLedger(auditedItems.isEmpty ? ledger.items : auditedItems)
            .filter { !looksLikeObviousNoise($0.text) && !isLectureMeta($0.text) }

        return LedgerResult(
            title: bestTitle(title, fallback: ledger.title),
            items: cleaned.isEmpty ? ledger.items : cleaned
        )
    }

    // MARK: Stage 4 — editorial design from VERIFIED knowledge only

    private static func designDocument(from ledger: LedgerResult, density: NoviAINoteDensity) async throws -> NoviAINoteDocument {
        switch density {
        case .detailed:
            // For Detailed, preserve the verified ledger directly. Another creative compression pass
            // would risk dropping coverage. The renderer already understands each semantic block kind.
            let blocks = polishedDeduplication(blocks(from: ledger.items))
            let pages = paginate(
                title: bestTitle(ledger.title, fallback: firstUsefulHeading(in: blocks)),
                blocks: splitOverlongBlocks(blocks),
                capacity: 7.8
            )
            return NoviAINoteDocument(pages: pages, density: .detailed)

        case .concise, .balanced:
            let ledgerText = serializeLedger(ledger)
            let instructions = """
            You are Novi's editorial note designer. Your source is a VERIFIED academic concept ledger, not a transcript.

            Turn it into beautiful, compact iPad study notes.
            - Do not reconstruct spoken sentences.
            - Do not invent or expand subject matter.
            - Use short canonical study language.
            - Prefer definitions, compact facts, arrows, comparisons and process steps over prose.
            - Keep terminology exactly as verified by the ledger.
            - Every output line must make sense when read alone.
            - Avoid generic takeaways such as “understanding this is important”.

            Return ONLY:
            TITLE: specific title, never “Lecture Notes”
            SECTION: short heading
            DEFINITION: Term — compact meaning/role
            BULLET: one compact fact
            PROCESS: one process step
            EXAMPLE: source-supported example
            COMPARE: compact comparison
            FORMULA: equation/rule
            KEY: genuinely high-value takeaway
            ARROW: A → B relationship
            VISUAL: short concept name ONLY when a small educational diagram would genuinely improve understanding (for example: cell, nucleus, cytoplasm, atom, molecule, force, timeline). Use at most 2 per page-worth of notes.

            One line = one idea. No markdown or commentary.
            """

            let prompt = """
            VERIFIED CONCEPT LEDGER:
            \(ledgerText)

            NOTE MODE:
            \(density.instruction)
            """

            let raw = try await NoviAI.performResponse(instructions: instructions, prompt: prompt)
            var parsed = parseFlat(raw, fallbackTitle: ledger.title)
            if parsed.blocks.isEmpty {
                parsed = FlatResult(title: ledger.title, blocks: blocks(from: ledger.items))
            }

            parsed.blocks = addHelpfulVisuals(to: splitOverlongBlocks(polishedDeduplication(parsed.blocks)), title: parsed.title.isEmpty ? ledger.title : parsed.title)
            let maxContent = density == .concise ? 8 : 18
            let capacity = density == .concise ? 7.0 : 7.8
            let limited = limitContent(parsed.blocks, to: maxContent)
            let title = bestTitle(parsed.title, fallback: ledger.title)
            return NoviAINoteDocument(pages: paginate(title: title, blocks: limited, capacity: capacity), density: density)
        }
    }

    // MARK: Best-effort external grounding

    /// Uses Wikipedia's public MediaWiki search API as a lightweight source of truth for
    /// suspicious terms/claims. This is intentionally optional: if offline, slow or blocked,
    /// Novi continues with a stricter on-device audit instead of failing the feature.
    private static func webEvidence(for queries: [String], subject: String) async -> String {
        var unique: [String] = []
        for raw in queries {
            let clean = academicClean(raw)
            guard clean.count >= 3 else { continue }
            if !unique.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
                unique.append(clean)
            }
            if unique.count >= 4 { break }
        }
        guard !unique.isEmpty else { return "" }

        var evidence: [String] = []
        for query in unique {
            if let result = await wikipediaLookup(query: query, subject: subject) {
                evidence.append(result)
            }
        }
        return evidence.joined(separator: "\n\n")
    }

    private static func wikipediaLookup(query: String, subject: String) async -> String? {
        var components = URLComponents(string: "https://en.wikipedia.org/w/api.php")
        let combined = subject.isEmpty ? query : "\(query) \(subject)"
        components?.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrsearch", value: combined),
            URLQueryItem(name: "gsrlimit", value: "1"),
            URLQueryItem(name: "prop", value: "extracts"),
            URLQueryItem(name: "exintro", value: "1"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "exsentences", value: "3"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2")
        ]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 5.0
        request.setValue("Novi/6.4.4 AI Notes academic verification", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            guard
                let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let queryObject = object["query"] as? [String: Any],
                let pages = queryObject["pages"] as? [[String: Any]],
                let first = pages.first,
                let title = first["title"] as? String,
                let extract = first["extract"] as? String
            else { return nil }

            let cleanExtract = extract.replacingOccurrences(of: "\n", with: " ")
            guard cleanExtract.count >= 30 else { return nil }
            return "REFERENCE for \"\(query)\": \(title) — \(String(cleanExtract.prefix(900)))"
        } catch {
            return nil
        }
    }

    // MARK: Visual study-note planning

    private static func addHelpfulVisuals(to blocks: [NoviAINoteBlock], title: String) -> [NoviAINoteBlock] {
        var output: [NoviAINoteBlock] = []
        var visualKeys = Set<String>()
        let corpus = ([title] + blocks.map(\.text)).joined(separator: " ").lowercased()

        func keyFor(_ text: String) -> String? {
            let t = text.lowercased()
            if t.contains("nucleus") || t.contains("cytoplasm") || t.contains("cell membrane") || t.contains("cell wall") || t.contains("chloroplast") || t.contains("organelle") || corpus.contains("cell biology") { return "cell" }
            if t.contains("atom") || t.contains("electron") || t.contains("nucleus") && corpus.contains("chem") { return "atom" }
            if t.contains("molecule") || t.contains("bond") { return "molecule" }
            if t.contains("force") || t.contains("velocity") || t.contains("acceleration") { return "force" }
            if t.contains("timeline") || t.contains("century") || t.contains("war") || t.contains("revolution") { return "timeline" }
            return nil
        }

        for block in blocks {
            output.append(block)
            guard visualKeys.count < 2 else { continue }
            if block.kind == .visual {
                let key = keyFor(block.text) ?? block.text.lowercased()
                if !visualKeys.contains(key) { visualKeys.insert(key) }
                continue
            }
            if block.kind == .definition || block.kind == .section || block.kind == .key {
                if let key = keyFor(block.text), !visualKeys.contains(key) {
                    visualKeys.insert(key)
                    output.append(NoviAINoteBlock(kind: .visual, text: key))
                }
            }
        }
        return output
    }

    // MARK: Parsing

    private static func parseInterpretation(_ raw: String) -> InterpretationResult {
        var title = ""
        var items: [LedgerItem] = []
        var verificationQueries: [String] = []

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = cleanValue(rawLine)
            guard !line.isEmpty, !line.hasPrefix("```") else { continue }
            let upper = line.uppercased()

            if upper.hasPrefix("SUBJECT:") {
                let value = academicClean(String(line.dropFirst(8)))
                if !value.isEmpty { title = value }
            } else if upper.hasPrefix("TITLE:") {
                let value = academicClean(String(line.dropFirst(6)))
                if !value.isEmpty { title = value }
            } else if upper.hasPrefix("SECTION:") {
                appendLedger(.section, String(line.dropFirst(8)), to: &items)
            } else if upper.hasPrefix("DEF:") {
                appendLedger(.definition, String(line.dropFirst(4)), to: &items)
            } else if upper.hasPrefix("FACT:") {
                appendLedger(.fact, String(line.dropFirst(5)), to: &items)
            } else if upper.hasPrefix("PROCESS:") {
                appendLedger(.process, String(line.dropFirst(8)), to: &items)
            } else if upper.hasPrefix("RELATION:") {
                appendLedger(.relation, String(line.dropFirst(9)), to: &items)
            } else if upper.hasPrefix("EXAMPLE:") {
                appendLedger(.example, String(line.dropFirst(8)), to: &items)
            } else if upper.hasPrefix("COMPARE:") {
                appendLedger(.compare, String(line.dropFirst(8)), to: &items)
            } else if upper.hasPrefix("FORMULA:") {
                appendLedger(.formula, String(line.dropFirst(8)), to: &items)
            } else if upper.hasPrefix("KEY:") {
                appendLedger(.key, String(line.dropFirst(4)), to: &items)
            } else if upper.hasPrefix("VERIFY:") {
                let value = academicClean(String(line.dropFirst(7)))
                if value.count >= 3, !verificationQueries.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
                    verificationQueries.append(String(value.prefix(150)))
                }
            }
        }

        return InterpretationResult(
            title: bestTitle(title, fallback: firstLedgerHeading(items)),
            items: deduplicateLedger(items),
            verificationQueries: Array(verificationQueries.prefix(4))
        )
    }

    private static func parseLedger(_ raw: String) -> LedgerResult {
        var title = ""
        var items: [LedgerItem] = []

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = cleanValue(rawLine)
            guard !line.isEmpty, !line.hasPrefix("```") else { continue }
            let upper = line.uppercased()

            if upper.hasPrefix("TITLE:") {
                let value = academicClean(String(line.dropFirst(6)))
                if !value.isEmpty { title = value }
            } else if upper.hasPrefix("SUBJECT:") {
                let value = academicClean(String(line.dropFirst(8)))
                if !value.isEmpty { title = value }
            } else if upper.hasPrefix("SECTION:") {
                appendLedger(.section, String(line.dropFirst(8)), to: &items)
            } else if upper.hasPrefix("DEF:") {
                appendLedger(.definition, String(line.dropFirst(4)), to: &items)
            } else if upper.hasPrefix("FACT:") {
                appendLedger(.fact, String(line.dropFirst(5)), to: &items)
            } else if upper.hasPrefix("PROCESS:") {
                appendLedger(.process, String(line.dropFirst(8)), to: &items)
            } else if upper.hasPrefix("RELATION:") {
                appendLedger(.relation, String(line.dropFirst(9)), to: &items)
            } else if upper.hasPrefix("EXAMPLE:") {
                appendLedger(.example, String(line.dropFirst(8)), to: &items)
            } else if upper.hasPrefix("COMPARE:") {
                appendLedger(.compare, String(line.dropFirst(8)), to: &items)
            } else if upper.hasPrefix("FORMULA:") {
                appendLedger(.formula, String(line.dropFirst(8)), to: &items)
            } else if upper.hasPrefix("KEY:") {
                appendLedger(.key, String(line.dropFirst(4)), to: &items)
            }
        }

        let cleanedItems = deduplicateLedger(items)
        return LedgerResult(title: bestTitle(title, fallback: firstLedgerHeading(cleanedItems)), items: cleanedItems)
    }

    private static func parseFlat(_ raw: String, fallbackTitle: String) -> FlatResult {
        var title = fallbackTitle
        var blocks: [NoviAINoteBlock] = []

        for rawLine in raw.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("```") { continue }
            if line.hasPrefix("- ") { line.removeFirst(2) }
            if line.hasPrefix("* ") { line.removeFirst(2) }

            let upper = line.uppercased()
            if upper.hasPrefix("TITLE:") {
                let value = academicClean(String(line.dropFirst(6)))
                if !value.isEmpty { title = value }
            } else if upper.hasPrefix("SECTION:") {
                appendBlock(.section, String(line.dropFirst(8)), to: &blocks)
            } else if upper.hasPrefix("DEFINITION:") {
                appendBlock(.definition, String(line.dropFirst(11)), to: &blocks)
            } else if upper.hasPrefix("BULLET:") {
                appendBlock(.bullet, String(line.dropFirst(7)), to: &blocks)
            } else if upper.hasPrefix("PROCESS:") {
                appendBlock(.process, String(line.dropFirst(8)), to: &blocks)
            } else if upper.hasPrefix("EXAMPLE:") {
                appendBlock(.example, String(line.dropFirst(8)), to: &blocks)
            } else if upper.hasPrefix("COMPARE:") {
                appendBlock(.compare, String(line.dropFirst(8)), to: &blocks)
            } else if upper.hasPrefix("FORMULA:") {
                appendBlock(.formula, String(line.dropFirst(8)), to: &blocks)
            } else if upper.hasPrefix("KEY:") {
                appendBlock(.key, String(line.dropFirst(4)), to: &blocks)
            } else if upper.hasPrefix("ARROW:") {
                appendBlock(.arrow, String(line.dropFirst(6)), to: &blocks)
            } else if upper.hasPrefix("VISUAL:") {
                appendBlock(.visual, String(line.dropFirst(7)), to: &blocks)
            }
        }
        return FlatResult(title: bestTitle(title, fallback: fallbackTitle), blocks: blocks)
    }

    private static func appendLedger(_ kind: LedgerKind, _ raw: String, to items: inout [LedgerItem]) {
        let value = academicClean(raw)
        guard value.count >= 3, !isLectureMeta(value), !looksLikeObviousNoise(value) else { return }
        items.append(LedgerItem(kind: kind, text: String(value.prefix(260))))
    }

    private static func appendBlock(_ kind: NoviAINoteBlock.Kind, _ raw: String, to blocks: inout [NoviAINoteBlock]) {
        let value = academicClean(raw)
        guard value.count >= 3, !isLectureMeta(value), !looksLikeObviousNoise(value) else { return }
        blocks.append(NoviAINoteBlock(kind: kind, text: String(value.prefix(260))))
    }

    // MARK: Ledger / block conversion

    private static func blocks(from items: [LedgerItem]) -> [NoviAINoteBlock] {
        items.map { item in
            let kind: NoviAINoteBlock.Kind
            switch item.kind {
            case .section: kind = .section
            case .definition: kind = .definition
            case .fact: kind = .bullet
            case .process: kind = .process
            case .relation: kind = .arrow
            case .example: kind = .example
            case .compare: kind = .compare
            case .formula: kind = .formula
            case .key: kind = .key
            }
            return NoviAINoteBlock(kind: kind, text: item.text)
        }
    }

    private static func serializeLedger(_ ledger: LedgerResult) -> String {
        var lines = ["TITLE: \(ledger.title)"]
        for item in ledger.items {
            let prefix: String
            switch item.kind {
            case .section: prefix = "SECTION"
            case .definition: prefix = "DEF"
            case .fact: prefix = "FACT"
            case .process: prefix = "PROCESS"
            case .relation: prefix = "RELATION"
            case .example: prefix = "EXAMPLE"
            case .compare: prefix = "COMPARE"
            case .formula: prefix = "FORMULA"
            case .key: prefix = "KEY"
            }
            lines.append("\(prefix): \(item.text)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Density / pagination

    private static func limitContent(_ blocks: [NoviAINoteBlock], to limit: Int) -> [NoviAINoteBlock] {
        guard limit < Int.max else { return blocks }
        var result: [NoviAINoteBlock] = []
        var contentCount = 0
        for block in blocks {
            if block.kind == .section {
                if contentCount < limit { result.append(block) }
                continue
            }
            guard contentCount < limit else { break }
            result.append(block)
            contentCount += 1
        }
        while result.last?.kind == .section { result.removeLast() }
        return result
    }

    private static func paginate(title: String, blocks: [NoviAINoteBlock], capacity: Double) -> [NoviAINotePage] {
        guard !blocks.isEmpty else { return [NoviAINotePage(title: title, blocks: [])] }

        var pages: [[NoviAINoteBlock]] = [[]]
        var used = 0.0
        var lastSection: NoviAINoteBlock?

        for block in blocks {
            if block.kind == .section { lastSection = block }
            let weight = blockWeight(block)
            if used + weight > capacity, !pages[pages.count - 1].isEmpty {
                pages.append([])
                used = 0
                if block.kind != .section, let section = lastSection {
                    pages[pages.count - 1].append(section)
                    used += blockWeight(section) * 0.72
                }
            }
            pages[pages.count - 1].append(block)
            used += weight
        }

        return pages.enumerated().map { index, pageBlocks in
            let pageTitle = index == 0 ? title : "\(title)  ·  \(index + 1)"
            return NoviAINotePage(title: pageTitle, blocks: pageBlocks)
        }
    }

    private static func blockWeight(_ block: NoviAINoteBlock) -> Double {
        let count = block.text.count
        let lines = max(1.0, ceil(Double(count) / 58.0))
        switch block.kind {
        case .section: return 0.82 + min(0.45, lines * 0.12)
        case .definition: return 1.34 + min(0.70, lines * 0.22)
        case .process: return 1.10 + min(0.75, lines * 0.24)
        case .example: return 1.05 + min(0.70, lines * 0.22)
        case .compare: return 1.22 + min(0.70, lines * 0.22)
        case .formula: return 1.28 + min(0.55, lines * 0.17)
        case .key: return 1.28 + min(0.75, lines * 0.24)
        case .bullet, .arrow: return 0.96 + min(0.75, lines * 0.23)
        case .visual: return 3.15
        }
    }

    private static func splitOverlongBlocks(_ blocks: [NoviAINoteBlock]) -> [NoviAINoteBlock] {
        var result: [NoviAINoteBlock] = []
        for block in blocks {
            guard block.text.count > 145, block.kind != .formula else {
                result.append(block)
                continue
            }

            let clauses = block.text
                .replacingOccurrences(of: "; ", with: ". ")
                .components(separatedBy: ". ")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            if clauses.count >= 2 {
                for clause in clauses {
                    let text = clause.hasSuffix(".") ? clause : clause + "."
                    result.append(NoviAINoteBlock(kind: block.kind == .definition ? .bullet : block.kind, text: text))
                }
            } else {
                result.append(block)
            }
        }
        return result
    }

    // MARK: Deduplication / quality heuristics

    private static func polishedDeduplication(_ blocks: [NoviAINoteBlock]) -> [NoviAINoteBlock] {
        var result: [NoviAINoteBlock] = []
        for block in blocks {
            guard !looksLikeObviousNoise(block.text) else { continue }
            guard !result.contains(where: { nearDuplicate($0.text, block.text) && $0.kind != .section && block.kind != .section }) else { continue }
            if block.kind == .section, result.last?.kind == .section, nearDuplicate(result.last?.text ?? "", block.text) { continue }
            result.append(block)
        }
        return result
    }

    private static func deduplicateLedger(_ items: [LedgerItem]) -> [LedgerItem] {
        var result: [LedgerItem] = []
        for item in items {
            guard !looksLikeObviousNoise(item.text) else { continue }
            if item.kind != .section, result.contains(where: { $0.kind != .section && nearDuplicate($0.text, item.text) }) { continue }
            if item.kind == .section, result.last?.kind == .section, nearDuplicate(result.last?.text ?? "", item.text) { continue }
            result.append(item)
        }
        return result
    }

    private static func nearDuplicate(_ a: String, _ b: String) -> Bool {
        let aa = tokenSet(a)
        let bb = tokenSet(b)
        guard aa.count >= 3, bb.count >= 3 else { return a.caseInsensitiveCompare(b) == .orderedSame }
        let overlap = aa.intersection(bb).count
        let smaller = min(aa.count, bb.count)
        return Double(overlap) / Double(max(1, smaller)) >= 0.86
    }

    private static func tokenSet(_ text: String) -> Set<String> {
        Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 })
    }

    /// Deterministic last line of defense for explicit non-content markers. Semantic nonsense is
    /// handled by the model audits because a local string filter cannot know every academic term.
    private static func looksLikeObviousNoise(_ text: String) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return true }

        let explicitNoise = [
            "[cough]", "(cough)", "coughing", "[laugh]", "[laughter]", "(laughs)",
            "[noise]", "[background noise]", "[inaudible]", "[music]", "[silence]",
            "um um", "uh uh", "hmm hmm", "mic check", "microphone check"
        ]
        if explicitNoise.contains(where: { lower.contains($0) }) { return true }

        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.count == 1, let word = words.first {
            let fillers: Set<String> = ["um", "uh", "erm", "hmm", "hm", "ah", "oh", "okay", "yeah", "yep"]
            if fillers.contains(String(word)) { return true }
        }
        return false
    }

    private static func academicClean(_ raw: String) -> String {
        var value = cleanValue(raw)
        let conversationalPrefixes = [
            "and then ", "so then ", "so ", "okay ", "now ", "basically ", "essentially ",
            "we are going to ", "we're going to ", "we will ", "we'll ", "i'm going to ",
            "the next thing is ", "the second thing is ", "the first thing is ",
            "what i'm saying is ", "what i mean is ", "you know ", "like "
        ]
        var changed = true
        while changed {
            changed = false
            let lower = value.lowercased()
            for prefix in conversationalPrefixes where lower.hasPrefix(prefix) {
                value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
        }
        while value.contains("  ") { value = value.replacingOccurrences(of: "  ", with: " ") }
        return value
    }

    private static func isLectureMeta(_ text: String) -> Bool {
        let lower = text.lowercased()
        let phrases = [
            "in this lesson", "in this lecture", "the lecturer", "the transcript", "the recording",
            "we will be talking", "we are going to talk", "we're going to talk", "next lesson",
            "next lecture", "today we will", "today we're", "question for lecturer",
            "write this down", "you need to know", "we'll cover", "we will cover"
        ]
        return phrases.contains(where: { lower.contains($0) })
    }

    // MARK: Text chunking

    private static func transcriptChunks(_ text: String, targetCharacters: Int) -> [String] {
        guard text.count > targetCharacters else { return [text] }
        let sentences = text
            .replacingOccurrences(of: "\n", with: " ")
            .components(separatedBy: CharacterSet(charactersIn: ".!?"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var chunks: [String] = []
        var current = ""
        for sentence in sentences {
            let addition = sentence + "."
            if !current.isEmpty, current.count + addition.count + 1 > targetCharacters {
                chunks.append(current)
                current = addition
            } else {
                if !current.isEmpty { current += " " }
                current += addition
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks.isEmpty ? textChunks(text, targetCharacters: targetCharacters) : chunks
    }

    private static func textChunks(_ text: String, targetCharacters: Int) -> [String] {
        guard text.count > targetCharacters else { return [text] }
        var chunks: [String] = []
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let proposed = text.index(cursor, offsetBy: targetCharacters, limitedBy: text.endIndex) ?? text.endIndex
            var end = proposed
            if proposed < text.endIndex,
               let newline = text[cursor..<proposed].lastIndex(of: "\n"),
               text.distance(from: newline, to: proposed) < 900 {
                end = text.index(after: newline)
            }
            guard end > cursor else { break }
            chunks.append(String(text[cursor..<end]))
            cursor = end
        }
        return chunks.isEmpty ? [text] : chunks
    }

    // MARK: Titles / cleanup

    private static func bestTitle(_ raw: String, fallback: String) -> String {
        let cleaned = academicClean(raw)
        let generic = cleaned.lowercased()
        if cleaned.isEmpty || generic == "lecture notes" || generic == "notes" || generic == "class notes" || generic == "study notes" {
            let alt = academicClean(fallback)
            if !alt.isEmpty, !["lecture notes", "notes", "class notes", "study notes"].contains(alt.lowercased()) {
                return String(alt.prefix(58))
            }
            return "Study Notes"
        }
        return String(cleaned.prefix(58))
    }

    private static func firstLedgerHeading(_ items: [LedgerItem]) -> String {
        if let section = items.first(where: { $0.kind == .section })?.text { return section }
        if let definition = items.first(where: { $0.kind == .definition })?.text {
            return definition.components(separatedBy: "—").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Study Notes"
        }
        return "Study Notes"
    }

    private static func firstUsefulHeading(in blocks: [NoviAINoteBlock]) -> String {
        if let section = blocks.first(where: { $0.kind == .section })?.text { return section }
        if let definition = blocks.first(where: { $0.kind == .definition })?.text {
            return definition.components(separatedBy: "—").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Study Notes"
        }
        return "Study Notes"
    }

    private static func cleanValue(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-*•#`\""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeTranscript(_ text: String) -> String {
        var clean = text
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .replacingOccurrences(of: "\n\n\n", with: "\n\n")
        while clean.contains("  ") { clean = clean.replacingOccurrences(of: "  ", with: " ") }
        return clean.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Preview sheet

struct AINotesPreviewSheet: View {
    let template: PaperTemplate
    let draft: NoviAINoteDocument?
    let isGenerating: Bool
    let status: String
    @Binding var density: NoviAINoteDensity
    let regenerate: () -> Void
    let addToNotebook: () -> Void
    let close: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                if let draft, !draft.pages.isEmpty {
                    TabView {
                        ForEach(Array(draft.pages.enumerated()), id: \.offset) { index, page in
                            VStack(spacing: 8) {
                                AINotePaperPreview(template: template, note: page)
                                    .aspectRatio(900.0 / 1160.0, contentMode: .fit)
                                    .frame(maxWidth: 620, maxHeight: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
                                    )
                                    .shadow(radius: 5, y: 2)

                                if draft.pages.count > 1 {
                                    Text("Page \(index + 1) of \(draft.pages.count)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: draft.pages.count > 1 ? .always : .never))
                    .frame(maxWidth: 640, maxHeight: .infinity)
                } else {
                    VStack(spacing: 14) {
                        if isGenerating { ProgressView().controlSize(.large) }
                        Image(systemName: isGenerating ? "sparkles" : "text.page.badge.magnifyingglass")
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(status.isEmpty ? "Novi will turn the lecture into a notes preview." : status)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(32)
                    .frame(maxWidth: 520, maxHeight: .infinity)
                }

                VStack(spacing: 10) {
                    Picker("Detail", selection: $density) {
                        ForEach(NoviAINoteDensity.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(isGenerating)
                    .onChange(of: density) { _, _ in
                        regenerate()
                    }

                    Text(densityHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 10) {
                        Button("Regenerate", systemImage: "arrow.clockwise") { regenerate() }
                            .buttonStyle(.bordered)
                            .disabled(isGenerating)

                        Spacer()

                        Button("Add to Notebook", systemImage: "plus.circle.fill") { addToNotebook() }
                            .buttonStyle(.borderedProminent)
                            .disabled(draft == nil || isGenerating)
                    }
                }
                .frame(maxWidth: 640)
            }
            .padding(18)
            .navigationTitle("AI Notes Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { close() }
                }
            }
        }
        .interactiveDismissDisabled(isGenerating)
    }

    private var densityHint: String {
        switch density {
        case .concise: return "Concise = one clean revision page with only the highest-yield ideas."
        case .balanced: return "Balanced = complete everyday class notes with definitions, relationships and examples."
        case .detailed: return "Detailed = every substantive academic point, reorganized across as many pages as needed."
        }
    }
}

// MARK: - Paper preview

struct AINotePaperPreview: UIViewRepresentable {
    let template: PaperTemplate
    let note: NoviAINotePage

    func makeUIView(context: Context) -> AINoteScaledPreviewUIView {
        let view = AINoteScaledPreviewUIView()
        view.set(template: template, note: note)
        return view
    }

    func updateUIView(_ view: AINoteScaledPreviewUIView, context: Context) {
        view.set(template: template, note: note)
    }
}

final class AINoteScaledPreviewUIView: UIView {
    private let page = UIView()
    private let templateView = TemplateBackgroundUIView()
    private let notesView = AIHandwrittenNotesUIView()
    private let pageSize = CGSize(width: 900, height: 1160)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        page.backgroundColor = UIColor(red: 1.0, green: 0.997, blue: 0.985, alpha: 1)
        addSubview(page)
        page.addSubview(templateView)
        page.addSubview(notesView)
        notesView.isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(template: PaperTemplate, note: NoviAINotePage) {
        templateView.template = template
        templateView.setNeedsDisplay()
        notesView.note = note
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1 else { return }
        page.bounds = CGRect(origin: .zero, size: pageSize)
        let scale = min(bounds.width / pageSize.width, bounds.height / pageSize.height)
        page.transform = CGAffineTransform(scaleX: scale, y: scale)
        page.center = CGPoint(x: bounds.midX, y: bounds.midY)
        templateView.frame = CGRect(origin: .zero, size: pageSize)
        notesView.frame = CGRect(origin: .zero, size: pageSize)
    }
}

// MARK: - Handwritten-style preview layer

final class AIHandwrittenNotesUIView: UIView {
    var note: NoviAINotePage? {
        didSet { rebuild() }
    }

    private let ink = UIColor(red: 0.045, green: 0.055, blue: 0.075, alpha: 1.0)
    private let accent = UIColor(red: 0.035, green: 0.24, blue: 0.58, alpha: 1.0)
    private let softAccent = UIColor(red: 0.035, green: 0.24, blue: 0.58, alpha: 0.055)
    private let warmHighlight = UIColor(red: 1.00, green: 0.84, blue: 0.24, alpha: 0.16)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        layer.sublayers?.filter { $0.name == "novi-ai-decoration" }.forEach { $0.removeFromSuperlayer() }
        guard let note else { return }

        // Novi paper uses a 38pt ruled rhythm (first rule at y=72). Generated notes
        // deliberately snap to that same rhythm so handwriting sits BETWEEN the rules.
        let left: CGFloat = 78
        let right: CGFloat = 72
        let usable = max(140, bounds.width > 0 ? bounds.width - left - right : 750)
        let ruleTop: CGFloat = 72
        let ruleSpacing: CGFloat = 38
        let lastRule: CGFloat = 1104

        func rule(_ index: Int) -> CGFloat { ruleTop + CGFloat(index) * ruleSpacing }
        func baselineFrame(topRule: Int, lines: Int = 1, inset: CGFloat = 3) -> CGRect {
            let top = rule(topRule) + inset
            let height = CGFloat(lines) * ruleSpacing - inset * 2
            return CGRect(x: left, y: top, width: usable, height: height)
        }

        // Title uses exactly two ruled rows. No pale kicker, no floating card system.
        // It should look like excellent handwritten notes on the paper that is already there.
        var row = 2
        let title = makeLabel(note.title, font: handwrittenFont(size: 28, bold: true), textColor: accent, numberOfLines: 2)
        title.frame = baselineFrame(topRule: row, lines: 2)
        addSubview(title)
        addUnderline(y: rule(row + 2) - 7, x: left, width: min(usable * 0.46, 330), color: accent, lineWidth: 2.9)
        row += 3

        var processNumber = 1
        var index = 0

        while index < note.blocks.count, rule(row) < lastRule {
            let block = note.blocks[index]
            let remainingRows = Int((lastRule - rule(row)) / ruleSpacing)
            guard remainingRows > 0 else { break }

            switch block.kind {
            case .section:
                if row > 5 { row += 1 }
                guard rule(row) < lastRule else { break }
                addVerticalAccent(x: left, y: rule(row) + 5, height: 26)
                let label = makeLabel(block.text, font: handwrittenFont(size: 20.5, bold: true), textColor: accent, numberOfLines: 1)
                label.frame = CGRect(x: left + 17, y: rule(row) + 1, width: usable - 17, height: ruleSpacing - 3)
                addSubview(label)
                row += 1

            case .definition:
                // Definitions are deliberately stacked instead of squeezed into two columns.
                // This keeps long scientific terms/meanings legible and prevents collisions.
                let parts = splitDefinition(block.text)
                let meaningRows = estimatedRuleRows(parts.meaning, charactersPerRow: 54, maxRows: 3)
                let term = makeLabel(parts.term, font: handwrittenFont(size: 17.2, bold: true), textColor: accent, numberOfLines: 1)
                term.frame = CGRect(x: left + 2, y: rule(row) + 4, width: usable - 4, height: ruleSpacing - 8)
                addSubview(term)
                row += 1
                let meaning = makeLabel(parts.meaning, font: handwrittenFont(size: 16.6, bold: false), textColor: ink, numberOfLines: meaningRows)
                meaning.frame = CGRect(x: left + 18, y: rule(row) + 4, width: usable - 18, height: CGFloat(meaningRows) * ruleSpacing - 8)
                addSubview(meaning)
                row += meaningRows

            case .bullet:
                let rows = estimatedRuleRows(block.text, charactersPerRow: 72, maxRows: 3)
                let dot = UIView(frame: CGRect(x: left + 4, y: rule(row) + 17, width: 7, height: 7))
                dot.backgroundColor = accent
                dot.layer.cornerRadius = 3.5
                addSubview(dot)
                let label = makeLabel(block.text, font: handwrittenFont(size: 17.2, bold: true), textColor: ink, numberOfLines: rows)
                label.frame = CGRect(x: left + 21, y: rule(row) + 5, width: usable - 21, height: CGFloat(rows) * ruleSpacing - 8)
                addSubview(label)
                row += rows

            case .process:
                let rows = estimatedRuleRows(block.text, charactersPerRow: 68, maxRows: 3)
                let badge = UILabel(frame: CGRect(x: left + 1, y: rule(row) + 7, width: 25, height: 25))
                badge.text = "\(processNumber)"
                badge.textAlignment = .center
                badge.textColor = accent
                badge.font = systemFont(size: 13, weight: .bold)
                badge.layer.cornerRadius = 12.5
                badge.layer.borderWidth = 1.8
                badge.layer.borderColor = accent.cgColor
                addSubview(badge)
                let label = makeLabel(block.text, font: handwrittenFont(size: 17.2, bold: true), textColor: ink, numberOfLines: rows)
                label.frame = CGRect(x: left + 37, y: rule(row) + 5, width: usable - 37, height: CGFloat(rows) * ruleSpacing - 8)
                addSubview(label)
                row += rows
                processNumber += 1

            case .example:
                let rows = estimatedRuleRows(block.text, charactersPerRow: 63, maxRows: 3)
                let tag = makeLabel("Example", font: systemFont(size: 11.5, weight: .bold), textColor: accent, numberOfLines: 1)
                tag.frame = CGRect(x: left + 3, y: rule(row) + 8, width: 68, height: 20)
                addSubview(tag)
                let label = makeLabel(block.text, font: handwrittenFont(size: 17.0, bold: true), textColor: ink, numberOfLines: rows)
                label.frame = CGRect(x: left + 76, y: rule(row) + 5, width: usable - 76, height: CGFloat(rows) * ruleSpacing - 8)
                addSubview(label)
                row += rows

            case .compare:
                let rows = estimatedRuleRows(block.text, charactersPerRow: 64, maxRows: 3)
                let tag = makeLabel("VS", font: systemFont(size: 12, weight: .heavy), textColor: accent, numberOfLines: 1)
                tag.frame = CGRect(x: left + 3, y: rule(row) + 8, width: 28, height: 20)
                addSubview(tag)
                let label = makeLabel(block.text, font: handwrittenFont(size: 17.2, bold: true), textColor: ink, numberOfLines: rows)
                label.frame = CGRect(x: left + 37, y: rule(row) + 5, width: usable - 37, height: CGFloat(rows) * ruleSpacing - 8)
                addSubview(label)
                row += rows

            case .formula:
                let rows = estimatedRuleRows(block.text, charactersPerRow: 48, maxRows: 3)
                let label = makeLabel(block.text, font: handwrittenFont(size: 21, bold: true), textColor: accent, numberOfLines: rows)
                label.textAlignment = .center
                label.frame = CGRect(x: left + 30, y: rule(row) + 5, width: usable - 60, height: CGFloat(rows) * ruleSpacing - 8)
                addSubview(label)
                row += rows

            case .key:
                let rows = estimatedRuleRows(block.text, charactersPerRow: 65, maxRows: 3)
                let star = makeLabel("★", font: systemFont(size: 16, weight: .bold), textColor: UIColor(red: 0.72, green: 0.45, blue: 0.02, alpha: 1), numberOfLines: 1)
                star.frame = CGRect(x: left + 2, y: rule(row) + 7, width: 26, height: 24)
                addSubview(star)
                let label = makeLabel(block.text, font: handwrittenFont(size: 17.4, bold: true), textColor: ink, numberOfLines: rows)
                label.frame = CGRect(x: left + 31, y: rule(row) + 5, width: usable - 31, height: CGFloat(rows) * ruleSpacing - 8)
                addSubview(label)
                addUnderline(y: rule(row + rows) - 4, x: left + 31, width: min(usable * 0.28, 205), color: UIColor(red: 0.88, green: 0.63, blue: 0.06, alpha: 0.75), lineWidth: 2.2)
                row += rows

            case .visual:
                // A compact educational illustration, treated as part of the note layout.
                // It occupies its own ruled rows so text can never collide with it.
                let visualRows = min(4, max(3, remainingRows))
                let frame = CGRect(x: left + 45, y: rule(row) + 5, width: usable - 90, height: CGFloat(visualRows) * ruleSpacing - 10)
                let visual = NoviStudyVisualView(frame: frame)
                visual.concept = block.text
                visual.backgroundColor = UIColor(red: 0.97, green: 0.985, blue: 1.0, alpha: 0.88)
                visual.layer.cornerRadius = 18
                visual.layer.borderWidth = 1.2
                visual.layer.borderColor = accent.withAlphaComponent(0.20).cgColor
                addSubview(visual)
                row += visualRows

            case .arrow:
                let rows = estimatedRuleRows(block.text, charactersPerRow: 55, maxRows: 3)
                let label = makeLabel(block.text, font: handwrittenFont(size: 18.0, bold: true), textColor: accent, numberOfLines: rows)
                label.textAlignment = .center
                label.frame = CGRect(x: left + 35, y: rule(row) + 5, width: usable - 70, height: CGFloat(rows) * ruleSpacing - 8)
                addSubview(label)
                row += rows
            }
            index += 1
        }
    }

    private func estimatedRuleRows(_ text: String, charactersPerRow: Int, maxRows: Int) -> Int {
        // Handwriting is wider and less regular than a system font. Reserve extra room
        // rather than letting UIKit compress/wrap into the following ruled band.
        let normalized = max(1, text.count)
        let safeCharacters = max(24, Int(Double(charactersPerRow) * 0.78))
        let estimated = Int(ceil(Double(normalized) / Double(safeCharacters)))
        return max(1, min(maxRows, estimated))
    }

    private var lastLayoutSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        // note.didSet can run before this view has its final iPad/page width. Rebuild once
        // the real bounds are known so wrapping is calculated for the actual page.
        guard note != nil, bounds.width > 100, bounds.height > 100 else { return }
        if subviews.isEmpty || abs(lastLayoutSize.width - bounds.width) > 0.5 || abs(lastLayoutSize.height - bounds.height) > 0.5 {
            lastLayoutSize = bounds.size
            rebuild()
        }
    }

    private func addDefinitionCard(_ text: String, frame: CGRect) {
        let card = UIView(frame: frame)
        card.backgroundColor = softAccent
        card.layer.cornerRadius = 14
        card.layer.borderWidth = 1.0
        card.layer.borderColor = accent.withAlphaComponent(0.23).cgColor
        addSubview(card)

        let parts = splitDefinition(text)
        let term = makeLabel(parts.term, font: handwrittenFont(size: 20.5, bold: true), textColor: accent, numberOfLines: 1)
        term.frame = CGRect(x: 14, y: 9, width: frame.width - 28, height: 27)
        card.addSubview(term)

        let meaning = makeLabel(parts.meaning, font: handwrittenFont(size: 18.5, bold: false), textColor: ink, numberOfLines: 3)
        meaning.frame = CGRect(x: 14, y: 35, width: frame.width - 28, height: frame.height - 42)
        card.addSubview(meaning)
    }

    private func definitionCardHeight(_ text: String, width: CGFloat) -> CGFloat {
        let parts = splitDefinition(text)
        let label = makeLabel(parts.meaning, font: handwrittenFont(size: 18.5, bold: false), textColor: ink, numberOfLines: 3)
        let h = fittedHeight(label, width: max(80, width - 28), max: 70)
        return 44 + h
    }

    private func splitDefinition(_ text: String) -> (term: String, meaning: String) {
        let separators = [" — ", " – ", ": ", " - "]
        for separator in separators {
            if let range = text.range(of: separator) {
                let term = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let meaning = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !term.isEmpty, !meaning.isEmpty { return (term, meaning) }
            }
        }
        return ("Key concept", text)
    }

    private func makeLabel(_ text: String, font: UIFont, textColor: UIColor, numberOfLines: Int) -> NoviSpacedLabel {
        let label = NoviSpacedLabel()
        label.text = text
        label.font = font
        label.textColor = textColor
        label.numberOfLines = numberOfLines
        label.lineBreakMode = .byWordWrapping
        label.backgroundColor = .clear
        // Give generated handwriting real breathing room. This kerning survives the
        // high-resolution raster pass and prevents neighbouring glyphs from touching.
        label.letterSpacing = max(0.55, font.pointSize * 0.038)
        return label
    }

    private func fittedHeight(_ label: UILabel, width: CGFloat, max maxHeight: CGFloat) -> CGFloat {
        let size = label.sizeThatFits(CGSize(width: width, height: maxHeight))
        return min(maxHeight, max(24, ceil(size.height)))
    }

    private func handwrittenFont(size: CGFloat, bold: Bool) -> UIFont {
        // Avoid ultra-light handwriting faces: they became washed out after conversion
        // to editable PencilKit strokes. Keep a clean handwritten feel, but with enough
        // weight to remain crisp at normal notebook zoom.
        let names = bold
            ? ["Noteworthy-Bold", "MarkerFelt-Wide", "BradleyHandITCTT-Bold"]
            : ["Noteworthy-Bold", "MarkerFelt-Wide", "BradleyHandITCTT"]
        for name in names {
            if let font = UIFont(name: name, size: size) { return font }
        }
        return UIFont.systemFont(ofSize: size, weight: bold ? .bold : .semibold)
    }

    private func systemFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: weight)
    }

    private func addUnderline(y: CGFloat, x: CGFloat, width: CGFloat, color: UIColor, lineWidth: CGFloat) {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: x, y: y))
        path.addCurve(
            to: CGPoint(x: x + width, y: y + 1.2),
            controlPoint1: CGPoint(x: x + width * 0.30, y: y + 2.0),
            controlPoint2: CGPoint(x: x + width * 0.72, y: y - 1.4)
        )
        let shape = CAShapeLayer()
        shape.name = "novi-ai-decoration"
        shape.path = path.cgPath
        shape.strokeColor = color.cgColor
        shape.fillColor = UIColor.clear.cgColor
        shape.lineWidth = lineWidth
        shape.lineCap = .round
        layer.addSublayer(shape)
    }

    private func addVerticalAccent(x: CGFloat, y: CGFloat, height: CGFloat) {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: x, y: y + height))
        let shape = CAShapeLayer()
        shape.name = "novi-ai-decoration"
        shape.path = path.cgPath
        shape.strokeColor = accent.cgColor
        shape.fillColor = UIColor.clear.cgColor
        shape.lineWidth = 4
        shape.lineCap = .round
        layer.addSublayer(shape)
    }

    private func addRoundedOutline(frame: CGRect, color: UIColor, radius: CGFloat, lineWidth: CGFloat) {
        let shape = CAShapeLayer()
        shape.name = "novi-ai-decoration"
        shape.path = UIBezierPath(roundedRect: frame, cornerRadius: radius).cgPath
        shape.strokeColor = color.cgColor
        shape.fillColor = UIColor.clear.cgColor
        shape.lineWidth = lineWidth
        layer.addSublayer(shape)
    }
}

final class NoviStudyVisualView: UIView {
    var concept: String = "" { didSet { setNeedsDisplay() } }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let c = concept.lowercased()
        let blue = UIColor(red: 0.05, green: 0.28, blue: 0.62, alpha: 1)
        let ink = UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)

        if c.contains("cell") || c.contains("nucleus") || c.contains("cytoplasm") {
            let center = CGPoint(x: rect.midX - rect.width * 0.12, y: rect.midY)
            let cellRect = CGRect(x: center.x - 74, y: center.y - 48, width: 148, height: 96)
            blue.setStroke(); ctx.setLineWidth(4)
            ctx.strokeEllipse(in: cellRect)
            UIColor(red: 0.64, green: 0.83, blue: 0.98, alpha: 0.35).setFill(); ctx.fillEllipse(in: cellRect.insetBy(dx: 5, dy: 5))
            let nucleus = CGRect(x: center.x - 25, y: center.y - 25, width: 50, height: 50)
            UIColor(red: 0.42, green: 0.26, blue: 0.76, alpha: 0.28).setFill(); ctx.fillEllipse(in: nucleus)
            UIColor(red: 0.32, green: 0.16, blue: 0.63, alpha: 1).setStroke(); ctx.setLineWidth(3); ctx.strokeEllipse(in: nucleus)
            drawLabel("nucleus", at: CGPoint(x: center.x + 88, y: center.y - 30), color: ink)
            drawLeader(from: CGPoint(x: center.x + 23, y: center.y - 14), to: CGPoint(x: center.x + 82, y: center.y - 20), color: ink)
            drawLabel("cytoplasm", at: CGPoint(x: center.x + 88, y: center.y + 16), color: ink)
            drawLeader(from: CGPoint(x: center.x + 48, y: center.y + 18), to: CGPoint(x: center.x + 82, y: center.y + 24), color: ink)
        } else if c.contains("atom") {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            blue.setStroke(); ctx.setLineWidth(2.6)
            for angle in [CGFloat(0), .pi/3, -.pi/3] {
                ctx.saveGState(); ctx.translateBy(x: center.x, y: center.y); ctx.rotate(by: angle)
                ctx.strokeEllipse(in: CGRect(x: -76, y: -28, width: 152, height: 56)); ctx.restoreGState()
            }
            UIColor(red: 0.45, green: 0.18, blue: 0.65, alpha: 1).setFill(); ctx.fillEllipse(in: CGRect(x: center.x-10,y:center.y-10,width:20,height:20))
        } else if c.contains("force") {
            ink.setStroke(); ctx.setLineWidth(4)
            let y = rect.midY
            ctx.stroke(CGRect(x: rect.midX-40, y: y-25, width: 80, height: 50))
            drawArrow(from: CGPoint(x: rect.midX+45,y:y), to: CGPoint(x: rect.midX+125,y:y), color: blue)
            drawLabel("force", at: CGPoint(x: rect.midX+75,y:y-32), color: blue)
        } else if c.contains("timeline") {
            blue.setStroke(); ctx.setLineWidth(4)
            ctx.move(to: CGPoint(x: rect.minX+45,y:rect.midY)); ctx.addLine(to: CGPoint(x:rect.maxX-45,y:rect.midY)); ctx.strokePath()
            for f in [0.2,0.5,0.8] { let x=rect.minX+rect.width*CGFloat(f); ctx.fillEllipse(in:CGRect(x:x-6,y:rect.midY-6,width:12,height:12)) }
        } else {
            // Generic concept map: useful without pretending to know a specific scientific shape.
            drawBubble("concept", center: CGPoint(x: rect.midX, y: rect.midY), color: blue)
            drawBubble("idea", center: CGPoint(x: rect.midX-120, y: rect.midY), color: ink)
            drawBubble("result", center: CGPoint(x: rect.midX+120, y: rect.midY), color: ink)
            drawLeader(from: CGPoint(x: rect.midX-75,y:rect.midY), to: CGPoint(x:rect.midX-43,y:rect.midY), color: ink)
            drawLeader(from: CGPoint(x: rect.midX+43,y:rect.midY), to: CGPoint(x:rect.midX+75,y:rect.midY), color: ink)
        }
    }

    private func drawLabel(_ text: String, at point: CGPoint, color: UIColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: color]
        text.draw(at: point, withAttributes: attrs)
    }
    private func drawLeader(from: CGPoint, to: CGPoint, color: UIColor) { color.setStroke(); let p=UIBezierPath(); p.move(to:from); p.addLine(to:to); p.lineWidth=2; p.stroke() }
    private func drawArrow(from: CGPoint, to: CGPoint, color: UIColor) { drawLeader(from:from,to:to,color:color); let p=UIBezierPath(); p.move(to:CGPoint(x:to.x-12,y:to.y-8)); p.addLine(to:to); p.addLine(to:CGPoint(x:to.x-12,y:to.y+8)); p.lineWidth=3; color.setStroke(); p.stroke() }
    private func drawBubble(_ text: String, center: CGPoint, color: UIColor) { color.setStroke(); let r=CGRect(x:center.x-42,y:center.y-22,width:84,height:44); let p=UIBezierPath(roundedRect:r,cornerRadius:18); p.lineWidth=2.5; p.stroke(); let attrs:[NSAttributedString.Key:Any]=[.font:UIFont.systemFont(ofSize:13,weight:.semibold),.foregroundColor:color]; let sz=text.size(withAttributes:attrs); text.draw(at:CGPoint(x:center.x-sz.width/2,y:center.y-sz.height/2),withAttributes:attrs) }
}

final class NoviSpacedLabel: UILabel {
    var letterSpacing: CGFloat = 0 {
        didSet { applySpacing() }
    }

    // Match the notebook's ruled-paper rhythm exactly. This only changes the
    // vertical spacing of wrapped AI-note text; note content and all other app
    // behaviour stay untouched.
    private let ruledLineRhythm: CGFloat = 38

    override var text: String? {
        didSet { applySpacing() }
    }

    override var font: UIFont! {
        didSet { applySpacing() }
    }

    private func applySpacing() {
        guard let text, !text.isEmpty else { return }

        let paragraph = NSMutableParagraphStyle()
        // UILabel uses the font's native line height plus paragraph lineSpacing.
        // Making their sum exactly 38pt means every wrapped line lands in the
        // next ruled-paper band instead of drifting between notebook lines.
        paragraph.lineSpacing = max(0, ruledLineRhythm - font.lineHeight)

        attributedText = NSAttributedString(
            string: text,
            attributes: [
                .kern: letterSpacing,
                .paragraphStyle: paragraph
            ]
        )
    }
}

// MARK: - Editable PencilKit conversion

@MainActor
enum NoviAINoteInkRenderer {
    /// Converts the designed note page into editable PencilKit ink. The conversion
    /// deliberately ignores pale card/highlighter fills but keeps dark handwriting,
    /// headings and borders. Generated notes therefore remain erasable and lassoable.
    static func drawing(note: NoviAINotePage, size: CGSize = CGSize(width: 900, height: 1160)) -> PKDrawing {
        // Render at 3x internally, then map detected ink back into notebook coordinates.
        // The old 1x scan quantised curves and made adjacent letters fuse together.
        let rasterScale: CGFloat = 3.0
        let rasterSize = CGSize(width: size.width * rasterScale, height: size.height * rasterScale)
        let image = NoviAINoteRenderer.image(note: note, size: rasterSize, contentScale: rasterScale)
        guard let cgImage = image.cgImage else { return PKDrawing() }

        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return PKDrawing() }

        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var strokes: [PKStroke] = []
        let rowStep = 5
        // Keep the 3x source for crisp glyph separation, but sample fewer raster rows.
        // The previous 2-row scan produced an enormous number of PKStroke objects,
        // which could stall the main thread when Add to Notebook serialized the drawing.
        // Five source pixels at 3x is still denser than the original 1x conversion.
        // Never bridge a blank pixel gap: at 3x resolution even a one-pixel gap carries
        // useful separation between handwritten glyphs.
        let mergeGap = 0
        let minimumRun = 3
        let strokeWidth: CGFloat = 1.78
        let created = Date()

        func rgba(_ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
            let offset = y * bytesPerRow + x * 4
            return (Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]), Int(pixels[offset + 3]))
        }

        func isInk(_ x: Int, _ y: Int) -> Bool {
            let (r, g, b, a) = rgba(x, y)
            guard a > 90 else { return false }
            let luminance = (299 * r + 587 * g + 114 * b) / 1000
            return luminance < 205
        }

        func colorForRun(_ start: Int, _ end: Int, _ y: Int) -> UIColor {
            var rr = 0, gg = 0, bb = 0, count = 0
            if end >= start {
                for x in stride(from: start, through: end, by: max(1, (end - start) / 8 + 1)) {
                    let (r, g, b, a) = rgba(x, y)
                    if a > 70 {
                        rr += r; gg += g; bb += b; count += 1
                    }
                }
            }
            guard count > 0 else { return .black }
            let r = rr / count, g = gg / count, b = bb / count
            if b > r + 24, b > g + 8 {
                return UIColor(red: 0.025, green: 0.20, blue: 0.52, alpha: 1)
            }
            if r > g + 30, g > b + 10 {
                return UIColor(red: 0.72, green: 0.44, blue: 0.03, alpha: 1)
            }
            return UIColor(red: 0.025, green: 0.03, blue: 0.045, alpha: 1)
        }

        var firstInkRow = height
        var lastInkRow = -1
        for y in stride(from: 0, to: height, by: 4) {
            var hasInk = false
            for x in stride(from: 0, to: width, by: 3) where isInk(x, y) {
                hasInk = true
                break
            }
            if hasInk {
                firstInkRow = min(firstInkRow, y)
                lastInkRow = max(lastInkRow, y)
            }
        }
        let topBlank = firstInkRow
        let bottomBlank = lastInkRow >= 0 ? height - 1 - lastInkRow : height
        let verticallyFlipped = topBlank > bottomBlank

        for y in stride(from: 0, to: height, by: rowStep) {
            var x = 0
            while x < width {
                while x < width, !isInk(x, y) { x += 1 }
                guard x < width else { break }
                let start = x
                var end = x
                var gap = 0
                x += 1

                while x < width {
                    if isInk(x, y) {
                        end = x
                        gap = 0
                    } else {
                        gap += 1
                        if gap > mergeGap { break }
                    }
                    x += 1
                }

                guard end - start + 1 >= minimumRun else { continue }
                let runLength = CGFloat(max(1, end - start))
                let pointCount = max(2, min(8, Int(runLength / 10) + 2))
                var points: [PKStrokePoint] = []
                points.reserveCapacity(pointCount)

                for pointIndex in 0..<pointCount {
                    let t = pointCount == 1 ? 0 : CGFloat(pointIndex) / CGFloat(pointCount - 1)
                    let px = (CGFloat(start) + runLength * t) / rasterScale
                    let mappedY = verticallyFlipped ? (height - 1 - y) : y
                    points.append(PKStrokePoint(
                        location: CGPoint(x: px, y: CGFloat(mappedY) / rasterScale),
                        timeOffset: TimeInterval(pointIndex) * 0.003,
                        size: CGSize(width: strokeWidth, height: strokeWidth),
                        opacity: 1.0,
                        force: 1.0,
                        azimuth: 0,
                        altitude: .pi / 2
                    ))
                }

                let path = PKStrokePath(controlPoints: points, creationDate: created)
                let pen = PKInk(.pen, color: colorForRun(start, end, y))
                strokes.append(PKStroke(ink: pen, path: path))
            }
        }

        return PKDrawing(strokes: strokes)
    }
}

enum NoviAINoteRenderer {
    static func image(note: NoviAINotePage, size: CGSize = CGSize(width: 900, height: 1160), contentScale: CGFloat = 1.0) -> UIImage {
        let logicalSize = CGSize(width: size.width / max(contentScale, 1), height: size.height / max(contentScale, 1))
        let view = AIHandwrittenNotesUIView(frame: CGRect(origin: .zero, size: logicalSize))
        view.note = note
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(contentScale, 1)
        format.opaque = false
        return UIGraphicsImageRenderer(size: logicalSize, format: format).image { context in
            view.layer.render(in: context.cgContext)
        }
    }
}
