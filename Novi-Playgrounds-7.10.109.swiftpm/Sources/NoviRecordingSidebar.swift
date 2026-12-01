import SwiftUI

/// Presentation only: closing this panel never stops or replaces the recorder.
struct NoviRecordingSidebar: View {
    @ObservedObject var recorder: LectureRecorder
    let question: String?
    let generatingQuestion: Bool
    let generatingSummary: Bool
    let onClose: () -> Void
    let onQuestion: () -> Void
    let onSummary: () -> Void
    let onSaveQuestion: () -> Void
    @State private var tab = 1

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onClose) { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Close transcript; keep recording")
                Spacer()
                Text("Current lecture").font(.headline)
                Spacer()
                Image(systemName: "waveform").foregroundStyle(.secondary)
            }.padding(20)
            Picker("Lecture content", selection: $tab) {
                Text("Summary").tag(0)
                Text("Transcript").tag(1)
            }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if tab == 1 {
                        Text(recorder.latestAITranscript.isEmpty ? "Listening for speech… Your transcript will appear here as you record." : recorder.latestAITranscript)
                            .textSelection(.enabled)
                        Text(recorder.transcriptStatus).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(recorder.pendingConclusion ?? "Generate a summary of the lecture recorded so far.")
                            .textSelection(.enabled)
                        Button(action: onSummary) {
                            Label(generatingSummary ? "Summarising…" : "Update summary", systemImage: "sparkles")
                        }.disabled(generatingSummary || generatingQuestion)
                    }
                    if let question, !question.isEmpty {
                        Divider()
                        Text("Question for lecturer").font(.headline)
                        Text(question).textSelection(.enabled)
                        Button(recorder.pendingLecturerQuestion == question ? "Saved" : "Save question", action: onSaveQuestion)
                            .disabled(recorder.pendingLecturerQuestion == question)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            Divider()
            Button(action: onQuestion) {
                Label(generatingQuestion ? "Thinking…" : "Question for lecturer", systemImage: "questionmark.bubble")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(generatingQuestion || generatingSummary || !recorder.isRecording)
            .padding(16)
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .overlay(alignment: .trailing) { Divider() }
    }
}
