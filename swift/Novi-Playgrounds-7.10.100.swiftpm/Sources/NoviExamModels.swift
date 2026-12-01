import Foundation

enum NoviExamLevel: String, Codable, CaseIterable, Identifiable {
    case primary = "Primary school", middle = "Middle school", high = "High school"
    case gcse = "GCSE / IGCSE", aLevel = "A levels", ap = "AP", ib = "IB"
    case undergraduate = "University — undergraduate", postgraduate = "University — postgraduate", custom = "Custom level"
    var id: String { rawValue }
    var guidance: String {
        switch self {
        case .primary: return "Concrete familiar ideas, simple vocabulary, short direct reasoning."
        case .middle: return "Foundational concepts, simple comparisons and one-step applications."
        case .high: return "Accurate terminology, explanations and supported multi-step reasoning."
        case .gcse: return "GCSE-style command words, precise knowledge, application and evidence-based explanation."
        case .aLevel: return "A-level depth: sustained analysis, linked reasoning, evaluation and accurate evidence."
        case .ap: return "AP subject-appropriate stimulus/application questions and reasoned free responses; not an official AP exam."
        case .ib: return "IB subject-appropriate analysis, evaluation, evidence and command terms; not an official IB exam."
        case .undergraduate: return "Undergraduate conceptual depth, justified methods and critical argument."
        case .postgraduate: return "Postgraduate synthesis, limitations, critical evaluation and rigorous argument."
        case .custom: return "Use the student's specified academic level."
        }
    }
}
enum NoviExamFormat: String, Codable, CaseIterable, Identifiable {
    case multipleChoice = "Multiple choice", written = "Written answers", mixed = "Mixed"
    var id: String { rawValue }
}
enum NoviExamWriting: String, Codable, CaseIterable, Identifiable {
    case short = "Short answers", extended = "Extended responses / essays"
    var id: String { rawValue }
}
struct NoviExamConfiguration: Codable, Equatable {
    var durationMinutes: Int? = nil
    var title = "New Test"
    var level: NoviExamLevel = .high
    var customLevel = ""
    var subject = ""
    var format: NoviExamFormat = .mixed
    var writing: NoviExamWriting = .short
    var instructions = ""
    var rubric = ""
    var prompt: String {
        "LEVEL: \(level.rawValue) \(customLevel)\nSTANDARD: \(level.guidance)\nSUBJECT / COURSE: \(subject)\nTEACHER INSTRUCTIONS: \(instructions)"
    }
}
struct NoviExamPassage: Codable, Identifiable, Equatable {
    var id = UUID()
    var label: String
    var text: String
}
struct NoviExamSource: Codable, Identifiable, Equatable {
    var referenceOriginURL: String? = nil
    var automaticallyDiscovered: Bool? = nil
    var referenceRole: String? = nil
    var reuseAllowed: Bool? = nil
    var markingGuideID: UUID? = nil
    var id = UUID()
    var title: String
    var notebookID: UUID? = nil
    var attachmentName: String? = nil
    var passages: [NoviExamPassage]
    var notices: [String] = []
}
struct NoviExamCriterion: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var requirement: String
    var maximum: Int
}
struct NoviExamObjective: Codable, Identifiable, Equatable {
    var id = UUID()
    var passageID: UUID
    var title: String
    var evidence: String
}
enum NoviExamQuestionKind: String, Codable {
    case multipleChoice, shortAnswer, essay
}
struct NoviExamQuestion: Codable, Identifiable, Equatable {
    var id = UUID()
    var objectiveID: UUID
    var kind: NoviExamQuestionKind
    var topic: String
    var prompt: String
    var options: [String] = []
    var correctIndex: Int? = nil
    var answerGuide: String
    var explanation: String
    var criteria: [NoviExamCriterion]
    var passageIDs: [UUID]
    var referenceAttribution: String? = nil
    var maximum: Int { criteria.reduce(0) { $0 + $1.maximum } }
}
struct NoviExamAnswer: Codable, Equatable {
    var text = ""
    var selectedIndex: Int? = nil
    var isEmpty: Bool { selectedIndex == nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
struct NoviExamCriterionMark: Codable, Identifiable, Equatable {
    var id: String
    var earned: Int
    var reason: String
    var improvement: String
}
struct NoviExamGrade: Codable, Identifiable, Equatable {
    var id: UUID // question ID
    var marks: [NoviExamCriterionMark] = []
    var issue: String? = nil // Not graded / needs review, never a zero mark.
    var note = ""
    var earned: Int { marks.reduce(0) { $0 + $1.earned } }
}
struct NoviExamFollowUp: Codable, Identifiable, Equatable {
    var id = UUID()
    var originalQuestionID: UUID
    var explanation: String
    var question: NoviExamQuestion
    var answer = NoviExamAnswer()
    var grade: NoviExamGrade? = nil
}
enum NoviExamStage: String, Codable {
    case draft, preparing, ready, taking, grading, results
}
struct NoviExamDocument: Codable, Identifiable, Equatable {
    var paperLinks: [NoviExamPaperLink]? = nil
    var schemaVersion = 1
    var id = UUID()
    var createdAt = Date()
    var updatedAt = Date()
    var configuration = NoviExamConfiguration()
    var selectedNotebookIDs: [UUID] = []
    var sources: [NoviExamSource] = []
    var stage: NoviExamStage = .draft
    var objectives: [NoviExamObjective] = []
    var plannedPassageIDs: [UUID] = []
    var completedObjectiveIDs: [UUID] = []
    var suppliedCriteria: [NoviExamCriterion] = []
    var questions: [NoviExamQuestion] = []
    var answers: [String: NoviExamAnswer] = [:]
    var grades: [NoviExamGrade] = []
    var followUps: [NoviExamFollowUp] = []
    var deeperExplanations: [String: String] = [:]
    var notices: [String] = []
    var currentIndex = 0
    var startedAt: Date? = nil
    var submittedAt: Date? = nil
    var accumulatedSeconds: TimeInterval? = nil
    var activeSince: Date? = nil
    func elapsed(at now: Date = Date()) -> TimeInterval {
        let saved = accumulatedSeconds ?? 0
        return saved + (activeSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }
    mutating func resumeClock(at now: Date = Date()) {
        guard stage == .taking, activeSince == nil else { return }
        if accumulatedSeconds == nil { accumulatedSeconds = 0 }
        activeSince = now
    }
    mutating func pauseClock(at now: Date = Date()) {
        accumulatedSeconds = elapsed(at: now)
        activeSince = nil
    }
    func remaining(at now: Date = Date()) -> TimeInterval? {
        configuration.durationMinutes.map { max(0, Double($0 * 60) - elapsed(at: now)) }
    }
    var error = ""
    var total: Int { questions.reduce(0) { $0 + $1.maximum } }
    var earned: Int { grades.filter { $0.issue == nil }.reduce(0) { $0 + $1.earned } }
    var ungradedCount: Int {
        questions.filter { q in !grades.contains(where: { $0.id == q.id && $0.issue == nil }) }.count
    }
    var answeredCount: Int { questions.filter { !(answers[$0.id.uuidString] ?? NoviExamAnswer()).isEmpty }.count }
    var passages: [NoviExamPassage] { sources.filter { $0.referenceRole == nil }.flatMap(\.passages) }
    func sourceText(for question: NoviExamQuestion) -> String {
        passages.filter { question.passageIDs.contains($0.id) }.map { "[\($0.label)]\n\($0.text)" }.joined(separator: "\n\n")
    }
}

enum NoviExamFailure: LocalizedError {
    case message(String), rejected(String)
    var errorDescription: String? {
        switch self { case .message(let text), .rejected(let text): return text }
    }
}

/// Pure rules: scoring never uses an LLM for choice matching or arithmetic.
enum NoviExamRules {
    static func canonical(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
    static func quote(_ quote: String, occursIn text: String) -> Bool {
        let value = canonical(quote).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.count >= 8 && canonical(text).contains(value)
    }
    static func validate(_ question: NoviExamQuestion) -> Bool {
        guard !question.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !question.answerGuide.isEmpty, !question.explanation.isEmpty,
              !question.criteria.isEmpty, question.criteria.count <= 8,
              Set(question.criteria.map(\.id)).count == question.criteria.count,
              question.criteria.allSatisfy({ !$0.requirement.isEmpty && (1...100).contains($0.maximum) }),
              !question.passageIDs.isEmpty else { return false }
        if question.kind == .multipleChoice {
            guard let key = question.correctIndex, question.options.indices.contains(key),
                  question.options.count == 4 else { return false }
            return Set(question.options.map(canonical)).count == 4 && question.options.allSatisfy { !$0.isEmpty }
        }
        return question.options.isEmpty && question.correctIndex == nil
    }
    static func validate(_ grade: NoviExamGrade, for question: NoviExamQuestion) -> Bool {
        guard grade.id == question.id, grade.issue == nil,
              grade.marks.count == question.criteria.count,
              Set(grade.marks.map(\.id)) == Set(question.criteria.map(\.id)) else { return false }
        return question.criteria.allSatisfy { criterion in
            guard let mark = grade.marks.first(where: { $0.id == criterion.id }) else { return false }
            return (0...criterion.maximum).contains(mark.earned) && !mark.reason.isEmpty &&
                (mark.earned == criterion.maximum || !mark.improvement.isEmpty)
        }
    }
    static func immediateGrade(question: NoviExamQuestion, answer: NoviExamAnswer) -> NoviExamGrade? {
        guard validate(question) else { return nil }
        if answer.isEmpty {
            return NoviExamGrade(id: question.id, marks: question.criteria.map {
                NoviExamCriterionMark(id: $0.id, earned: 0, reason: "Unanswered.", improvement: "Answer this question to demonstrate the required skill.")
            }, note: "Unanswered")
        }
        guard question.kind == .multipleChoice, let key = question.correctIndex,
              let selected = answer.selectedIndex, question.options.indices.contains(selected) else { return nil }
        let correct = selected == key
        return NoviExamGrade(id: question.id, marks: question.criteria.map {
            NoviExamCriterionMark(id: $0.id, earned: correct ? $0.maximum : 0,
                reason: correct ? "The selected option matches the answer key." : "The selected option does not answer the question correctly.",
                improvement: correct ? "" : question.explanation)
        })
    }
    static func chunks(_ text: String, limit: Int = 1600) -> [String] {
        guard limit > 0 else { return [] }
        var rest = text[...]
        var output: [String] = []
        while !rest.isEmpty {
            var cut = rest.index(rest.startIndex, offsetBy: limit, limitedBy: rest.endIndex) ?? rest.endIndex
            if cut != rest.endIndex,
               let split = rest[..<cut].lastIndex(where: { $0 == "\n" || $0 == "." || $0 == "?" || $0 == "!" }),
               rest.distance(from: rest.startIndex, to: split) > limit / 2 { cut = rest.index(after: split) }
            else if cut != rest.endIndex, let split = rest[..<cut].lastIndex(where: { $0.isWhitespace }) { cut = rest.index(after: split) }
            let chunk = String(rest[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty { output.append(chunk) }
            rest = rest[cut...]
        }
        return output
    }
}
