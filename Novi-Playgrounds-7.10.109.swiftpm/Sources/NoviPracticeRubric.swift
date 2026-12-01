import Foundation
import FoundationModels

@Generable
enum NoviCriterionStatus {
    case met
    case missing
    case contradicted
    case uncertain
}

@Generable
struct NoviPracticeCriterion {
    @Guide(description: "One essential idea actually asked for. A single-fact question normally has one idea. Do not add optional details.")
    var requirement: String
    @Guide(description: "Briefly compare the student's meaning to this requirement. For missing or contradicted, identify the specific omission or factual error, not just the reference answer.")
    var comparison: String
    @Guide(description: "met for a semantically correct idea, missing for an absent required idea, contradicted for a factual error, uncertain only when meaning truly cannot be assessed. Harmless typos and synonyms are not errors.")
    var status: NoviCriterionStatus
}

@Generable
struct NoviPracticeRubric {
    @Guide(description: "Assess only the essential requested ideas, usually one. Use one to six criteria.")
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
