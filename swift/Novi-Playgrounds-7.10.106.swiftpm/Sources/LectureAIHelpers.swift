import Foundation
import CryptoKit
@preconcurrency import AVFoundation
@preconcurrency import Speech

@MainActor
enum NoviTranscriptEngine {
    /// Process the entire saved recording in bounded pieces. A successful first
    /// sentence must never stand in for the remaining lecture.
    static func transcribe(fileName: String, onProgress: ((Int, Int) -> Void)? = nil) async throws -> String {
        let source = LectureRecorder.documentsURL.appendingPathComponent(fileName)
        let audio = try AVAudioFile(forReading: source)
        let duration = Double(audio.length) / audio.processingFormat.sampleRate
        guard duration.isFinite, duration > 0 else {
            throw NoviCloudFailure(message: "The recording has no readable audio.")
        }
        let cache = LectureRecorder.documentsURL.appendingPathComponent("LocalTranscript76", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        var pieces: [String] = []
        // Short file requests do not depend on a long-lived live recognizer.
        let step = 18.0
        let count = Int(ceil(duration / step))
        for index in 0..<count {
            try Task.checkCancellation()
            onProgress?(index + 1, count)
            let boundary = Double(index) * step
            let start = max(0, boundary - (index == 0 ? 0 : 1))
            let length = min(boundary + step, duration) - start
            let wav = try await Task.detached(priority: .utility) {
                try NoviCloudTranscription.pcmPart(url: source, start: start, duration: length)
            }.value
            var fingerprint = Data(("76:" + Locale.preferredLanguages.joined(separator: ",")).utf8)
            fingerprint.append(wav)
            let key = SHA256.hash(data: fingerprint).map { String(format: "%02x", $0) }.joined()
            let checkpoint = cache.appendingPathComponent(key + ".txt")
            if let saved = try? String(contentsOf: checkpoint, encoding: .utf8) {
                pieces.append(saved); continue
            }
            // No recognition request or paid fallback for digital silence.
            if NoviTranscriptAudio.isSilentWAV(wav) {
                pieces.append(""); continue
            }
            let temporary = LectureRecorder.documentsURL.appendingPathComponent("speech-part-" + UUID().uuidString + ".wav")
            try wav.write(to: temporary, options: .atomic)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let text: String
            do {
                text = try await transcribeOnDevice(fileName: temporary.lastPathComponent)
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                // Only a failed part uses the existing private backup, not the whole lecture.
                text = try await NoviCloudTranscription.transcribe(url: temporary)
            }
            try Task.checkCancellation()
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else {
                throw NoviCloudFailure(message: "Transcript part \(index + 1) of \(count) could not finish. Your audio is saved; retry transcription.")
            }
            try clean.write(to: checkpoint, atomically: true, encoding: .utf8)
            pieces.append(clean)
        }
        return pieces.filter { !$0.isEmpty }.reduce("") { NoviTranscriptJoiner.join($0, $1) }
    }

    /// Reuse sections already completed live. Only holes are read again, so one
    /// late error does not trigger a second paid pass over a whole lecture.
    static func recover(fileName: String, sections: [NoviTranscriptSection],
                        onProgress: ((Int, Int) -> Void)? = nil) async throws -> String {
        guard !sections.isEmpty else { return try await transcribe(fileName: fileName, onProgress: onProgress) }
        let source = LectureRecorder.documentsURL.appendingPathComponent(fileName)
        let audio = try AVAudioFile(forReading: source)
        let duration = Double(audio.length) / audio.processingFormat.sampleRate
        var plan: [NoviTranscriptSection] = []
        var end = 0.0
        for section in sections.sorted(by: { $0.start < $1.start }) {
            let start = min(duration, max(0, section.start))
            if start - end > 0.05 { plan.append(NoviTranscriptSection(start: end, duration: start - end, text: "", complete: false)) }
            let stop = min(duration, section.start + section.duration)
            if stop > start {
                plan.append(NoviTranscriptSection(start: start, duration: stop - start, text: section.text, complete: section.complete))
            }
            end = max(end, stop)
        }
        if duration - end > 0.05 { plan.append(NoviTranscriptSection(start: end, duration: duration - end, text: "", complete: false)) }
        var result: [String] = []
        for (index, section) in plan.enumerated() {
            try Task.checkCancellation(); onProgress?(index + 1, plan.count)
            if section.complete { result.append(section.text); continue }
            var offset = section.start
            let stop = section.start + section.duration
            while offset < stop {
                let length = min(24, stop - offset)
                let start = offset
                let wav = try await Task.detached(priority: .utility) {
                    try NoviCloudTranscription.pcmPart(url: source, start: start, duration: length)
                }.value
                let part = LectureRecorder.documentsURL.appendingPathComponent("speech-repair-" + UUID().uuidString + ".wav")
                try wav.write(to: part, options: .atomic)
                defer { try? FileManager.default.removeItem(at: part) }
                result.append(try await transcribeLivePart(fileName: part.lastPathComponent))
                offset += length
            }
        }
        return result.filter { !$0.isEmpty }.reduce("") { NoviTranscriptJoiner.join($0, $1) }
    }

    /// Recovery while the microphone remains owned by the recorder. The bounded
    /// file recognizer has a deadline and cannot acquire an audio session.
    static func transcribeLivePart(fileName: String) async throws -> String {
        let url = LectureRecorder.documentsURL.appendingPathComponent(fileName)
        let audio = try AVAudioFile(forReading: url)
        let duration = Double(audio.length) / audio.processingFormat.sampleRate
        let wav = try await Task.detached(priority: .utility) {
            try NoviCloudTranscription.pcmPart(url: url, start: 0, duration: duration)
        }.value
        if NoviTranscriptAudio.isSilentWAV(wav) { return "" }
        let locale = preferredLocales().first ?? Locale(identifier: "en-US")
        do {
            let text = try await transcribeWithSFSpeech(fileURL: url, locale: locale)
            try Task.checkCancellation()
            guard !text.isEmpty else { throw NoviCloudFailure(message: "No speech result for this section.") }
            return text
        } catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            return try await NoviCloudTranscription.transcribe(url: url)
        }
    }

