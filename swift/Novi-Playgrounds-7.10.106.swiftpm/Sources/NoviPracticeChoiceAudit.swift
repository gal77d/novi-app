import Foundation

enum NoviPracticeSolvedChoice: String, Generable {
    case first
    case second
    case third
    case fourth
    case ambiguous
    case unsupported

    var index: Int? {
        switch self {
        case .first: return 0
        case .second: return 1
        case .third: return 2
        case .fourth: return 3
        case .ambiguous, .unsupported: return nil
        }
    }
}

/// Solve the actual MCQ. A distractor is an incorrect answer to the stem;
/// it need not be a false standalone statement or appear in the source.
struct NoviPracticeChoiceAudit: Generable {
    var answer: NoviPracticeSolvedChoice
    var comparableChoices: Bool
    var explanation: String

    var summary: NoviPracticeAuditSummary {
        NoviPracticeAuditSummary(selectedIndex: answer.index,
            comparableChoices: comparableChoices, explanation: explanation)
    }
}
