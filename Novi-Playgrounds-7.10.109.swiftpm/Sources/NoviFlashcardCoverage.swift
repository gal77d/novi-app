import Foundation

/// Examine every passage locally before choosing verbatim evidence for generation.
/// At most 15 evidence sections and 45 cards; no paid summarisation pass.
enum NoviFlashcardCoverage {
    static func sections(_ passages: [NoviPracticePassage]) -> [NoviPracticePassage] {
        guard passages.count > 8 else { return passages }
        let count = min(15, max(8, (passages.count + 1) / 2))
        var result: [NoviPracticePassage] = []
        for slot in 0..<count {
            let start = slot * passages.count / count
            let end = (slot + 1) * passages.count / count
            let group = Array(passages[start..<end])
            let budget = max(8, 5500 / max(1, group.count) - 80)
            let excerpts = group.map { passage in
                "[\(String(passage.label.prefix(60)))]\n" + evidence(passage.text, budget: budget)
            }
            result.append(NoviPracticePassage(label: "Material section \(slot + 1)",
                                              text: String(excerpts.joined(separator: "\n\n").prefix(6500))))
        }
        return result
    }
    static func evidence(_ text: String, budget: Int) -> String {
        guard text.count > budget else { return text }
        // Whole source sentences/lines only; never create a model-written substitute.
        var units = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if units.count < 3 {
            let sentences = text.components(separatedBy: ". ")
            units = sentences.enumerated().map { index, part in
                index == sentences.count - 1 ? part : part + "."
            }
        }
        let keywords = [" is ", " are ", " means ", "defined", "because", "therefore", "unlike", "=", "principle", "law", "function", "גורם", "תפקיד"]
        let ranked = units.enumerated().sorted { a, b in
            func score(_ item: (offset: Int, element: String)) -> Int {
                let line = item.element.lowercased()
                return keywords.filter { line.contains($0) }.count * 3 + (item.offset == 0 ? 2 : 0)
            }
            let left = score(a), right = score(b)
            return left == right ? a.offset < b.offset : left > right
        }
        var selected: [(Int, String)] = []
        var used = 0
        for item in ranked where used + item.element.count + 1 <= budget {
            selected.append((item.offset, item.element)); used += item.element.count + 1
        }
        // If the source is a single unpunctuated line, retain a contiguous excerpt.
        if selected.isEmpty { return String(text.prefix(budget)) }
        return selected.sorted { $0.0 < $1.0 }.map { $0.1 }.joined(separator: "\n")
    }
}
