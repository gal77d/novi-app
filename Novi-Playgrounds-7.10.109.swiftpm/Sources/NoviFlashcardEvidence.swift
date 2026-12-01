import Foundation

/// Validate quotations from OCR notes without requiring grammatical full sentences.
enum NoviFlashcardEvidence {
    static func supported(_ evidence: String, source: String) -> Bool {
        let quote = NoviPracticeCoverage.normalized(evidence)
        let material = NoviPracticeCoverage.normalized(source)
        guard quote.count >= 8, quote.split(separator: " ").count >= 2 else { return false }
        return (" " + material + " ").contains(" " + quote + " ")
    }
}