    private static func transcribeOnDevice(fileName: String) async throws -> String {
        let fileURL = LectureRecorder.documentsURL.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw NSError(
                domain: "NoviAI",
                code: 110,
                userInfo: [NSLocalizedDescriptionKey: "The lecture audio file could not be found."]
            )
        }

        let finishedAudio = try AVAudioFile(forReading: fileURL)
        guard finishedAudio.length > 0 else {
            throw NSError(
                domain: "NoviAI",
                code: 116,
                userInfo: [NSLocalizedDescriptionKey: "The lecture recording is empty, so there is no audio to transcribe."]
            )
        }

        // First choice: Apple's newer SpeechAnalyzer model. Apple specifically
        // describes it as suited to long-form/distant audio such as lectures.
        if #available(iOS 26.0, *), SpeechTranscriber.isAvailable {
            let analyzerLocales = preferredLocales()
            for locale in analyzerLocales.prefix(2) {
                do {
                    let text = try await transcribeWithSpeechAnalyzer(fileURL: fileURL, requestedLocale: locale)
                    if wordCount(text) >= 1 { return text }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    print("[NoviTranscript] SpeechAnalyzer pass failed for \(locale.identifier): \(error.localizedDescription)")
                }
            }
        }

        // Fallback: the established SFSpeechRecognizer file API. This gives
        // Novi a second independent transcription path instead of leaving a
        // lecture blank if the newer analyzer or its assets are unavailable.
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw NSError(
                domain: "NoviAI",
                code: 114,
                userInfo: [NSLocalizedDescriptionKey: "Speech Recognition permission is not enabled for Novi."]
            )
        }

        var bestFallback = ""
        for locale in preferredLocales() {
            do {
                let text = try await transcribeWithSFSpeech(fileURL: fileURL, locale: locale)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if wordCount(text) > wordCount(bestFallback) { bestFallback = text }
                if wordCount(text) >= 1 { return text }
            } catch {
                print("[NoviTranscript] SFSpeech file pass failed for \(locale.identifier): \(error.localizedDescription)")
            }
        }

        if wordCount(bestFallback) >= 1 { return bestFallback }

        throw NSError(
            domain: "NoviAI",
            code: 113,
            userInfo: [NSLocalizedDescriptionKey: "Novi could not detect enough speech in this recording."]
        )
    }

    @available(iOS 26.0, *)
    private static func transcribeWithSpeechAnalyzer(fileURL: URL, requestedLocale: Locale) async throws -> String {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale) else {
            throw NSError(
                domain: "NoviAI",
                code: 112,
                userInfo: [NSLocalizedDescriptionKey: "SpeechAnalyzer does not support \(requestedLocale.identifier) on this iPad."]
            )
        }

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: []
        )

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            // Do not make a recording wait for a large speech-model download.
            _ = request
            throw NoviCloudFailure(message: "The local speech model is not installed.")
        }

        let audioFile = try AVAudioFile(forReading: fileURL)
        let collector = Task { () throws -> String in
            var text = ""
            for try await result in transcriber.results {
                let piece = String(result.text.characters)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !piece.isEmpty else { continue }
                if !text.isEmpty { text += " " }
                text += piece
            }
            return text
        }

        defer { collector.cancel() }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        var expired = false
        let deadline = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 30_000_000_000) }
            catch { return }
            expired = true
            await analyzer.cancelAndFinishNow()
        }
        defer { deadline.cancel() }
        if let finalSample = try await analyzer.analyzeSequence(from: audioFile) {
            try await analyzer.finalizeAndFinish(through: finalSample)
        } else {
            await analyzer.cancelAndFinishNow()
        }

        let result = try await collector.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if expired { throw NoviCloudFailure(message: "Local transcription timed out; trying the backup.") }
        return result
    }

    private static func transcribeWithSFSpeech(fileURL: URL, locale: Locale) async throws -> String {
        let request = NoviFileSpeechRequest()
        return try await withTaskCancellationHandler {
            try await request.run(url: fileURL, locale: locale)
        } onCancel: {
            Task { @MainActor in request.cancel() }
        }
    }

    private static func preferredLocales() -> [Locale] {
        var identifiers: [String] = []
        let preferred = Locale.preferredLanguages.first ?? Locale.current.identifier
        identifiers.append(preferred)
        identifiers.append(Locale.current.identifier)
        identifiers.append("en-US")
        identifiers.append("he-IL")

        var seen = Set<String>()
        var result: [Locale] = []
        for identifier in identifiers {
            let normalized = identifier.lowercased()
            if seen.insert(normalized).inserted {
                result.append(Locale(identifier: identifier))
            }
        }
        return result
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }
}

