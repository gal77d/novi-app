import FoundationModels

@Generable
enum NoviPracticeSolvedChoice {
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
@Generable
struct NoviPracticeChoiceAudit {
    @Guide(description: "Solve the question without an answer key. Choose the single correct option supported by the source. Choose ambiguous if multiple choices reasonably answer the stem; unsupported if the source does not teach the required answer. Related wrong terms need not appear in the source.")
    var answer: NoviPracticeSolvedChoice
    @Guide(description: "True when the options are comparable plausible choices of the same kind: e.g. four cell parts, four processes, or four values. Names such as nucleus and ribosomes are valid wrong answers to a membrane-function question. False for joke answers, unrelated filler, or near-synonyms of the correct answer.")
    var comparableChoices: Bool
    @Guide(description: "Briefly explain the selected answer from the source. If ambiguous, unsupported, or poor choices, state the specific defect. No option letters or numbers in the explanation.")
    var explanation: String

    var summary: NoviPracticeAuditSummary {
        NoviPracticeAuditSummary(selectedIndex: answer.index,
            comparableChoices: comparableChoices, explanation: explanation)
    }
}
