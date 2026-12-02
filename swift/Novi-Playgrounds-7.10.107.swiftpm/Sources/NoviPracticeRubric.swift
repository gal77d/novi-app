import Foundation

enum NoviCriterionStatus: String, Generable {
    case met
    case missing
    case contradicted
    case uncertain
}

struct NoviPracticeCriterion: Generable {
    var requirement: String
    var comparison: String
    var status: NoviCriterionStatus
}

struct NoviPracticeRubric: Generable {
    var criteria: [NoviPracticeCriterion]
}

/// Scores semantic criteria without requiring the model to reproduce three exact
/// quotations. Never substitutes a partial score when generation itself fails.
enum NoviPracticeRubricChecks {
    static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?\"“”"))
    }

    static func assess(_ rubric: NoviPracticeRubric, question: NoviPracticeQuestion,
                       student: String, source: String) -> NoviPracticeFeedback? {
        guard !student.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !rubric.criteria.isEmpty, rubric.criteria.count <= 6 else { return nil }
        var met = 0
        var problems: [String] = []
        for criterion in rubric.criteria {
            let requirement = criterion.requirement.trimmingCharacters(in: .whitespacesAndNewlines)
            let comparison = criterion.comparison.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !requirement.isEmpty, !comparison.isEmpty else { return nil }
            switch criterion.status {
            case .met: met += 1
            case .missing, .contradicted: problems.append(comparison)
            case .uncertain: return nil
            }
        }
        let result: String
        if problems.isEmpty { result = "Correct" }
        else if met == 0 { result = "Incorrect" }
        else { result = "Partially correct" }
        let feedback = problems.isEmpty
            ? "Your answer covers the required idea\(met == 1 ? "" : "s")."
            : problems.joined(separator: "\n")
        return NoviPracticeFeedback(result: result, feedback: feedback, correctAnswer: question.expectedAnswer)
    }
}
