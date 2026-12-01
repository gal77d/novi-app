import FoundationModels

@Generable
struct NoviPracticeObjectiveDraft {
    @Guide(description: "A short distinct learning objective to test, including the concept and relationship. Not a question and not just a broad topic label.")
    var objective: String
    @Guide(description: "One or two contiguous sentences copied verbatim from the supplied source supporting this objective.")
    var evidence: String
}

@Generable
struct NoviPracticeOutline {
    @Guide(description: "The distinct testable facts and relationships actually taught in this passage. Include all taught concepts. No fixed count, duplicates, padding, metadata or unsupported facts. Empty only if no taught facts are present.")
    var objectives: [NoviPracticeObjectiveDraft]
}
