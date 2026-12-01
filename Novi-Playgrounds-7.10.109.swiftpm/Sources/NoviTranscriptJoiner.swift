import Foundation

/// Consecutive recognition requests share a small audio overlap. Remove only
/// matching multiword suffix/prefix sequences at that boundary, not repetitions
/// elsewhere in the lecture.
enum NoviTranscriptJoiner {
    static func join(_ previous: String, _ next: String) -> String {
        let a = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = next.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        let left = a.split(whereSeparator: { $0.isWhitespace })
        let right = b.split(whereSeparator: { $0.isWhitespace })
        func key(_ word: Substring) -> String {
            String(word).lowercased().trimmingCharacters(in: .punctuationCharacters)
        }
        let maximum = min(20, min(left.count, right.count))
        if maximum >= 2 {
            for overlap in stride(from: maximum, through: 2, by: -1) {
                if left.suffix(overlap).map(key) == right.prefix(overlap).map(key) {
                    let remaining = right.dropFirst(overlap).joined(separator: " ")
                    if remaining.isEmpty { return a }
                    var prefix = a
                    // Recognition can temporarily punctuate the end of the old
                    // segment even though the next segment continues that sentence.
                    if prefix.hasSuffix("."), remaining.first?.isLowercase == true {
                        prefix.removeLast()
                    }
                    return prefix + " " + remaining
                }
            }
        }
        return a + " " + b
    }
}
