import Foundation

struct NoviPracticeAuditSummary {
    var selectedIndex: Int?
    var comparableChoices: Bool
    var explanation: String
}

enum NoviPracticeMultipleChoice {
    static func repeatsPrompt(_ prompt: String, previous: [String]) -> Bool {
        func canonical(_ text: String) -> String {
            text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return previous.contains { canonical($0) == canonical(prompt) }
    }

    static func validOptions(_ options: [String], correctIndex: Int) -> Bool {
        guard options.count == 4, options.indices.contains(correctIndex) else { return false }
        // Preserve signs, decimals and mathematical symbols: -1 and +1 are
        // different answers, not punctuation variants of the same choice.
        let normalized = options.map {
            $0.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n.?!"))
        }
        guard normalized.allSatisfy({ !$0.isEmpty }), Set(normalized).count == 4 else { return false }
        guard options.allSatisfy({ $0.count <= 600 }) else { return false }
        for option in options {
            let text = NoviPracticeCoverage.normalized(option)
            if ["all of the above", "none of the above", "all the above", "none the above"].contains(text) { return false }
            if text.hasPrefix("not "), text.split(separator: " ").count <= 5 { return false }
        }
        // Truth and overlap depend on the stem. The source-based audit handles
        // these; lexical containment alone cannot establish ambiguity.
        return true
    }

    static func accepts(_ audit: NoviPracticeAuditSummary, correctIndex: Int) -> Bool {
        (0..<4).contains(correctIndex) && audit.selectedIndex == correctIndex
            && audit.comparableChoices
            && !audit.explanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func score(question: NoviPracticeQuestion, selectedIndex: Int) -> NoviPracticeFeedback? {
        guard let correct = question.correctOptionIndex,
              validOptions(question.options, correctIndex: correct),
              question.options.indices.contains(selectedIndex) else { return nil }
        return NoviPracticeFeedback(
            result: selectedIndex == correct ? "Correct" : "Incorrect",
            feedback: question.explanation,
            correctAnswer: question.options[correct]
        )
    }
}
