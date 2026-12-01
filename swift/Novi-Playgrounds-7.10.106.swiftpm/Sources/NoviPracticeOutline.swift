import Foundation

struct NoviPracticeObjectiveDraft: Generable {
    var objective: String
    var evidence: String
}

struct NoviPracticeOutline: Generable {
    var objectives: [NoviPracticeObjectiveDraft]
}
