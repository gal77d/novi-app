import Foundation

/// Scheduling only: answer grading never controls which source topics get covered.
struct NoviPracticeTopic: Equatable {
    var id: String
    var title: String
    var evidence: String
}

enum NoviPracticeCoverage {
    static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).joined(separator: " ")
    }

    static func grounded(_ excerpt: String, in source: String) -> Bool {
        let quote = normalized(excerpt)
        return quote.count >= 12 && normalized(source).contains(quote)
    }

}
