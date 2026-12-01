import Foundation
import Combine

@MainActor
final class NoviExamController: ObservableObject {
    @Published private(set) var documents: [NoviExamDocument] = []
    @Published var activeID: UUID?
    @Published private(set) var busy = false
    @Published private(set) var progress = ""
    @Published private(set) var storageMessage = ""
    @Published private(set) var loaded = false
    private var operation: Task<Void, Never>?
    private var pendingSave: Task<Void, Never>?
    private static var revision = 0
    private var loading = false
    private var generation = UUID()
    var active: NoviExamDocument? { documents.first { $0.id == activeID } }

    func load() async {
        guard !loaded, !loading else { return }
        loading = true
        defer { loading = false; loaded = true }
        do {
            let saved = try await NoviExamFiles.shared.load()
            documents = saved.documents.map { saved in
                var document = saved
                document.activeSince = nil // A saved session never runs while the app is closed.
                return document
            }
            storageMessage = saved.warnings.joined(separator: "\n")
        } catch { storageMessage = "Saved tests could not be opened: \(error.localizedDescription)" }
    }
    func create(defaultNotebook: UUID?) {
        guard !busy else { return }
        var document = NoviExamDocument()
        if let defaultNotebook { document.selectedNotebookIDs = [defaultNotebook] }
        documents.insert(document, at: 0)
        activeID = document.id
        persist(document)
    }
    func open(_ id: UUID) {
        guard !busy else { return }
        activeID = id
        resumeClock()
        if active?.stage == .taking && active?.startedAt == nil {
            mutate(id) { $0.startedAt = Date() }
        }
    }
    func mutate(_ id: UUID, _ change: (inout NoviExamDocument) -> Void) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        change(&documents[index]); documents[index].updatedAt = Date()
        persist(documents[index])
    }
    func configure<Value>(_ keyPath: WritableKeyPath<NoviExamConfiguration, Value>, _ value: Value) {
        guard let document = active, document.stage == .draft, !busy else { return }
        mutate(document.id) { $0.configuration[keyPath: keyPath] = value; $0.paperLinks = nil }
    }
    func toggleNotebook(_ id: UUID) {
        guard let document = active, document.stage == .draft, !busy else { return }
        mutate(document.id) {
            $0.paperLinks = nil
            if $0.selectedNotebookIDs.contains(id) {
                $0.selectedNotebookIDs.removeAll { $0 == id }
                $0.sources.removeAll { $0.notebookID == id }
            } else { $0.selectedNotebookIDs.append(id) }
        }
    }
    func removeSource(_ id: UUID) {
        guard let document = active, document.stage == .draft, !busy else { return }
        mutate(document.id) {
            if let notebook = $0.sources.first(where: { $0.id == id })?.notebookID { $0.selectedNotebookIDs.removeAll { $0 == notebook } }
            $0.sources.removeAll { $0.id == id }; $0.paperLinks = nil
        }
    }
    func paste(title: String, text: String) {
        guard let document = active, document.stage == .draft, !busy else { return }
        let chunks = NoviExamRules.chunks(text)
        guard !chunks.isEmpty else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Pasted material" : title
        let source = NoviExamSource(title: name, passages: chunks.enumerated().map {
            NoviExamPassage(label: "\(name) · excerpt \($0.offset + 1)", text: $0.element)
        })
        mutate(document.id) { $0.sources.append(source); $0.paperLinks = nil }
    }
    func importFiles(_ urls: [URL]) {
        guard let document = active, document.stage == .draft, !busy else { return }
        run(document.id) { id, token in
            for url in urls {
                self.progress = "Reading \(url.lastPathComponent)…"
                do {
                    let source = try await NoviExamFiles.shared.importFile(url)
                    try self.check(token)
                    self.mutate(id) { $0.sources.append(source); $0.paperLinks = nil }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    try self.check(token)
                    self.mutate(id) { $0.notices.append("\(url.lastPathComponent): \(error.localizedDescription)") }
                }
            }
        }
    }
    func readNotebooks(store: NoviStore) {
        guard let document = active, document.stage == .draft, !busy else { return }
        let selected = document.selectedNotebookIDs
        run(document.id) { id, token in
            for notebookID in selected {
                guard let notebook = store.notebook(notebookID) else {
                    self.mutate(id) { $0.notices.append("A selected notebook is unavailable. Remove it from the selection.") }
                    continue
                }
                let source = try await NoviExamNotebookReader.read(notebook, progress: { self.progress = $0 })
                try self.check(token)
                self.mutate(id) {
                    $0.sources.removeAll { $0.notebookID == notebookID }
                    $0.sources.append(source); $0.paperLinks = nil
                }
            }
        }
    }
    func prepare(store: NoviStore) {
        guard let document = active, !busy, [.draft, .preparing].contains(document.stage) else { return }
        guard !document.selectedNotebookIDs.isEmpty || !document.passages.isEmpty else {
            mutate(document.id) { $0.error = "Select a notebook or add material to create your test." }; return
        }
        guard document.configuration.level != .custom || !document.configuration.customLevel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            mutate(document.id) { $0.error = "Describe the custom academic level." }; return
        }
        guard document.configuration.instructions.count <= 1000, document.configuration.rubric.count <= 3000,
              document.configuration.subject.count <= 160, document.configuration.customLevel.count <= 160 else {
            mutate(document.id) { $0.error = "Use up to 1,000 characters for instructions, 3,000 for the rubric and 160 for subject or custom level. Nothing has been truncated." }; return
        }
        // Capture selected notebooks in the same operation as generation. No manual read prerequisite.
        let refreshing = document.stage == .draft
        let selectedBooks = document.selectedNotebookIDs.compactMap { store.notebook($0) }
        let missingIDs = document.selectedNotebookIDs.filter { selected in !selectedBooks.contains { $0.id == selected } }
        mutate(document.id) { $0.stage = .preparing }
        run(document.id) { id, token in
            guard NoviAI.isAvailable else { throw NoviExamFailure.message(NoviAI.availabilityDescription) }
            for missing in missingIDs {
                try self.check(token)
                self.mutate(id) {
                    $0.selectedNotebookIDs.removeAll { $0 == missing }
                    $0.notices.append("An unavailable notebook was skipped. Other included material can still be used.")
                }
            }
            for book in selectedBooks {
                try self.check(token)
                if !refreshing && self.document(id)?.sources.contains(where: { $0.notebookID == book.id }) == true { continue }
                let source = try await NoviExamNotebookReader.read(book, progress: { self.progress = $0 })
                try self.check(token)
                self.mutate(id) {
                    $0.sources.removeAll { $0.notebookID == book.id }
                    $0.sources.append(source); $0.paperLinks = nil
                    if source.passages.isEmpty {
                        $0.notices.append("\(book.name): no readable content found. Other included sources will still be used.")
                    }
                }
            }
            guard let latest = self.document(id) else { return }
            guard !latest.passages.isEmpty else {
                throw NoviExamFailure.message("No readable content was found in the selected material. Return to setup to choose another notebook or add text. A file import is optional.")
            }
            if !latest.configuration.rubric.isEmpty && latest.suppliedCriteria.isEmpty && latest.configuration.format != .multipleChoice {
                self.progress = "Preparing the supplied marking rubric…"
                let criteria = try await NoviExamEngine.suppliedRubric(latest.configuration.rubric)
                try self.check(token)
                self.mutate(id) { $0.suppliedCriteria = criteria }
            }
            var seenPassages = Set<String>()
            var batches: [[NoviExamPassage]] = []
            var batch: [NoviExamPassage] = []
            var length = 0
            for passage in latest.passages {
                guard seenPassages.insert(NoviExamRules.canonical(passage.text)).inserted else {
                    self.mutate(id) { if !$0.plannedPassageIDs.contains(passage.id) { $0.plannedPassageIDs.append(passage.id) } }
                    continue
                }
                guard !(self.document(id)?.plannedPassageIDs.contains(passage.id) ?? false) else { continue }
                if !batch.isEmpty && length + passage.text.count > 5_500 { batches.append(batch); batch = []; length = 0 }
                batch.append(passage); length += passage.text.count
            }
            if !batch.isEmpty { batches.append(batch) }
            for batch in batches {
                try self.check(token)
                self.progress = "Planning coverage across \(batch.count) excerpts…"
                let objectives = try await NoviExamEngine.planBatch(batch, configuration: latest.configuration)
                try self.check(token)
                self.mutate(id) {
                    for objective in objectives where !$0.objectives.contains(where: {
                        NoviExamRules.canonical($0.title) == NoviExamRules.canonical(objective.title) &&
                        NoviExamRules.canonical($0.evidence) == NoviExamRules.canonical(objective.evidence)
                    }) { $0.objectives.append(objective) }
                    $0.plannedPassageIDs.append(contentsOf: batch.map(\.id))
                }
            }
            guard let planned = self.document(id) else { return }
            if planned.paperLinks == nil {
                self.progress = "Finding released exam resources…"
                let links = await NoviExamPaperSearch.search(configuration: planned.configuration, objectives: planned.objectives)
                try self.check(token)
                self.progress = "Checking matching released papers and marking guides…"
                let references = await NoviReleasedPaperLoader.load(links: links)
                try self.check(token)
                self.mutate(id) {
                    $0.paperLinks = links
                    for reference in references where !$0.sources.contains(where: { $0.referenceOriginURL == reference.referenceOriginURL }) {
                        $0.sources.append(reference)
                    }
                    if references.isEmpty {
                        $0.notices.append("No verified downloadable paper/marking-guide pair was found. Questions are being prepared from your selected material.")
                    }
                }
            }
            let pending = planned.objectives.enumerated().filter { !planned.completedObjectiveIDs.contains($0.element.id) }
            for offset in stride(from: 0, to: pending.count, by: 2) {
                try self.check(token)
                guard let current = self.document(id) else { return }
                let first = pending[offset]
                let second = offset + 1 < pending.count ? pending[offset + 1] : nil
                self.progress = "Preparing questions · \(current.questions.count) ready · \(pending.count - offset) objectives remaining…"
                async let one = self.makeQuestion(first.element, index: first.offset, document: current)
                async let two = self.makeOptionalQuestion(second?.element, index: second?.offset ?? 0, document: current)
                let results = await [one, two]
                try self.check(token)
                var interrupted: Error?
                for result in results {
                    guard let result else { continue }
                    switch result.result {
                    case .success(let question):
                        self.mutate(id) {
                            if !$0.questions.contains(where: { NoviExamRules.canonical($0.prompt) == NoviExamRules.canonical(question.prompt) }) { $0.questions.append(question) }
                            $0.completedObjectiveIDs.append(result.id)
                        }
                    case .failure(let error):
                        if case NoviExamFailure.rejected(let reason) = error {
                            self.mutate(id) { $0.notices.append("Not assessed: \(reason)"); $0.completedObjectiveIDs.append(result.id) }
                        } else { interrupted = error }
                    }
                }
                if let interrupted { throw interrupted }
            }
            guard let completed = self.document(id) else { return }
            guard !completed.questions.isEmpty else {
                throw NoviExamFailure.message("No questions passed validation at this level. Review the preparation notes, adjust the level or add material, then return to setup.")
            }
            self.mutate(id) {
                $0.stage = .ready
                if $0.configuration.format == .mixed {
                    let hasMC = $0.questions.contains { $0.kind == .multipleChoice }
                    let hasWritten = $0.questions.contains { $0.kind != .multipleChoice }
                    if !hasMC || !hasWritten { $0.notices.append("Only one question format could be validated from this material. Review before starting or return to setup.") }
                }
            }
        }
    }
    private struct PreparedQuestion {
        let id: UUID
        let result: Result<NoviExamQuestion, Error>
    }
    private func makeQuestion(_ objective: NoviExamObjective, index: Int, document: NoviExamDocument) async -> PreparedQuestion? {
        let written: NoviExamQuestionKind = document.configuration.writing == .extended ? .essay : .shortAnswer
        let kind: NoviExamQuestionKind
        switch document.configuration.format {
        case .multipleChoice: kind = .multipleChoice
        case .written: kind = written
        case .mixed: kind = index.isMultiple(of: 2) ? .multipleChoice : written
        }
        do { return PreparedQuestion(id: objective.id, result: .success(try await NoviExamEngine.question(objective: objective, document: document, kind: kind))) }
        catch { return PreparedQuestion(id: objective.id, result: .failure(error)) }
    }
    private func makeOptionalQuestion(_ objective: NoviExamObjective?, index: Int, document: NoviExamDocument) async -> PreparedQuestion? {
        guard let objective else { return nil }
        return await makeQuestion(objective, index: index, document: document)
    }
    func reviseSetup() {
        guard let document = active, !busy, [.preparing, .ready].contains(document.stage) else { return }
        mutate(document.id) {
            $0.stage = .draft; $0.objectives = []; $0.plannedPassageIDs = []; $0.completedObjectiveIDs = []
            $0.questions = []; $0.suppliedCriteria = []; $0.notices = []; $0.error = ""
        }
    }
    func beginTest() {
        guard let document = active, !busy, document.stage == .ready else { return }
        mutate(document.id) { $0.stage = .taking; $0.currentIndex = 0; $0.startedAt = Date(); $0.submittedAt = nil; $0.accumulatedSeconds = 0; $0.resumeClock() }
    }
    func answer(_ value: NoviExamAnswer, question: UUID) {
        guard let document = active, document.stage == .taking else { return }
        if let remaining = document.remaining(), remaining <= 0 { submit(); return }
        mutate(document.id) { $0.answers[question.uuidString] = value }
    }
    func navigate(_ index: Int) {
        guard let document = active, document.stage == .taking, document.questions.indices.contains(index) else { return }
        mutate(document.id) { $0.currentIndex = index }
    }
    func submit() {
        guard let document = active, !busy, [.taking, .grading, .results].contains(document.stage) else { return }
        mutate(document.id) { $0.pauseClock(); $0.stage = .grading; if $0.submittedAt == nil { $0.submittedAt = Date() } }
        run(document.id) { id, token in
            guard let document = self.document(id) else { return }
            for (index, question) in document.questions.enumerated() {
                try self.check(token)
                if self.document(id)?.grades.contains(where: { $0.id == question.id && $0.issue == nil }) == true { continue }
                let answer = document.answers[question.id.uuidString] ?? NoviExamAnswer()
                var grade: NoviExamGrade
                do {
                    grade = try await NoviExamGrading.grade(question: question, answer: answer, document: document,
                        checkpoint: { marks in
                            guard self.generation == token, !Task.isCancelled else { return }
                            self.mutate(id) {
                                $0.grades.removeAll { $0.id == question.id }
                                $0.grades.append(NoviExamGrade(id: question.id, marks: marks, issue: "Marking is incomplete; resume to finish."))
                            }
                        }, progress: { self.progress = "Question \(index + 1)/\(document.questions.count) · \($0)" })
                } catch is CancellationError { throw CancellationError() }
                catch { grade = NoviExamGrade(id: question.id, marks: self.document(id)?.grades.first(where: { $0.id == question.id })?.marks ?? [], issue: error.localizedDescription) }
                try self.check(token)
                self.mutate(id) { $0.grades.removeAll { $0.id == question.id }; $0.grades.append(grade) }
            }
            self.mutate(id) { $0.stage = .results }
        }
    }
    func deepen(_ questionID: UUID) {
        guard let document = active, !busy, document.stage == .results,
              let question = document.questions.first(where: { $0.id == questionID }),
              let grade = document.grades.first(where: { $0.id == questionID && $0.issue == nil }) else { return }
        run(document.id) { id, token in
            self.progress = "Explaining the missed concept and preparing a similar question…"
            let answer = document.answers[questionID.uuidString] ?? NoviExamAnswer()
            let previous = document.followUps.last(where: { $0.originalQuestionID == questionID })
            let explanation: String
            if let saved = document.deeperExplanations[questionID.uuidString] { explanation = saved }
            else if let previous { explanation = previous.explanation }
            else { explanation = try await NoviExamGrading.deepen(question: question, answer: answer, grade: grade, document: document) }
            try self.check(token)
            self.mutate(id) { $0.deeperExplanations[questionID.uuidString] = explanation }
            guard let objective = document.objectives.first(where: { $0.id == question.objectiveID }) else {
                throw NoviExamFailure.message("The source objective for this question is unavailable.")
            }
            let similar = try await NoviExamEngine.question(objective: objective, document: document, kind: question.kind,
                variation: "Revisit the skill tested by: \(question.prompt). Use a genuinely different example or application, not a synonym rewrite. This is follow-up learning, so the skill may repeat.")
            try self.check(token)
            self.mutate(id) { $0.followUps.append(NoviExamFollowUp(originalQuestionID: questionID, explanation: explanation, question: similar)) }
        }
    }
    func followUpAnswer(_ id: UUID, value: NoviExamAnswer) {
        guard let document = active, !busy else { return }
        mutate(document.id) {
            guard let index = $0.followUps.firstIndex(where: { $0.id == id }), $0.followUps[index].grade == nil else { return }
            $0.followUps[index].answer = value
        }
    }
    func markFollowUp(_ id: UUID) {
        guard let document = active, !busy, let item = document.followUps.first(where: { $0.id == id }) else { return }
        run(document.id) { documentID, token in
            let grade = try await NoviExamGrading.grade(question: item.question, answer: item.answer, document: document, progress: { self.progress = $0 })
            try self.check(token)
            self.mutate(documentID) {
                if let index = $0.followUps.firstIndex(where: { $0.id == id }) { $0.followUps[index].grade = grade }
            }
        }
    }
    func resumeClock() {
        guard let document = active, document.stage == .taking, document.activeSince == nil else { return }
        mutate(document.id) { $0.resumeClock() }
    }
    func pauseClock() {
        guard let document = active, document.activeSince != nil else { return }
        mutate(document.id) { $0.pauseClock() }
    }
    func checkDeadline() {
        if let document = active, document.stage == .taking, document.activeSince != nil,
           Date().timeIntervalSince(document.updatedAt) >= 5 { mutate(document.id) { _ in } }
        guard let document = active, document.stage == .taking,
              let remaining = document.remaining(), remaining <= 0 else { return }
        submit()
    }
    func pause() {
        pauseClock()
        generation = UUID(); operation?.cancel(); operation = nil
        busy = false; progress = ""
    }
    func saveAndExit() async -> Bool {
        pause()
        let saved = await flush()
        if saved { activeID = nil }
        return saved
    }
    func flush() async -> Bool {
        pendingSave?.cancel(); pendingSave = nil
        guard let document = active else { return true }
        Self.revision += 1
        let version = Self.revision
        do { try await NoviExamFiles.shared.save(document, revision: version); storageMessage = ""; return true }
        catch { storageMessage = "Could not save this test: \(error.localizedDescription). Keep this page open and try again."; return false }
    }
    private func document(_ id: UUID) -> NoviExamDocument? { documents.first { $0.id == id } }
    private func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard token == generation else { throw CancellationError() }
    }
    private func run(_ id: UUID, work: @escaping @MainActor (UUID, UUID) async throws -> Void) {
        guard !busy else { return }
        busy = true; generation = UUID(); let token = generation
        mutate(id) { $0.error = "" }
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.generation == token { self.busy = false; self.progress = ""; self.operation = nil } }
            do { try await work(id, token) }
            catch is CancellationError { }
            catch { if self.generation == token { self.mutate(id) { $0.error = error.localizedDescription } } }
            if self.generation == token { _ = await self.flush() }
        }
    }
    private func persist(_ document: NoviExamDocument) {
        pendingSave?.cancel(); Self.revision += 1; let version = Self.revision
        pendingSave = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
                try Task.checkCancellation()
                try await NoviExamFiles.shared.save(document, revision: version)
            } catch is CancellationError { }
            catch { self?.storageMessage = "Could not save this test: \(error.localizedDescription)" }
        }
    }
}
