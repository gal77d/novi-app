import SwiftUI

struct NoviExamTakingView: View {
    @ObservedObject var model: NoviExamController
    let document: NoviExamDocument
    @State private var confirmFinish = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(document.answeredCount) of \(document.questions.count) answered").font(.subheadline)
                Spacer()
                NoviExamTimer(document: document)
                Button("Submit Test") { confirmFinish = true }.buttonStyle(.borderedProminent)
            }.padding().background(Color(uiColor: .secondarySystemBackground))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 32) {
                    ForEach(Array(document.questions.enumerated()), id: \.element.id) { entry in
                        let question = entry.element
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Question \(entry.offset + 1) · \(question.maximum) marks").font(.headline)
                            Text(question.prompt).font(.body).fixedSize(horizontal: false, vertical: true)
                            if question.kind == .essay {
                                DisclosureGroup("Reference material for this response") {
                                    Text(document.sourceText(for: question)).textSelection(.enabled).padding(.top, 8)
                                }
                            }
                            NoviExamAnswerEditor(question: question, answer: Binding(
                                get: { model.active?.answers[question.id.uuidString] ?? NoviExamAnswer() },
                                set: { model.answer($0, question: question.id) }))
                        }.id(question.id)
                        Divider()
                    }
                    Button("Submit Test") { confirmFinish = true }.buttonStyle(.borderedProminent)
                }.frame(maxWidth: 980, alignment: .leading).padding(28).frame(maxWidth: .infinity)
            }
        }
        .onAppear { model.resumeClock(); model.checkDeadline() }
        .onDisappear { model.pauseClock() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in model.checkDeadline() }
        .confirmationDialog("Submit your test?", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("Submit for Marking") { model.submit() }
            Button("Keep Working", role: .cancel) { }
        } message: {
            Text("\(document.questions.count - document.answeredCount) unanswered questions will receive zero. Use Save & Exit to continue later. The timer pauses while you are away and stops on submission.")
        }
    }
}

struct NoviExamTimer: View {
    let document: NoviExamDocument
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let countdown = document.stage == .taking ? document.remaining(at: context.date) : nil
            let seconds = Int(ceil(countdown ?? document.elapsed(at: context.date)))
            Label(String(format: "%02d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60), systemImage: "timer")
                .font(.subheadline.monospacedDigit()).accessibilityLabel(countdown == nil ? "Elapsed time" : "Time remaining")
        }
    }
}

struct NoviExamAnswerEditor: View {
    let question: NoviExamQuestion
    @Binding var answer: NoviExamAnswer
    var locked = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if question.kind == .multipleChoice {
                ForEach(Array(question.options.enumerated()), id: \.offset) { option in
                    Button {
                        answer.selectedIndex = option.offset
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: answer.selectedIndex == option.offset ? "largecircle.fill.circle" : "circle")
                            Text("\(["A", "B", "C", "D"][option.offset]). \(option.element)")
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).foregroundStyle(.primary).disabled(locked)
                }
            } else if locked {
                Text(answer.text.isEmpty ? "Unanswered" : answer.text).textSelection(.enabled)
            } else {
                Text("Your answer").font(.headline)
                TextEditor(text: Binding(get: { answer.text }, set: { answer.text = $0 }))
                    .frame(minHeight: question.kind == .essay ? 360 : 180)
                    .padding(8).overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.35)))
                    .accessibilityLabel("Written answer")
                Text("\(answer.text.split(whereSeparator: { $0.isWhitespace }).count) words · \(answer.text.count)/20,000 characters")
                    .font(.caption).foregroundStyle(.secondary)
                if answer.text.count > 20_000 {
                    Text("This exceeds the current on-device marking limit. Shorten it before submitting; it will not be silently truncated.")
                        .font(.callout).foregroundStyle(.red)
                }
            }
        }
    }
}