@MainActor
enum NoviLecturerQuestionEngine {
    static func generate(context: String, time: String) async throws -> String {
        let source = cleanTranscriptSource(context)
        let words = source.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 3 else {
            throw NSError(domain: "NoviAI", code: 120, userInfo: [
                NSLocalizedDescriptionKey: "Novi needs a few more spoken words before it can suggest a lecturer question."
            ])
        }
        let lecture = transcriptWindow(source)

        // A short lecture can support a narrow question. Ask for grounded options
        // once and assess them locally before using another model judgement.
        let raw = try await NoviAI.performResponse(
            instructions: """
            You are a student asking a lecturer a useful question about what they JUST taught.
            Only use the supplied lecture speech. Do not use textbook facts or the notebook.
            Make three distinct questions, each tied to a particular statement in that speech.
            Prefer an unanswered mechanism, consequence, condition, limitation, or distinction.
            Do not ask why something has its name. Do not ask why a claim is true if the
            question merely repeats a sentence the lecturer already said. Avoid vague
            requests for more detail and made-up examples. A short source needs a narrow question.
            Return only three lines: Q1: ...? / Q2: ...? / Q3: ...?
            """,
            prompt: "CURRENT LECTURE SPEECH:\n\(lecture)"
        )
        let candidates = parseCandidates(raw).filter { questionIsUseful($0, source: lecture) }

        // Exact source vocabulary gives a safe answer without a second generation
        // that might reject its own perfectly serviceable question. Natural
        // paraphrases get one separate grounding check instead.
        if let grounded = candidates.first(where: { isLexicallyGrounded(question: $0, lecture: lecture) }) {
            return grounded
        }
        for candidate in candidates {
            let grounded = try await semanticallyGrounded(candidate, in: lecture)
            if grounded { return candidate }
        }

        // A constrained repair pass handles formatting mistakes and short speech.
        let recovery = try await NoviAI.performResponse(
            instructions: """
            Ask ONE useful, specific question based only on the spoken source.
            Refer to a concrete point the speaker actually made, then ask what remains
            unexplained about its mechanism, condition, consequence, or distinction.
            Do not introduce an outside concept or ask why a term got its name.
            Avoid restating a claim as a why-question. Return QUESTION: <question>?
            If the speech contains no coherent point at all, return NONE.
            """,
            prompt: "CURRENT LECTURE SPEECH:\n\(lecture)"
        )
        let trimmed = recovery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.uppercased() != "NONE" {
            let value = trimmed.uppercased().hasPrefix("QUESTION:")
                ? String(trimmed.dropFirst("QUESTION:".count)) : trimmed
            let candidate = cleanQuestion(value)
            if questionIsUseful(candidate, source: lecture) {
                if isLexicallyGrounded(question: candidate, lecture: lecture) {
                    return candidate
                }
                let grounded = try await semanticallyGrounded(candidate, in: lecture)
                if grounded {
                    return candidate
                }
            }
        }
        throw NSError(domain: "NoviAI", code: 122, userInfo: [
            NSLocalizedDescriptionKey: "The current speech does not yet support a clear lecturer question. Say a little more about the point you want to ask about."
        ])
    }

