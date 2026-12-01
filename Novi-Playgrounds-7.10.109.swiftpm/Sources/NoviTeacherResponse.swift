import FoundationModels

@Generable
struct NoviTeacherResponse {
    @Guide(description: "The academic question intended in context, resolving follow-ups and clear typing errors using the previous user question and notes. This is not displayed.")
    var resolvedQuestion: String
    @Guide(description: "Answer that question directly for the student. Choose short paragraphs, bullet points or ordered steps to suit the question. Separate paragraphs with a blank line; put each list item on its own line. Keep related items grouped and do not turn every answer into a list. Use plain text, no Markdown headings, bold markers, code fences or raw LaTeX. Preserve meaningful mathematical and scientific symbols. Give the explanation or calculation, not a plan. If genuinely ambiguous, ask one brief clarification. No invented conversation or unsupported lecture claims.")
    var answer: String
}

@Generable
struct NoviTeacherRepairResponse {
    @Guide(description: "Teach just ONE smaller idea in plain language. Define any necessary new term. Change the explanation that failed; do not merely repeat it or announce a plan. Two short sentences at most.")
    var smallIdea: String
    @Guide(description: "One concrete worked example using this idea, with the connection explained. Use a different example from the previous reply. An analogy must be explicitly labelled and its important limitation stated.")
    var example: String
    @Guide(description: "ONE short, specific question checking this small idea. Prefer a simple choice. Do not ask only 'do you understand?' and do not give the answer to this check yet.")
    var checkQuestion: String
}
