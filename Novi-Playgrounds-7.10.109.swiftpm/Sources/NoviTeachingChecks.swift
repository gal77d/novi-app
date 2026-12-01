import Foundation

/// Local routing and surface checks, not a claim of semantic understanding.
enum NoviTeachingChecks {
    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func asksForAnotherExplanation(_ text: String) -> Bool {
        let value = words(text).joined(separator: " ")
        let signals: [String] = [
            "don t understand", "dont understand", "do not understand", "didn t understand",
            "don t get", "dont get", "do not get", "still confused", "i m confused",
            "im confused", "i am confused", "i m lost", "im lost", "i am lost",
            "doesn t make sense", "does not make sense", "explain again",
            "explain it again", "explain differently", "explain it differently",
            "simpler", "simplify", "break it down", "not following", "what do you mean", "too complicated", "too complex",
            "still don t", "still dont", "לא הבנתי", "לא מבין", "לא מבינה"
        ]
        return signals.contains(where: { value.contains($0) })
    }

    static func repeatsExplanation(_ candidate: String, previous: String) -> Bool {
        let a = words(candidate)
        let b = words(previous)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        guard a.count >= 12, b.count >= 12 else { return false }
        var previousPhrases = Set<String>()
        for index in 0...(b.count - 5) {
            previousPhrases.insert(b[index..<(index + 5)].joined(separator: " "))
        }
        var repeated = 0
        for index in 0...(a.count - 5) {
            if previousPhrases.contains(a[index..<(index + 5)].joined(separator: " ")) { repeated += 1 }
        }
        // Allow shared terminology; reject copying most of the explanation.
        return Double(repeated) / Double(a.count - 4) >= 0.65
    }

    static func isAnswerablePracticePrompt(_ prompt: String, expected: String) -> Bool {
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = words(clean)
        guard tokens.count >= 2, tokens.count <= 100 else { return false }
        let starts: Set<String> = ["what", "why", "how", "which", "when", "where", "who",
                                   "is", "are", "does", "do", "can", "could", "would", "will"]
        let commands: Set<String> = ["explain", "describe", "name", "identify", "compare",
                                     "calculate", "find", "state", "list", "define", "give",
                                     "distinguish", "summarize", "determine", "outline"]
        let directQuestion = clean.hasSuffix("?") && starts.contains(tokens[0])
        let command = commands.contains(tokens[0])
        // Also permit a short setup followed by an actual question.
        let sentences = clean.components(separatedBy: CharacterSet(charactersIn: ".!\n"))
        let tail = sentences.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? clean
        let tailWords = words(tail)
        let scenarioQuestion = clean.hasSuffix("?") && starts.contains(tailWords.first ?? "")
        guard directQuestion || command || scenarioQuestion else { return false }
        let answerWords = words(expected)
        if answerWords.count >= 5 && tokens.joined(separator: " ").contains(answerWords.joined(separator: " ")) {
            return false
        }
        return true
    }
}