    private static func questionIsUseful(_ question: String, source: String) -> Bool {
        guard basicQuestionQuality(question), nonTemplatedQuestionQuality(question),
              !isShallowRestatement(question, transcript: source) else { return false }
        let lower = question.lowercased()
        if lower.hasPrefix("what is ") || lower.hasPrefix("what are ") {
            let deeper = ["difference", "determine", "depend", "affect", "change",
                          "versus", "lead to", "happen", "condition", "limit"]
            guard deeper.contains(where: { lower.contains($0) }) else { return false }
        }
        let sourceTerms = tokenSet(source)
        let questionTerms = tokenSet(question)
        // Require a point from the actual lecture even for a natural paraphrase.
        return !sourceTerms.intersection(questionTerms).isEmpty
    }

    private static func semanticallyGrounded(_ question: String, in lecture: String) async throws -> Bool {
        let verdict = try await NoviAI.performResponse(
            instructions: """
            Check whether the proposed lecturer question is fully grounded in the lecture source.
            Natural paraphrases and ordinary grammar words are allowed.
            FAIL only if the question introduces a substantive concept, fact, example, comparison, mechanism or entity that is not supported by the lecture, or if it depends on a likely transcription artifact.
            Return exactly PASS or FAIL.
            """,
            prompt: """
            LECTURE SOURCE:
            \(lecture)

            QUESTION:
            \(question)
            """
        )
        return verdict.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("PASS")
    }

    private static func isLexicallyGrounded(question: String, lecture: String) -> Bool {
        let generic: Set<String> = [
            "what", "why", "how", "when", "where", "which", "could", "would", "does", "do",
            "is", "are", "was", "were", "the", "a", "an", "and", "or", "of", "to", "in",
            "on", "for", "with", "from", "this", "that", "these", "those", "its", "their",
            "role", "function", "functions", "work", "works", "working", "affect", "affects",
            "contribute", "contributes", "relationship", "related", "difference", "differences",
            "explain", "example", "examples", "mean", "means", "important", "overall", "within",
            "between", "more", "less", "change", "changes", "happen", "happens",
            "clarify", "clarifies", "clarification", "detail", "details", "deeper", "reason",
            "mechanism", "process", "connection", "connect", "interact", "interaction", "result",
            "lead", "leads", "because", "explanation", "describe", "describes"
        ]

        func stem(_ raw: Substring) -> String {
            var value = raw.lowercased()
            for suffix in ["ing", "ed", "es", "s"] where value.count > suffix.count + 3 && value.hasSuffix(suffix) {
                value.removeLast(suffix.count)
                break
            }
            return value
        }

        let lectureTokens = Set(lecture.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(stem))
        let questionTokens = question.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(stem)
        let content = questionTokens.filter { $0.count >= 4 && !generic.contains($0) }
        guard !content.isEmpty else { return true }
        let unsupported = content.filter { !lectureTokens.contains($0) }
        // Strict source-only mode: substantive content terms must be present in the lecture.
        return unsupported.isEmpty
    }

