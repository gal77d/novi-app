import FoundationModels

@Generable
struct NoviPracticeChoiceDraft {
    @Guide(description: "One precise multiple-choice question about the assigned taught concept. Do not reveal the answer in the question.")
    var prompt: String
    @Guide(description: "The single fully correct answer to the question, justified by the source.")
    var correctAnswer: String
    @Guide(description: "A plausible related alternative of the same kind that does not answer the stem, preferably a short term or entity. It may be a familiar subject term not in the source. Never a shorter true version of the correct answer.")
    var distractorOne: String
    @Guide(description: "A second distinct related alternative of the same kind, wrong for this stem. For a cell-part identification question, use another cell-part name. Never a synonym or overlapping true description.")
    var distractorTwo: String
    @Guide(description: "A third distinct, plausible but incorrect answer. Never all/none of the above, a joke, or an obviously unrelated topic.")
    var distractorThree: String
}
