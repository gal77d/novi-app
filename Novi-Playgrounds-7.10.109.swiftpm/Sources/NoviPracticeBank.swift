import Foundation
import Combine

/// Prepares the available practice sheet. Accepted questions keep stable indices;
/// students can answer any visible question while further passages are processed.
@MainActor
final class NoviPracticeBank: ObservableObject {
    @Published private(set) var questions: [NoviPracticeQuestion] = []
    @Published private(set) var answers: [Int: NoviPracticeAttempt] = [:]
    @Published private(set) var isWorking = false
    @Published private(set) var isExhausted = false
    @Published private(set) var isFinished = false
    @Published private(set) var errorMessage = ""
    @Published private(set) var progress = "Preparing Practice…"
    @Published private(set) var rejectedReasons: [String] = []
    @Published private(set) var sourceNotice = ""
    @Published private(set) var hasStarted = false
    @Published private(set) var readableCharacterCount = 0
    private var passages: [NoviPracticePassage] = []
    private var passageIndex = 0
    private var pending: [NoviPracticeTopic] = []
    private var currentMaterial = ""
    private var currentLabel = ""
    private var worker: Task<Void, Never>?
    private var workerGeneration = 0

    typealias Planner = @MainActor (String) async throws -> [NoviPracticeTopic]
    typealias Generator = @MainActor (NoviPracticeTopic, String, [NoviPracticeQuestion]) async throws -> NoviPracticeQuestion
    private let planner: Planner
    private let generator: Generator

    init(planner: @escaping Planner = { try await NoviStudyEngine.planPracticeTopics(context: $0) },
         generator: @escaping Generator = { try await NoviStudyEngine.generatePracticeQuestion(target: $0, material: $1, previous: $2) }) {
        self.planner = planner
        self.generator = generator
    }

    var attempts: [NoviPracticeAttempt] { questions.indices.compactMap { answers[$0] } }
    var correctCount: Int { attempts.filter { $0.feedback.result == "Correct" }.count }
    var rejectedObjectives: Int { rejectedReasons.count }

    func start(context: String, partialScan: Bool) {
        guard !hasStarted, !isFinished else { return }
        hasStarted = true
        passages = NoviPracticeMaterial.passages(from: context)
        readableCharacterCount = passages.reduce(0) { $0 + $1.text.count }
        if partialScan {
            sourceNotice = "Some handwriting may still be unread. This session uses the available notes and lecture text."
        }
        guard !passages.isEmpty else {
            errorMessage = "No readable note or transcript text was found. A title or image label alone is not enough for Practice."
            return
        }
        prepareQuestions()
    }

    func submit(_ choice: Int, for questionIndex: Int) {
        guard !isFinished, answers[questionIndex] == nil,
              questions.indices.contains(questionIndex) else { return }
        let question = questions[questionIndex]
        guard let result = NoviPracticeMultipleChoice.score(question: question, selectedIndex: choice) else { return }
        answers[questionIndex] = NoviPracticeAttempt(question: question,
            studentAnswer: question.options[choice], feedback: result)
    }

    func finish() {
        isFinished = true
        suspend()
    }

    func cancel() { finish() }

    func suspend() {
        workerGeneration += 1
        worker?.cancel()
        worker = nil
        isWorking = false
    }

    func resume() {
        guard !isFinished, !isWorking else { return }
        errorMessage = ""
        prepareQuestions()
    }

    private func prepareQuestions() {
        guard !isFinished, !isWorking, !isExhausted, errorMessage.isEmpty else { return }
        isWorking = true
        workerGeneration += 1
        let generation = workerGeneration
        worker = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.workerGeneration == generation { self.isWorking = false; self.worker = nil } }
            do {
                while !self.isFinished {
                    try Task.checkCancellation()
                    if self.pending.isEmpty {
                        guard self.passageIndex < self.passages.count else {
                            self.isExhausted = true
                            return
                        }
                        let passage = self.passages[self.passageIndex]
                        self.progress = "Reading \(passage.label.lowercased())…"
                        let preceding = self.passageIndex > 0 && self.passages[self.passageIndex - 1].label == passage.label
                            ? String(self.passages[self.passageIndex - 1].text.suffix(250)) + "\n" : ""
                        let material = preceding + passage.text
                        var topics: [NoviPracticeTopic]
                        do { topics = try await self.withRecovery { try await self.planner(material) } }
                        catch NoviPracticeFailure.invalidPlan {
                            self.rejectedReasons.append(passage.label + ": No supported questions in this passage.")
                            self.passageIndex += 1
                            continue
                        }
                        try Task.checkCancellation()
                        self.currentMaterial = material
                        self.currentLabel = passage.label
                        for i in topics.indices { topics[i].id = "\(self.passageIndex)-\(i)" }
                        self.pending = topics
                        self.passageIndex += 1
                        if topics.isEmpty { continue }
                    }
                    let target = self.pending[0]
                    self.progress = "Preparing questions from \(self.currentLabel.lowercased())…"
                    do {
                        var question = try await self.withRecovery { try await self.generator(target, self.currentMaterial, self.questions) }
                        try Task.checkCancellation()
                        guard !self.isFinished else { return }
                        question.concept = self.currentLabel
                        self.questions.append(question)
                        self.pending.removeFirst()
                    } catch NoviPracticeFailure.unsuitableObjective(let reason) {
                        self.rejectedReasons.append(target.title + ": " + reason)
                        self.pending.removeFirst()
                    }
                    await Task.yield()
                }
            } catch is CancellationError {
                // Finish/dismissal discards all late responses.
            } catch {
                guard !self.isFinished else { return }
                self.errorMessage = "Your answers are saved. More questions could not load. \(error.localizedDescription)"
            }
        }
    }
    private func withRecovery<T>(_ operation: @MainActor () async throws -> T) async throws -> T {
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do { return try await operation() }
            catch {
                try Task.checkCancellation()
                let temporary = (error as? NoviCloudFailure)?.retryable == true ||
                    (error as? URLError).map { [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains($0.code) } == true
                guard temporary, attempt < 2 else { throw error }
                progress = "Reconnecting… your answers are saved"
                try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
            }
        }
        throw URLError(.cannotConnectToHost)
    }

}