    private static func extractLine(prefix: String, from text: String) -> String? {
        for rawLine in text.split(whereSeparator: { $0.isNewline }) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.uppercased().hasPrefix(prefix.uppercased()) else { continue }
            return String(line.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func nonTemplatedQuestionQuality(_ question: String) -> Bool {
        let lower = question.lowercased()
        let weakPatterns = [
            "relationship between",
            "in more detail",
            "could you elaborate on",
            "can you elaborate on",
            "why is this important",
            "why is it important",
            "why did they name",
            "why was it named",
            "why was this named",
            "why is it called",
            "why are they called",
            "where did the name",
            "origin of the name"
        ]

        // One generic phrase can occasionally be natural, but combinations of them
        // are a strong signal that the model produced a noun-slot template rather
        // than a thoughtful student question.
        let matches = weakPatterns.filter { lower.contains($0) }.count
        if matches >= 2 { return false }

        // Name-origin trivia is not a useful lecturer question unless the lecture is
        // explicitly about etymology. It was the source of results such as
        // "Why did they name ice cream ice cream?".
        let namingTrivia = [
            "why did they name", "why was it named", "why was this named",
            "why is it called", "why are they called", "where did the name",
            "origin of the name"
        ]
        if namingTrivia.contains(where: { lower.contains($0) }) { return false }

        if lower.hasPrefix("could you explain the relationship between") ||
            lower.hasPrefix("can you explain the relationship between") {
            return false
        }
        return true
    }

    private static func basicQuestionQuality(_ question: String) -> Bool {
        let clean = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = clean.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 6, words.count <= 48, clean.hasSuffix("?") else { return false }

        let lower = clean.lowercased()
        let forbidden = [
            "transcript", "recording", "timestamp", "notebook",
            "what does overtime", "compare to machine learning",
            "what is the next", "can you repeat"
        ]
        return !forbidden.contains(where: { lower.contains($0) })
    }

    private static func cleanTranscriptSource(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let marker = text.range(of: "[CURRENT LECTURE TRANSCRIPT — PRIMARY SOURCE]") {
            text = String(text[marker.upperBound...])
            if let secondary = text.range(of: "[STUDENT NOTES — SECONDARY SOURCE]") {
                text = String(text[..<secondary.lowerBound])
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func transcriptWindow(_ transcript: String) -> String {
        let words = transcript.split(whereSeparator: { $0.isWhitespace })
        if words.count <= 950 { return transcript }

        // Keep recent material dominant, while retaining enough earlier context for
        // pronouns, comparisons and concepts introduced earlier in the lecture.
        let opening = words.prefix(140).joined(separator: " ")
        let recent = words.suffix(760).joined(separator: " ")
        return opening + "\n…\n" + recent
    }

    private static func parseCandidates(_ raw: String) -> [String] {
        var normalized = raw
        for marker in [" Q2:", " Q3:", " Q4:", " Q5:", " B:", " C:", " 2.", " 3.", " 4.", " 5."] {
            normalized = normalized.replacingOccurrences(of: marker, with: "\n" + marker.trimmingCharacters(in: .whitespaces))
        }

        var result: [String] = []
        for line in normalized.split(whereSeparator: { $0.isNewline }) {
            var value = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            let prefixes = ["Q1:", "Q2:", "Q3:", "Q4:", "Q5:", "A:", "B:", "C:", "1.", "2.", "3.", "4.", "5.", "-", "•"]
            for prefix in prefixes where value.hasPrefix(prefix) {
                value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
            let cleaned = cleanQuestion(value)
            if !cleaned.isEmpty && !result.contains(cleaned) { result.append(cleaned) }
        }
        return Array(result.prefix(5))
    }

    private static func cleanQuestion(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: "**", with: "")
        let prefixes = ["Q1:", "Q2:", "Q3:", "Q4:", "Q5:", "A:", "B:", "C:", "1.", "2.", "3.", "4.", "5.", "-", "•"]
        for prefix in prefixes where value.hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ "))
        if let newline = value.firstIndex(of: "\n") {
            value = String(value[..<newline]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !value.isEmpty && !value.hasSuffix("?") { value += "?" }
        return value
    }

    private static func isHighQuality(_ question: String, transcript: String, subjectTerms: [String]) -> Bool {
        let clean = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let questionWords = clean.split(whereSeparator: { $0.isWhitespace })
        // A short recording often supports a concise seven- or eight-word question.
        // The previous nine-word minimum rejected good questions after the model and
        // critic had already approved them, causing the 50-second failure alert.
        if questionWords.count < 7 || questionWords.count > 42 { return false }
        if !clean.hasSuffix("?") { return false }

        let lower = clean.lowercased()
        let forbidden = [
            "minute", "timestamp", "recording", "transcript", "notebook", "your notes",
            "next lecture", "this lecture", "this topic", "this point", "what did you say",
            "what is the next", "what should i note", "can you repeat"
        ]
        if forbidden.contains(where: { lower.contains($0) }) { return false }

        if lower.hasPrefix("what is ") || lower.hasPrefix("what are ") {
            let depthSignals = ["difference", "determine", "depend", "affect", "change", "relationship", "versus", "under what", "lead to", "apply"]
            if !depthSignals.contains(where: { lower.contains($0) }) { return false }
        }

        if isShallowRestatement(clean, transcript: transcript) { return false }

        let questionTokens = tokenSet(clean)
        let transcriptTokens = tokenSet(transcript)
        let groundedByTerms = subjectTerms.contains { term in
            let termTokens = tokenSet(term)
            return !termTokens.isDisjoint(with: questionTokens)
        }
        let groundedByTranscript = questionTokens.intersection(transcriptTokens).count >= 2
        guard groundedByTerms || groundedByTranscript else { return false }

        let depthSignals = [
            "determin", "depend", "condition", "exception", "limit", "boundary", "versus", "compare",
            "differ", "relationship", "mechanism", "process", "pathway", "regulat", "interact", "affect",
            "consequence", "predict", "would", "if ", "instead", "under what", "lead to", "cause", "allow",
            "prevent", "location", "specific", "distinguish", "case", "when"
        ]
        let hasDepthSignal = depthSignals.contains(where: { lower.contains($0) })
        let naturalDeepOpening = [
            "how does ", "how do ", "how can ", "how would ",
            "what happens if ", "what would happen if ", "why would ",
            "under what conditions ", "in what way "
        ].contains(where: { lower.hasPrefix($0) })
        let connectsIdeas = lower.contains(" and ") && questionWords.count >= 13
        return hasDepthSignal || naturalDeepOpening || connectsIdeas
    }

    private static func isShallowRestatement(_ question: String, transcript: String) -> Bool {
        let lower = question.lowercased()
        let startsLikeRestatement = lower.hasPrefix("why ") || lower.hasPrefix("why does ") || lower.hasPrefix("why is ") || lower.hasPrefix("how come ")
        guard startsLikeRestatement else { return false }

        let ignore: Set<String> = [
            "why", "how", "what", "which", "does", "do", "did", "is", "are", "was", "were", "the", "a", "an",
            "of", "to", "in", "on", "for", "and", "or", "that", "this", "it", "its", "most", "more", "really"
        ]
        let qTokens = Set(normalizedTokens(question).filter { $0.count >= 3 && !ignore.contains($0) })
        guard qTokens.count >= 2 else { return true }

        let sentences = transcript
            .replacingOccurrences(of: "\n", with: " ")
            .components(separatedBy: CharacterSet(charactersIn: ".!?"))
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        for sentence in sentences {
            let sTokens = Set(normalizedTokens(sentence).filter { $0.count >= 3 && !ignore.contains($0) })
            guard !sTokens.isEmpty else { continue }
            let overlap = qTokens.intersection(sTokens).count
            let coverage = Double(overlap) / Double(max(1, qTokens.count))
            let novel = qTokens.subtracting(sTokens).count
            if coverage >= 0.78 && novel <= 1 { return true }
        }
        return false
    }

    private static func importantTerms(in text: String) -> [String] {
        let stop: Set<String> = [
            "about", "after", "again", "also", "because", "before", "being", "between", "could",
            "does", "doing", "during", "each", "from", "going", "have", "having", "into", "just",
            "like", "more", "most", "other", "really", "should", "some", "something", "than", "that",
            "their", "there", "these", "they", "thing", "this", "those", "through", "very", "what",
            "when", "where", "which", "while", "with", "would", "your", "lecture", "student", "teacher",
            "explain", "example", "basically", "okay", "right", "think", "know", "mean"
        ]

        var counts: [String: Int] = [:]
        var lastPosition: [String: Int] = [:]
        let tokens = normalizedTokens(text)
        for (index, token) in tokens.enumerated() {
            guard token.count >= 4, !stop.contains(token) else { continue }
            counts[token, default: 0] += 1
            lastPosition[token] = index
        }

        return counts.keys.sorted { a, b in
            let scoreA = (counts[a] ?? 0) * 1000 + (lastPosition[a] ?? 0)
            let scoreB = (counts[b] ?? 0) * 1000 + (lastPosition[b] ?? 0)
            return scoreA > scoreB
        }
    }

    private static func tokenSet(_ text: String) -> Set<String> {
        Set(normalizedTokens(text).filter { $0.count >= 4 })
    }

    private static func normalizedTokens(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }
}