struct NoviExamResultsView: View {
    @ObservedObject var model: NoviExamController
    let document: NoviExamDocument
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                Text("Test results").font(.largeTitle.bold())
                if document.startedAt != nil { NoviExamTimer(document: document) }
                summary
                topicSummary
                ForEach(Array(document.questions.enumerated()), id: \.element.id) { entry in
                    let question = entry.element
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Question \(entry.offset + 1) · \(question.maximum) marks").font(.headline)
                        Text(question.prompt).font(.title3.weight(.semibold))
                        answerText(question)
                        if let grade = document.grades.first(where: { $0.id == question.id }) {
                            NoviExamGradeBreakdown(question: question, grade: grade)
                            if grade.issue == nil && grade.earned < question.maximum {
                                NavigationLink("Dig Deeper", value: NoviExamRoute.deeper(question.id)).buttonStyle(.bordered)
                            }
                        } else { Text("Not graded").foregroundStyle(.secondary) }
                        DisclosureGroup(question.kind == .essay ? "Example response / answer guide" : "Answer and explanation") {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(question.answerGuide)
                                Text(question.explanation)
                                if question.kind == .essay {
                                    Text("This is one possible response. Other defensible interpretations and methods may earn full marks.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.top, 8).textSelection(.enabled)
                        }
                        DisclosureGroup("Source references") {
                            Text(document.sourceText(for: question)).padding(.top, 8).textSelection(.enabled)
                            if let reference = question.referenceAttribution {
                                Text("Paper and marking guide consulted: " + reference).font(.caption).textSelection(.enabled)
                            }
                        }
                    }.padding(20).background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                }
            }.frame(maxWidth: 980, alignment: .leading).padding(28).frame(maxWidth: .infinity)
        }
    }
    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            if document.ungradedCount == 0 {
                Text("\(document.earned) / \(document.total) marks").font(.title.bold())
                Text("\(document.total > 0 ? Int((Double(document.earned) / Double(document.total) * 100).rounded()) : 0)%").font(.title2)
            } else {
                Text("Score incomplete — \(document.ungradedCount) questions not graded").font(.title2.bold())
                Text("\(document.earned) marks awarded so far. An overall percentage will appear when every question is graded.")
                Button("Retry Ungraded Answers") { model.submit() }.buttonStyle(.bordered).disabled(model.busy)
            }
            Text("\(document.answeredCount) answered · \(document.questions.count - document.answeredCount) unanswered")
            Text("Written marking is AI-assisted. Review the criterion-level evidence and deductions, especially for essays.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var topicSummary: some View {
        DisclosureGroup("Strengths and areas to revisit") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(document.questions) { question in
                    if let grade = document.grades.first(where: { $0.id == question.id }), grade.issue == nil {
                        Text("\(grade.earned == question.maximum ? "Strength" : "Review"): \(question.topic) — \(grade.earned)/\(question.maximum)")
                            .font(.callout)
                    }
                }
            }.padding(.top, 8)
        }
    }
    private func answerText(_ question: NoviExamQuestion) -> some View {
        let answer = document.answers[question.id.uuidString] ?? NoviExamAnswer()
        let text: String
        if question.kind == .multipleChoice, let index = answer.selectedIndex, question.options.indices.contains(index) { text = question.options[index] }
        else { text = answer.text.isEmpty ? "Unanswered" : answer.text }
        return VStack(alignment: .leading, spacing: 5) {
            Text("Your answer").font(.subheadline.bold())
            Text(text).textSelection(.enabled)
        }
    }
}

struct NoviExamGradeBreakdown: View {
    let question: NoviExamQuestion
    let grade: NoviExamGrade
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let issue = grade.issue {
                Text("Not graded — needs review").font(.headline)
                Text(issue).foregroundStyle(.secondary)
            } else {
                Text("\(grade.earned)/\(question.maximum) marks").font(.headline)
                ForEach(question.criteria) { criterion in
                    if let mark = grade.marks.first(where: { $0.id == criterion.id }) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(criterion.title): \(mark.earned)/\(criterion.maximum)").font(.subheadline.bold())
                            Text(mark.reason)
                            if mark.earned < criterion.maximum {
                                Text("\(criterion.maximum - mark.earned) marks deducted: \(mark.improvement)")
                            }
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !grade.note.isEmpty { Text(grade.note).font(.caption).foregroundStyle(.secondary) }
            }
        }.textSelection(.enabled)
    }
}

struct NoviExamDeepView: View {
    @ObservedObject var model: NoviExamController
    let questionID: UUID
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Dig Deeper").font(.largeTitle.bold()).id("deepTop")
                    Text("Understand the missed skill, then try a related question. Follow-up results do not change your test score.")
                        .foregroundStyle(.secondary)
                    if model.busy { ProgressView(model.progress) }
                    if let document = model.active {
                        if !document.error.isEmpty { Text(document.error).foregroundStyle(.red) }
                        if let item = document.followUps.last(where: { $0.originalQuestionID == questionID }) {
                            content(item, document: document)
                        } else {
                            if let explanation = document.deeperExplanations[questionID.uuidString] {
                                Text(explanation).textSelection(.enabled)
                            }
                            if !model.busy {
                            Button("Prepare Explanation and Question") { model.deepen(questionID) }.buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }.frame(maxWidth: 980, alignment: .leading).padding(28).frame(maxWidth: .infinity)
            }
            .onChange(of: model.active?.followUps.last?.id) { _, _ in proxy.scrollTo("deepTop", anchor: .top) }
        }
        .navigationTitle("Dig Deeper")
        .task {
            if model.active?.followUps.contains(where: { $0.originalQuestionID == questionID }) == false { model.deepen(questionID) }
        }
    }
    @ViewBuilder
    private func content(_ item: NoviExamFollowUp, document: NoviExamDocument) -> some View {
        Text(item.explanation).textSelection(.enabled)
        DisclosureGroup("Source material") { Text(document.sourceText(for: item.question)).textSelection(.enabled) }
        Divider()
        Text("Try a similar question").font(.title2.bold())
        Text(item.question.prompt).font(.title3)
        NoviExamAnswerEditor(question: item.question, answer: Binding(get: { item.answer }, set: { model.followUpAnswer(item.id, value: $0) }), locked: item.grade != nil || model.busy)
        if let grade = item.grade {
            NoviExamGradeBreakdown(question: item.question, grade: grade)
            Text("Answer guide: \(item.question.answerGuide)")
            Text(item.question.explanation)
        } else {
            Button("Check Answer") { model.markFollowUp(item.id) }.buttonStyle(.borderedProminent)
                .disabled(model.busy || item.answer.isEmpty)
        }
        Button("Generate Another Similar Question") { model.deepen(questionID) }.buttonStyle(.bordered)
            .disabled(model.busy)
        Text("No fixed question limit. Each question is generated and checked when requested.")
            .font(.caption).foregroundStyle(.secondary)
    }
}
