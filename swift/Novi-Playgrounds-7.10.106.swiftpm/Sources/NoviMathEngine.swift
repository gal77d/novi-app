
import Foundation

/// Math-specific cleanup and deterministic solving used before the language model.
/// The goal is not to replace the tutor model; it prevents OCR mistakes such as
/// reading the algebra variable x as a multiplication sign and handles common
/// one-variable school algebra locally and consistently.
enum NoviMathOCR {
    static func looksLikeEquation(_ text: String) -> Bool {
        let compact = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDigit = compact.contains(where: { $0.isNumber })
        let hasOperator = compact.contains("=")
            || compact.contains("+")
            || compact.contains("-")
            || compact.contains("×")
            || compact.contains("÷")
            || compact.contains("/")
            || compact.contains("^")
        return hasDigit && hasOperator
    }

    static func candidateScore(_ text: String) -> Int {
        guard looksLikeEquation(text) else { return 0 }
        let normalized = normalize(text)
        var score = 8
        score += normalized.filter { $0.isNumber }.count
        score += normalized.filter { "=+-×÷/*^()".contains($0) }.count * 2
        if normalized.range(of: #"\d\s*[xX](?![A-Za-z])"#, options: .regularExpression) != nil { score += 7 }
        if normalized.range(of: #"\b[xX]\b"#, options: .regularExpression) != nil { score += 5 }
        if normalized.filter({ $0 == "=" }).count == 1 { score += 6 }
        if normalized.contains("/") { score += 4 }
        if text.contains("\n") { score += 2 }
        if normalized.contains("sin") || normalized.contains("cos") || normalized.contains("tan") { score += 3 }
        if normalized.contains("http") || normalized.count > 140 { score -= 14 }
        return score
    }

    static func bestCandidate(_ candidates: [String]) -> String? {
        let cleaned = candidates
            .map(normalize)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let first = cleaned.first else { return nil }
        let scored = cleaned.map { ($0, candidateScore($0)) }
        if let best = scored.max(by: { $0.1 < $1.1 }), best.1 > 0 {
            return best.0
        }
        return first
    }

    static func normalize(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "＝", with: "=")
            .replacingOccurrences(of: "➗", with: "÷")
            .replacingOccurrences(of: "∙", with: "·")
            .replacingOccurrences(of: "⋅", with: "·")
            .replacingOccurrences(of: "✕", with: "×")
            .replacingOccurrences(of: "²", with: "^2")
            .replacingOccurrences(of: "³", with: "^3")
            .replacingOccurrences(of: "⁴", with: "^4")
            .replacingOccurrences(of: "⁵", with: "^5")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        text = collapseStackedFractionsIfNeeded(in: text)

        guard looksLikeEquation(text) else { return text }

        // If Vision returns the multiplication glyph where a school-algebra variable
        // obviously belongs (e.g. "3 × - 5 = 20"), restore x. A true multiplication
        // such as 3 × 5 is left untouched because the glyph is followed by a number.
        text = text.replacingOccurrences(
            of: #"(?<=\d)\s*[×]\s*(?=[+\-=)]|$)"#,
            with: "x",
            options: .regularExpression
        )

        // Latin X/x next to a coefficient is a variable, never multiplication.
        text = text.replacingOccurrences(
            of: #"(?<=\d)\s+[xX](?=\b|\s|[+\-=*/)])"#,
            with: "x",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"\bX\b"#,
            with: "x",
            options: .regularExpression
        )

        // Frequent handwriting OCR confusions, but only in clearly numeric slots.
        text = text.replacingOccurrences(
            of: #"(?<=[+\-=(*/])\s*[sS]\s*(?=[+\-=)*/]|$)"#,
            with: "5",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"(?<=[+\-=(*/])\s*[oO]\s*(?=[+\-=)*/]|$)"#,
            with: "0",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"(?<=[+\-=(*/])\s*[lI]\s*(?=[+\-=)*/]|$)"#,
            with: "1",
            options: .regularExpression
        )

        text = text.replacingOccurrences(of: #"\s*=\s*"#, with: " = ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*([+\-*/×÷])\s*"#, with: " $1 ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func collapseStackedFractionsIfNeeded(in raw: String) -> String {
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else { return raw }

        if lines.count >= 3,
           isFractionBarLine(lines[1]),
           isSimpleMathTerm(lines[0]),
           let split = splitDenominatorAndTail(lines[2]) {
            return "(\(lines[0]))/(\(split.denominator))\(split.tail.isEmpty ? "" : " \(split.tail)")"
        }

        // Two arbitrary OCR rows are not automatically a fraction. The spatial Vision
        // pass reconstructs two-line fractions using bounding boxes; flattening unrelated
        // rows here was the main cause of jumbled numbers in earlier builds.
        return lines.joined(separator: " ")
    }

    private static func isFractionBarLine(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        let barCharacters = CharacterSet(charactersIn: "-_=~—–")
        return compact.unicodeScalars.allSatisfy { barCharacters.contains($0) }
    }

    private static func isSimpleMathTerm(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard !compact.isEmpty else { return false }
        if compact.contains("=") { return false }
        return compact.range(of: #"^[A-Za-z0-9xXπθ\(\)\[\]\{\}\.+\-√]+$"#, options: .regularExpression) != nil
    }

    private static func splitDenominatorAndTail(_ line: String) -> (denominator: String, tail: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let eqRange = trimmed.range(of: "=") {
            let denominator = trimmed[..<eqRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let remainder = trimmed[eqRange.lowerBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSimpleMathTerm(denominator) else { return nil }
            return (denominator, remainder)
        }

        if isSimpleMathTerm(trimmed) {
            return (trimmed, "")
        }

        return nil
    }
}

enum NoviLinearEquationSolver {
    private struct LinearValue {
        var coefficient: Double
        var constant: Double

        static let zero = LinearValue(coefficient: 0, constant: 0)
        var isConstant: Bool { abs(coefficient) < 1e-12 }

        static func + (lhs: LinearValue, rhs: LinearValue) -> LinearValue {
            .init(coefficient: lhs.coefficient + rhs.coefficient, constant: lhs.constant + rhs.constant)
        }

        static func - (lhs: LinearValue, rhs: LinearValue) -> LinearValue {
            .init(coefficient: lhs.coefficient - rhs.coefficient, constant: lhs.constant - rhs.constant)
        }

        static prefix func - (value: LinearValue) -> LinearValue {
            .init(coefficient: -value.coefficient, constant: -value.constant)
        }
    }

    private enum Token: Equatable {
        case number(Double)
        case variable
        case plus, minus, multiply, divide, leftParen, rightParen
    }

    static func solveIfSupported(_ raw: String) -> String? {
        let normalized = NoviMathOCR.normalize(raw)
        let compact = normalized.replacingOccurrences(of: " ", with: "")

        if compact.filter({ $0 == "=" }).count == 1 {
            let parts = compact.split(separator: "=", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let left = evaluateLinear(String(parts[0])),
                  let right = evaluateLinear(String(parts[1])) else {
                return nil
            }

            let coefficient = left.coefficient - right.coefficient
            let constantDifference = right.constant - left.constant

            if abs(coefficient) < 1e-12 {
                if abs(constantDifference) < 1e-12 {
                    return "\(normalized)\n\nBoth sides are equivalent, so the equation has infinitely many solutions."
                }
                return "\(normalized)\n\nThe x-terms cancel but the constants disagree, so there is no solution."
            }

            let x = constantDifference / coefficient
            guard x.isFinite else { return nil }

            return """
            \(normalized)

            Collect the x-terms on one side and constants on the other:
            \(format(coefficient))x = \(format(constantDifference))

            Divide by \(format(coefficient)):
            x = \(format(x))
            """
        }

        // Pure arithmetic expression: calculate locally instead of asking the model.
        if !compact.lowercased().contains("x"),
           let value = evaluateLinear(compact),
           value.isConstant,
           value.constant.isFinite {
            return "\(normalized)\n\n= \(format(value.constant))"
        }

        return nil
    }

    private static func evaluateLinear(_ raw: String) -> LinearValue? {
        guard !raw.isEmpty,
              !raw.contains("^"),
              !raw.contains("²"),
              !raw.contains("√") else { return nil }

        guard let tokens = tokenize(raw) else { return nil }
        var parser = Parser(tokens: tokens)
        guard let value = parser.parseExpression(), parser.isAtEnd else { return nil }
        return value
    }

    private static func tokenize(_ raw: String) -> [Token]? {
        var basic: [Token] = []
        let chars = Array(raw)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
                continue
            }

            if c.isNumber || c == "." {
                var j = i
                var text = ""
                var dots = 0
                while j < chars.count, chars[j].isNumber || chars[j] == "." {
                    if chars[j] == "." { dots += 1 }
                    if dots > 1 { return nil }
                    text.append(chars[j])
                    j += 1
                }
                guard let value = Double(text) else { return nil }
                basic.append(.number(value))
                i = j
                continue
            }

            switch c {
            case "x", "X":
                basic.append(.variable)
            case "+":
                basic.append(.plus)
            case "-":
                basic.append(.minus)
            case "*", "×", "·":
                basic.append(.multiply)
            case "/", "÷":
                basic.append(.divide)
            case "(":
                basic.append(.leftParen)
            case ")":
                basic.append(.rightParen)
            default:
                return nil
            }
            i += 1
        }

        // Insert implicit multiplication for school algebra such as 3x and 2(x + 1).
        var expanded: [Token] = []
        for token in basic {
            if let previous = expanded.last, needsImplicitMultiply(previous, token) {
                expanded.append(.multiply)
            }
            expanded.append(token)
        }
        return expanded
    }

    private static func needsImplicitMultiply(_ lhs: Token, _ rhs: Token) -> Bool {
        let leftCanEndFactor: Bool
        switch lhs {
        case .number, .variable, .rightParen: leftCanEndFactor = true
        default: leftCanEndFactor = false
        }
        let rightCanStartFactor: Bool
        switch rhs {
        case .number, .variable, .leftParen: rightCanStartFactor = true
        default: rightCanStartFactor = false
        }
        return leftCanEndFactor && rightCanStartFactor
    }

    private struct Parser {
        let tokens: [Token]
        var index = 0
        var isAtEnd: Bool { index == tokens.count }

        mutating func parseExpression() -> LinearValue? {
            guard var value = parseTerm() else { return nil }
            while index < tokens.count {
                switch tokens[index] {
                case .plus:
                    index += 1
                    guard let rhs = parseTerm() else { return nil }
                    value = value + rhs
                case .minus:
                    index += 1
                    guard let rhs = parseTerm() else { return nil }
                    value = value - rhs
                default:
                    return value
                }
            }
            return value
        }

        mutating func parseTerm() -> LinearValue? {
            guard var value = parseFactor() else { return nil }
            while index < tokens.count {
                switch tokens[index] {
                case .multiply:
                    index += 1
                    guard let rhs = parseFactor(),
                          let product = multiply(value, rhs) else { return nil }
                    value = product
                case .divide:
                    index += 1
                    guard let rhs = parseFactor(),
                          rhs.isConstant,
                          abs(rhs.constant) > 1e-12 else { return nil }
                    value = .init(
                        coefficient: value.coefficient / rhs.constant,
                        constant: value.constant / rhs.constant
                    )
                default:
                    return value
                }
            }
            return value
        }

        mutating func parseFactor() -> LinearValue? {
            guard index < tokens.count else { return nil }

            switch tokens[index] {
            case .plus:
                index += 1
                return parseFactor()
            case .minus:
                index += 1
                guard let value = parseFactor() else { return nil }
                return -value
            case .number(let value):
                index += 1
                return .init(coefficient: 0, constant: value)
            case .variable:
                index += 1
                return .init(coefficient: 1, constant: 0)
            case .leftParen:
                index += 1
                guard let value = parseExpression(),
                      index < tokens.count,
                      tokens[index] == .rightParen else { return nil }
                index += 1
                return value
            default:
                return nil
            }
        }

        private func multiply(_ lhs: LinearValue, _ rhs: LinearValue) -> LinearValue? {
            // Linear × linear would create x², which this conservative solver rejects.
            if !lhs.isConstant && !rhs.isConstant { return nil }
            if lhs.isConstant {
                return .init(
                    coefficient: rhs.coefficient * lhs.constant,
                    constant: rhs.constant * lhs.constant
                )
            }
            return .init(
                coefficient: lhs.coefficient * rhs.constant,
                constant: lhs.constant * rhs.constant
            )
        }
    }

    private static func format(_ value: Double) -> String {
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-10 { return String(Int(rounded)) }
        return String(format: "%.6f", value)
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
    }
}
