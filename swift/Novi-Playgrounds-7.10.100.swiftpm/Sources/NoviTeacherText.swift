import Foundation

/// Remove presentation wrappers, not scientific notation or punctuation.
enum NoviTeacherText {
    struct Item: Equatable {
        let marker: String
        var text: String
    }
    enum Block: Equatable {
        case paragraph(String)
        case list([Item])
    }

    /// Preserve the model's choice of prose/list. Spacing belongs to the view,
    /// not repeated newline characters whose height changes with lineSpacing.
    static func blocks(_ raw: String) -> [Block] {
        let source = readable(raw)
        let itemPattern = try? NSRegularExpression(pattern: #"^\s*([•*+\-]|[0-9]+[.)])\s+(.+)$"#)
        var blocks: [Block] = [], paragraph: [String] = [], items: [Item] = []
        var afterBlank = false
        func flushParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))); paragraph.removeAll() }
        }
        func flushList() {
            if !items.isEmpty { blocks.append(.list(items)); items.removeAll() }
        }
        for rawLine in source.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flushParagraph(); afterBlank = true; continue }
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            if let match = itemPattern?.firstMatch(in: line, range: range),
               let markerRange = Range(match.range(at: 1), in: line),
               let textRange = Range(match.range(at: 2), in: line) {
                flushParagraph()
                let rawMarker = String(line[markerRange])
                let marker = ["*", "+", "-"].contains(rawMarker) ? "•" : rawMarker
                items.append(Item(marker: marker, text: String(line[textRange])))
            } else if !items.isEmpty && !afterBlank {
                items[items.count - 1].text += " " + line
            } else {
                flushList()
                paragraph.append(line)
            }
            afterBlank = false
        }
        flushParagraph(); flushList()
        return blocks
    }

    static func readable(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        text = text.replacingOccurrences(of: "(?m)^\\s*#{1,6}\\s+", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?m)^\\s*```[^\\n]*$", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        text = text.replacingOccurrences(of: "\\(", with: "").replacingOccurrences(of: "\\)", with: "")
        text = text.replacingOccurrences(of: "\\[", with: "").replacingOccurrences(of: "\\]", with: "")
        text = text.replacingOccurrences(of: "\\times", with: "×").replacingOccurrences(of: "\\cdot", with: "·")
        text = text.replacingOccurrences(of: "\\leq", with: "≤").replacingOccurrences(of: "\\geq", with: "≥")
        text = text.replacingOccurrences(of: #"\\frac\{([^{}]+)\}\{([^{}]+)\}"#, with: "($1)/($2)", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\\(?:text|mathrm|mathbf)\{([^{}]+)\}"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\$\$([\s\S]*?)\$\$"#, with: "$1", options: .regularExpression)
        return text
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
