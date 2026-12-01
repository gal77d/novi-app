import Foundation

struct NoviPracticePassage: Equatable {
    let label: String
    let text: String
}

enum NoviPracticeFailure: LocalizedError {
    case modelUnavailable(String)
    case invalidPlan
    case unsuitableObjective(String)

    var errorDescription: String? {
        switch self {
        case .modelUnavailable(let reason): return reason
        case .invalidPlan: return "Practice could not read the model’s topic plan. Your existing questions and answers are kept."
        case .unsuitableObjective(let reason): return reason
        }
    }
}

/// Practice-only source selection. Never changes saved notes or the shared scanner.
enum NoviPracticeMaterial {
    static func passages(from context: String, limit: Int = 1800) -> [NoviPracticePassage] {
        guard limit >= 400 else { return [] }
        var sections: [NoviPracticePassage] = []
        var label = "Study material"
        var lines: [String] = []
        var include = true
        func flush() {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if include && !text.isEmpty { sections.append(NoviPracticePassage(label: label, text: text)) }
            lines.removeAll()
        }
        for line in context.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Only recognize scanner headers, not arbitrary bracketed study text.
            let isHeader = trimmed == "[Notebook]" ||
                (trimmed.hasPrefix("[Page ") && trimmed.hasSuffix("]")) ||
                (trimmed.hasPrefix("[Lecture ") && trimmed.hasSuffix(" transcript]")) ||
                trimmed == "[Whiteboard visual topics]"
            if isHeader {
                flush()
                label = String(trimmed.dropFirst().dropLast())
                include = label != "Notebook" && !label.contains("visual topics")
            } else { lines.append(line) }
        }
        flush()
        var result: [NoviPracticePassage] = []
        for section in sections {
            var rest = section.text[...]
            while !rest.isEmpty {
                let end = rest.index(rest.startIndex, offsetBy: limit, limitedBy: rest.endIndex) ?? rest.endIndex
                var cut = end
                if end != rest.endIndex {
                    let window = rest[..<end]
                    // Prefer a sentence boundary; otherwise a word boundary. Never drop a tail.
                    if let boundary = window.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" || $0 == "\n" }),
                       rest.distance(from: rest.startIndex, to: boundary) > limit / 2 {
                        cut = rest.index(after: boundary)
                    } else if let space = window.lastIndex(where: { $0.isWhitespace }) {
                        cut = rest.index(after: space)
                    }
                }
                let text = String(rest[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { result.append(NoviPracticePassage(label: section.label, text: text)) }
                rest = rest[cut...]
            }
        }
        return result
    }
}
