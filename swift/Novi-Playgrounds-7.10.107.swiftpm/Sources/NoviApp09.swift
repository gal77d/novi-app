import SwiftUI
import PhotosUI
import PencilKit
@preconcurrency import UIKit
@preconcurrency import PDFKit
import UniformTypeIdentifiers
import ImageIO
@preconcurrency import AVFoundation
import Speech
import AuthenticationServices
@preconcurrency import Vision

struct LecturesSheet: View {
    @EnvironmentObject var store: NoviStore
    @ObservedObject private var importedProcessing = NoviRecordingImports.shared
    let bookID: UUID
    @StateObject private var player = LecturePlayer()
    @State private var renameID: UUID?
    @State private var renameTitle = ""
    @State private var showRename = false
    @State private var expandedLectureID: UUID? = nil
    @State private var lecturePendingDelete: NoviLecture? = nil
    @State private var retryingLectureIDs: Set<UUID> = []
    @State private var transcriptRetryErrors: [UUID: String] = [:]
    @State private var concludingLectureIDs: Set<UUID> = []
    @State private var conclusionErrors: [UUID: String] = [:]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 14) {
                    if let book = store.notebook(bookID), !book.lectures.isEmpty {
                        ForEach(book.lectures) { lecture in
                            lectureCard(lecture)
                        }
                    } else {
                        ContentUnavailableView(
                            "No lectures yet",
                            systemImage: "waveform",
                            description: Text("Tap Record inside a notebook to create your first lecture.")
                        )
                        .padding(.top, 80)
                    }
                }
                .padding(18)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Lectures")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Rename lecture", isPresented: $showRename) {
                TextField("Lecture name", text: $renameTitle)
                Button("Cancel", role: .cancel) { renameID = nil }
                Button("Save") {
                    if let renameID { store.renameLecture(bookID: bookID, lectureID: renameID, title: renameTitle) }
                    renameID = nil
                }.disabled(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
                player.refresh()
            }
            .onDisappear {
                player.shutdown()
            }
            .confirmationDialog(
                "Delete this lecture?",
                isPresented: Binding(
                    get: { lecturePendingDelete != nil },
                    set: { if !$0 { lecturePendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete Lecture", role: .destructive) {
                    if let lecture = lecturePendingDelete {
                        player.stopIfPlaying(fileName: lecture.fileName)
                        store.deleteLecture(bookID: bookID, lectureID: lecture.id)
                    }
                    lecturePendingDelete = nil
                }
                Button("Cancel", role: .cancel) { lecturePendingDelete = nil }
            } message: {
                Text("This removes the recording from this notebook and from the iPad.")
            }
        }
    }

    private func retryTranscript(for lecture: NoviLecture) {
        guard !retryingLectureIDs.contains(lecture.id) else { return }
        retryingLectureIDs.insert(lecture.id)
        transcriptRetryErrors[lecture.id] = nil

        Task { @MainActor in
            defer { retryingLectureIDs.remove(lecture.id) }
            do {
                let text = try await NoviAI.transcribe(fileName: lecture.fileName)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                guard !text.isEmpty else {
                    throw NSError(
                        domain: "NoviTranscript",
                        code: 130,
                        userInfo: [NSLocalizedDescriptionKey: "Novi could not detect speech in this recording."]
                    )
                }
                store.updateLectureTranscript(
                    bookID: bookID,
                    lectureID: lecture.id,
                    transcript: text
                )
                transcriptRetryErrors[lecture.id] = nil
            } catch {
                transcriptRetryErrors[lecture.id] = error.localizedDescription
            }
        }
    }

    private func generateConclusion(for lecture: NoviLecture) {
        guard !concludingLectureIDs.contains(lecture.id) else { return }
        concludingLectureIDs.insert(lecture.id)
        conclusionErrors[lecture.id] = nil

        Task { @MainActor in
            defer { concludingLectureIDs.remove(lecture.id) }

            do {
                var rawTranscript = lecture.transcript?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                if rawTranscript.isEmpty || lecture.transcriptIsPartial == true {
                    rawTranscript = try await NoviAI.transcribe(fileName: lecture.fileName)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rawTranscript.isEmpty else {
                        throw NSError(
                            domain: "NoviConclusion",
                            code: 170,
                            userInfo: [NSLocalizedDescriptionKey: "Novi could not detect enough speech to create a conclusion."]
                        )
                    }
                    store.updateLectureTranscript(
                        bookID: bookID,
                        lectureID: lecture.id,
                        transcript: rawTranscript
                    )
                }

                let notebookName = store.notebook(bookID)?.name ?? ""
                let subjectContext = notebookName.isEmpty ? "" : "Notebook / subject: \(notebookName)"

                let interpretedText: String
                if let cached = lecture.interpretedTranscript?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !cached.isEmpty,
                   lecture.transcript?.trimmingCharacters(in: .whitespacesAndNewlines) == rawTranscript {
                    interpretedText = cached
                } else {
                    let interpretation = try await NoviTranscriptUnderstandingEngine.interpret(
                        rawTranscript: rawTranscript,
                        subjectContext: subjectContext
                    )
                    interpretedText = interpretation.interpretedText
                    store.updateLectureInterpretation(
                        bookID: bookID,
                        lectureID: lecture.id,
                        interpretedTranscript: interpretation.interpretedText,
                        notes: interpretation.uncertaintyNotes
                    )
                }

                let clean = try await NoviLectureConclusionEngine.generate(
                    interpretedTranscript: interpretedText,
                    subjectContext: subjectContext
                )
                guard !clean.isEmpty else {
                    throw NSError(
                        domain: "NoviConclusion",
                        code: 171,
                        userInfo: [NSLocalizedDescriptionKey: "Novi could not create a conclusion from this lecture."]
                    )
                }

                store.updateLectureConclusion(
                    bookID: bookID,
                    lectureID: lecture.id,
                    conclusion: clean
                )
                conclusionErrors[lecture.id] = nil
            } catch {
                conclusionErrors[lecture.id] = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func lectureCard(_ lecture: NoviLecture) -> some View {
        let active = player.activeFileName == lecture.fileName
        let timelineDuration = active && player.duration > 0 ? player.duration : max(lecture.duration, 0.1)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle().fill(Color.accentColor.opacity(0.12))
                    Image(systemName: "waveform")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 3) {
                    Text(lecture.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                         ? (lecture.sourceTitle ?? "Lecture")
                         : lecture.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.headline)
                    Button("Rename lecture") {
                        renameID = lecture.id
                        renameTitle = lecture.sourceTitle ?? "Lecture"
                        showRename = true
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .padding(.vertical, 6)
                    .accessibilityLabel("Rename lecture")
                    Text("\(lecture.sourceKind ?? "Live lecture") · \(LectureRecorder.format(lecture.duration))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if lecture.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                        Text(lecture.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer()

                Button {
                    expandedLectureID = expandedLectureID == lecture.id ? nil : lecture.id
                } label: {
                    Image(systemName: expandedLectureID == lecture.id ? "chevron.up.circle.fill" : "chevron.down.circle")
                        .font(.title3)
                }
                .buttonStyle(.plain)

                Button(role: .destructive) {
                    lecturePendingDelete = lecture
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
            }

            if !lecture.fileName.isEmpty {
            HStack(spacing: 12) {
                Button {
                    player.skip(fileName: lecture.fileName, seconds: -10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.title3)
                }
                .buttonStyle(.plain)

                Button {
                    player.toggle(fileName: lecture.fileName)
                } label: {
                    Image(systemName: player.isPlaying(fileName: lecture.fileName) ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.accentColor))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    player.skip(fileName: lecture.fileName, seconds: 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.title3)
                }
                .buttonStyle(.plain)

                Text(active ? LectureRecorder.format(player.currentTime) : "0:00")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 42, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { active ? player.currentTime : 0 },
                        set: { player.seek(fileName: lecture.fileName, to: $0) }
                    ),
                    in: 0...timelineDuration
                )

                Text(LectureRecorder.format(timelineDuration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 42, alignment: .leading)
            }

            } else {
                Label(lecture.sourceKind == "Pasted transcript" ? "Saved transcript text" : "Saved source transcript. Open the original link for media.",
                      systemImage: "captions.bubble")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if active, let playbackError = player.playbackError {
                Label(playbackError, systemImage: "speaker.slash.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if expandedLectureID == lecture.id {
                Divider()

                if let rawURL = lecture.sourceURL, let url = URL(string: rawURL) {
                    Link(destination: url) {
                        Label("Open original lesson", systemImage: "arrow.up.right.square")
                    }
                    .font(.subheadline.weight(.semibold))
                }

                if lecture.sourceKind != nil, lecture.sourceKind?.lowercased() != "live lecture",
                   let job = importedProcessing.jobs.first(where: { ($0.lectureID ?? $0.id) == lecture.id }), job.state == .interrupted {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("This recording couldn’t be processed.").font(.callout).foregroundStyle(.secondary)
                        Button("Continue") {
                            do { try importedProcessing.discardFailed(job.id, store: store) }
                            catch { transcriptRetryErrors[lecture.id] = "Novi couldn’t remove this item. Please close and reopen Novi." }
                        }.buttonStyle(.borderedProminent)
                        if let message = transcriptRetryErrors[lecture.id] { Text(message).font(.caption) }
                    }
                }

                if let transcript = lecture.transcript?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines), !transcript.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(lecture.transcriptIsPartial == true ? "Partial transcript" : "Transcript", systemImage: "text.quote")
                            .font(.subheadline.weight(.semibold))
                        Text(transcript)
                            .font(.callout)
                            .textSelection(.enabled)
                        if lecture.transcriptIsPartial == true {
                            if retryingLectureIDs.contains(lecture.id) {
                                ProgressView("Recovering full transcript…")
                            } else {
                                Button("Retry Transcript") { retryTranscript(for: lecture) }
                                    .buttonStyle(.bordered)
                            }
                            if let message = transcriptRetryErrors[lecture.id] {
                                Text(message).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else if lecture.sourceKind != nil && lecture.sourceKind?.lowercased() != "live lecture" {
                    if importedProcessing.jobs.contains(where: { ($0.lectureID ?? $0.id) == lecture.id && ($0.state == .processing || $0.state == .queued) }) {
                        ProgressView("Preparing transcript…")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        if retryingLectureIDs.contains(lecture.id) {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Improving transcript…")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Label("No transcript saved yet", systemImage: "text.badge.xmark")
                                .font(.callout)
                                .foregroundStyle(.secondary)

                            Button {
                                retryTranscript(for: lecture)
                            } label: {
                                Label("Retry Transcript", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                        }

                        if let message = transcriptRetryErrors[lecture.id] {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let notes = lecture.transcriptInterpretationNotes, !notes.isEmpty {
                    DisclosureGroup("Possible transcript uncertainty") {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(notes, id: \.self) { note in
                                Text("• \(note)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption.weight(.semibold))
                }

                if lecture.sourceKind == nil || lecture.sourceKind?.lowercased() == "live lecture" {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Question for Lecturer", systemImage: "questionmark.bubble")
                        .font(.subheadline.weight(.semibold))

                    if let question = lecture.lecturerQuestion?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !question.isEmpty {
                        Text(question)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        Text("No lecturer question was generated during this recording.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Conclusion", systemImage: "checkmark.seal")
                            .font(.subheadline.weight(.semibold))
                        Spacer()

                        if concludingLectureIDs.contains(lecture.id) {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Button {
                                generateConclusion(for: lecture)
                            } label: {
                                Label(
                                    lecture.conclusion?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                                        ? "Regenerate" : "Generate Conclusion",
                                    systemImage: "sparkles"
                                )
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    if let conclusion = lecture.conclusion?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !conclusion.isEmpty {
                        Text(conclusion)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    } else if !concludingLectureIDs.contains(lecture.id) {
                        Text("Generate a short final takeaway from this recording.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let message = conclusionErrors[lecture.id] {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if !lecture.markers.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Label("Lecture moments", systemImage: "bookmark")
                            .font(.subheadline.weight(.semibold))
                        ForEach(lecture.markers, id: \.self) { marker in
                            Text(marker)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}


// MARK: - Study / Teacher / AI

enum NoviVoiceReaction {
    case neutral, happy, encourage

    static func parse(_ raw: String) -> (reaction: NoviVoiceReaction, text: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs: [(String, NoviVoiceReaction)] = [
            ("[REACTION:HAPPY]", .happy),
            ("[REACTION:ENCOURAGE]", .encourage),
            ("[REACTION:NEUTRAL]", .neutral)
        ]
        for (marker, reaction) in pairs where trimmed.uppercased().hasPrefix(marker) {
            return (reaction, String(trimmed.dropFirst(marker.count)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (.neutral, trimmed)
    }
}

enum NoviVoiceMascotState { case idle, ready, listening, thinking, speaking, happy }

// The named asset can fail to resolve depending on how this .swiftpm app bundles
// loose Resources files. Rather than showing nothing (as before), fall back to a
// JPEG of the same artwork embedded directly in source — the same resilience
// pattern NoviMascotView already uses for its poses.
private let noviFullBodyTransparentFallbackJPEG: String = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAYEBAUEBAYFBQUGBgYHCQ4JCQgICRINDQoOFRIWFhUSFBQXGiEcFxgfGRQUHScdHyIjJSUlFhwpLCgkKyEkJST/2wBDAQYGBgkICREJCREkGBQYJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCT/wAARCAKUAnEDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD6pooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAqX+pR2DRK6lmlJCgcdOtMg1m2uJ0gjLeY2cqRgrgZ5rnfG140N5Aqn7sTHHuTj+lZHw+uZru88+aRn/eyIM9gBxTmrRTJi7yaPR6KKKRQUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRSFgvUgUALRUTXAHCgsaiaRyeW/BahzSKUWyyWC9TTfOX1quWLcUKMnnHpUOr2K5C0rq+dpBwcGlrD0ufZrd3b7mIdBIAeg5I4/KtytjMKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigDzvxwSdXuDzhYkA/WqPw7kwIScAm7lH61d8Zv/AMTS65z8oH6CsfwcdtlE+eBePn/vunWdqaIo/wARnroorL3TROTFKQB/C/I/+tU8eoEACeIr/tL8y1mqiZq4tF2imxzRyjKOrD2NOqyQooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiio5J1TgfM3oKTdgsSU15VTqcn0FQM7v1O0egpOB0FZuouhaj3HtK7Dj5RUePUkn1NKOvNHtWbk2WkkFIQKR5EQfM2Pam7pG+6m33bj9KQXHEUwSrnauWPtQIcnMjs59Og/KpMDG0KB9BQGpj2OR4qkB/59//AGdq6OudtOPFb/8AXAj/AMeroq6I/CjJ7sKKKKoQUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAeXeJ3J1LUCc/fYfyFZXhWb/AIlRP925kP8A48DV/XZjc3F7IOMu/H0fFZnhUg6RcKe1xKP5GjFfw0Th/jZ6ueefWgjnNMtn860gl/vRqf0qXiuNI6rjDEudwGG9VOD+lSx3E8fG4SD0bg/nUfFKD2/rTU2hctyyl9H0lBiP+10/PpVgMrcgg/Ss/JHrisoEx+JAiMyI1mWwpwMh609tbcn2d9jpqKorczp2WUfkasR3cUhCklG/utxWqkmZtNE1FFFUIKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKRmCjJOBQAtMklWPqefQVBJcsx2xjA7k0xcA55JPU9zWcqlti1DuSPI8nfaPQdaaAAMAYpaQkKMsQB6msW2y7JC0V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1Vj3Vdp/Supoo5UF2cq3wv8ACTgh9HhkB7OWI/U0+P4aeFIcBNHtwB0HOB+tdPRS5V2DmZjQeD9CtQfI023jz1Kryfxqb/hGtKHS0StOijlXYLsy/wDhGdKJybSPP0pknhLRpc7rKM+9a9FPlQXZy03w18OXGfNsg4PYnNVx8JvCyhlFrOFYYKidwD+ANdjRS5I9h87OOt/hL4VtCDbWU0A67Y7iRQfwBrZs/COiWL74tPiLf3pMuf8Ax7NbFFChFdA5mNSNIwAiKoHYDFOooqiQooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigArM1/WBo9mJFUNLIdqA9M+prTrE8VaNNq1pGbfBlhYsFJxuBHNZVnJQfJuXC3MubYwrLX9ReV5pb1QEGdjKAG9q7DT7tb6ziuF6Oua4G20HU5pFiNnIh7s4wF/Gu+0+zWwsobZTkRrjPqa5ME6rvz7G2IUFblLFFFFegcwUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFABRRRQAUUUUAFFFFAH/9k="

struct NoviVoiceMascotStage: View {
    let state: NoviVoiceMascotState
    let status: String

    @State private var breathe = false
    @State private var listen = false
    @State private var think = false
    @State private var speak = false
    @State private var celebrate = false

    private var mascotUIImage: UIImage? {
        if let named = UIImage(named: "noviFullBodyTransparent") {
            return named
        }
        guard let data = Data(base64Encoded: noviFullBodyTransparentFallbackJPEG) else { return nil }
        return UIImage(data: data)
    }

    private var imageScale: CGFloat {
        switch state {
        case .happy: return celebrate ? 1.055 : 1.00
        case .thinking: return think ? 1.018 : 0.995
        case .speaking: return speak ? 1.020 : 1.000
        case .listening: return listen ? 1.012 : 1.000
        default: return breathe ? 1.010 : 0.998
        }
    }

    private var verticalOffset: CGFloat {
        switch state {
        case .happy: return celebrate ? -14 : 0
        case .thinking: return think ? -4 : 3
        case .speaking: return speak ? -3 : 2
        default: return breathe ? -4 : 3
        }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                NoviVoiceLivingHalo(state: state)
                    .frame(
                        width: min(proxy.size.width * 0.94, 690),
                        height: min(proxy.size.width * 0.94, 690)
                    )
                    .allowsHitTesting(false)

                // The mascot is a genuinely transparent cut-out. There is no image
                // rectangle, mask, card, or cropped container behind Novi.
                if state == .thinking {
                    Circle()
                        .stroke(Color.accentColor.opacity(think ? 0.13 : 0.035), lineWidth: 2)
                        .frame(width: min(proxy.size.width * 0.66, 500))
                        .scaleEffect(think ? 1.05 : 0.91)
                        .blur(radius: 0.2)
                } else if state == .speaking {
                    Circle()
                        .stroke(Color.accentColor.opacity(speak ? 0.12 : 0.03), lineWidth: 2)
                        .frame(width: min(proxy.size.width * 0.64, 480))
                        .scaleEffect(speak ? 1.04 : 0.94)
                }

                Group {
                    if let mascotUIImage {
                        Image(uiImage: mascotUIImage)
                            .resizable()
                            .interpolation(.high)
                            .antialiased(true)
                            .scaledToFit()
                    } else {
                        // Extremely unlikely (both the asset and the embedded
                        // fallback would have to fail), but never leave a
                        // silent blank screen during a live voice call.
                        Image(systemName: "person.crop.circle")
                            .resizable()
                            .scaledToFit()
                            .foregroundStyle(Color.accentColor.opacity(0.4))
                    }
                }
                    .frame(
                        width: min(proxy.size.width * 0.88, 650),
                        height: min(proxy.size.height * 0.90, 720)
                    )
                    .scaleEffect(imageScale)
                    .rotationEffect(.degrees(state == .listening ? (listen ? 1.6 : -0.9) : 0))
                    .offset(y: verticalOffset)
                    .shadow(color: Color.black.opacity(0.08), radius: 24, y: 18)

                if state == .thinking {
                    Image(systemName: "sparkles")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .offset(x: min(proxy.size.width * 0.28, 185), y: -min(proxy.size.height * 0.26, 170))
                        .scaleEffect(think ? 1.15 : 0.78)
                        .opacity(think ? 1 : 0.45)
                }

                if state == .happy {
                    NoviCelebration(active: celebrate)
                        .padding(.horizontal, 20)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { startMotion(for: state) }
        .onChange(of: state) { _, newState in startMotion(for: newState) }
    }

    private func startMotion(for newState: NoviVoiceMascotState) {
        breathe = false; listen = false; think = false; speak = false; celebrate = false
        withAnimation(.easeInOut(duration: 1.9).repeatForever(autoreverses: true)) { breathe = true }
        switch newState {
        case .listening:
            withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) { listen = true }
        case .thinking:
            withAnimation(.easeInOut(duration: 0.62).repeatForever(autoreverses: true)) { think = true }
        case .speaking:
            withAnimation(.easeInOut(duration: 0.28).repeatForever(autoreverses: true)) { speak = true }
        case .happy:
            withAnimation(.spring(response: 0.38, dampingFraction: 0.58)) { celebrate = true }
        default:
            break
        }
    }
}

/// A continuous, state-aware voice presence built entirely with SwiftUI so it
/// remains reliable inside Swift Playgrounds. It gives Novi the living visual
/// rhythm of a modern voice assistant without replacing the mascot with a copy
/// of another product's orb.
private struct NoviVoiceLivingHalo: View {
    let state: NoviVoiceMascotState

    private var color: Color {
        switch state {
        case .listening: return .cyan
        case .thinking: return .indigo
        case .speaking: return .blue
        case .happy: return .yellow
        case .ready: return .mint
        case .idle: return .accentColor
        }
    }

    private var speed: Double {
        switch state {
        case .speaking: return 5.2
        case .thinking: return 3.1
        case .listening: return 2.2
        case .happy: return 4.0
        default: return 0.8
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let base = min(size.width, size.height) * 0.36

                for ring in 0..<4 {
                    let phase = time * speed + Double(ring) * 1.35
                    let pulse = CGFloat((sin(phase) + 1) / 2)
                    let radius = base + CGFloat(ring) * 15 + pulse * (state == .speaking ? 18 : 10)
                    let rect = CGRect(
                        x: center.x - radius,
                        y: center.y - radius,
                        width: radius * 2,
                        height: radius * 2
                    )
                    context.stroke(
                        Path(ellipseIn: rect),
                        with: .color(color.opacity(0.15 - Double(ring) * 0.022)),
                        lineWidth: ring == 0 ? 3 : 1.5
                    )
                }

                for dot in 0..<10 {
                    let angle = time * (speed * 0.18) + Double(dot) * (.pi * 2 / 10)
                    let wobble = CGFloat(sin(time * speed + Double(dot))) * 9
                    let radius = base + 39 + wobble
                    let point = CGPoint(
                        x: center.x + CGFloat(cos(angle)) * radius,
                        y: center.y + CGFloat(sin(angle)) * radius
                    )
                    let dotSize: CGFloat = dot.isMultiple(of: 3) ? 6 : 3.5
                    let rect = CGRect(x: point.x - dotSize / 2, y: point.y - dotSize / 2, width: dotSize, height: dotSize)
                    context.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.24)))
                }
            }
            .drawingGroup()
        }
        .background {
            Circle()
                .fill(color.opacity(state == .idle ? 0.025 : 0.055))
                .blur(radius: 34)
                .padding(46)
        }
        .animation(.easeInOut(duration: 0.45), value: state)
        .accessibilityHidden(true)
    }
}

private struct ThinkingOrbit: View {
    let active: Bool
    var body: some View {
        ZStack {
            Circle().stroke(Color.accentColor.opacity(active ? 0.16 : 0.06), lineWidth: 2).scaleEffect(active ? 1.02 : 0.94)
            Image(systemName: "sparkles")
                .font(.title2)
                .foregroundStyle(Color.accentColor.opacity(0.75))
                .offset(x: active ? 118 : 104, y: active ? -108 : -96)
        }
    }
}

private struct NoviSpeakingAura: View {
    let active: Bool
    var body: some View {
        ZStack {
            Circle().stroke(Color.accentColor.opacity(active ? 0.14 : 0.04), lineWidth: 2).scaleEffect(active ? 1.0 : 0.92)
            Circle().stroke(Color.accentColor.opacity(active ? 0.07 : 0.02), lineWidth: 1).scaleEffect(active ? 1.12 : 1.02)
        }
    }
}

private struct NoviCelebration: View {
    let active: Bool
    var body: some View {
        GeometryReader { proxy in
            ForEach(0..<8, id: \.self) { index in
                let angle = Double(index) * .pi / 4
                Image(systemName: index.isMultiple(of: 2) ? "sparkles" : "star.fill")
                    .font(.system(size: index.isMultiple(of: 2) ? 24 : 17, weight: .semibold))
                    .foregroundStyle(index.isMultiple(of: 2) ? Color.yellow : Color.accentColor)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                    .offset(
                        x: active ? cos(angle) * min(proxy.size.width * 0.34, 190) : 0,
                        y: active ? sin(angle) * min(proxy.size.height * 0.30, 160) : 0
                    )
                    .scaleEffect(active ? 1 : 0.2)
                    .opacity(active ? 1 : 0)
            }
        }
    }
}

private struct VoiceControlButton: View {
    let icon: String
    let title: String
    let destructive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(destructive ? Color.white : Color.primary)
                    .frame(width: 58, height: 58)
                    .background(destructive ? Color.red : Color.primary.opacity(0.08), in: Circle())
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }
}


// MARK: - Novi mascot (exact artwork supplied by the user)

enum NoviMascotPose: Equatable {
    case teacherIdle
    case teacherThinking
    case studyFocused
}

struct NoviMascotView: View {
    let pose: NoviMascotPose
    var width: CGFloat = 180
    var height: CGFloat = 132
    var showsCard: Bool = true
    @State private var floating = false

    private var encodedImage: String {
        switch pose {
        case .teacherIdle: return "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"
        case .teacherThinking: return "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"
        case .studyFocused: return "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"
        }
    }

    private var uiImage: UIImage? {
        if pose == .teacherIdle,
           let image = UIImage(named: "teacherIdleFeathered") {
            return image
        }
        guard let data = Data(base64Encoded: encodedImage) else { return nil }
        return UIImage(data: data)
    }

    @ViewBuilder
    private var mascotImage: some View {
        if let uiImage {
            Image(uiImage: uiImage)
                .resizable()
                .aspectRatio(contentMode: showsCard ? .fill : .fit)
                .frame(width: showsCard ? width - 14 : width, height: showsCard ? height - 14 : height, alignment: .center)
                .clipped(antialiased: true)
                .clipShape(RoundedRectangle(cornerRadius: showsCard ? 20 : 0, style: .continuous))
                .scaleEffect(floating ? 1.015 : 0.985)
                .offset(y: floating ? -3 : 3)
                .animation(
                    .easeInOut(duration: pose == .teacherThinking ? 0.85 : 2.1)
                        .repeatForever(autoreverses: true),
                    value: floating
                )
        }
    }

    var body: some View {
        Group {
            if showsCard {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.97, green: 0.99, blue: 0.98),
                                    Color(red: 0.95, green: 0.98, blue: 1.00)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    mascotImage
                }
                .frame(width: width, height: height)
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.primary.opacity(0.05), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.04), radius: 12, y: 5)
            } else {
                mascotImage
                    .frame(width: width, height: height)
                    .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)
            }
        }
        .onAppear { floating = true }
        .accessibilityLabel("Novi study companion")
    }
}

struct NoviCompanionHero: View {
    let pose: NoviMascotPose
    let title: String
    let subtitle: String
    var mascotWidth: CGFloat = 210
    var mascotHeight: CGFloat = 154

    @State private var intro = false
    @State private var float = false
    @State private var orbit = false
    @State private var sparkle = false

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    NoviLogo(size: 32)
                        .scaleEffect(intro ? 1 : 0.78)
                        .rotationEffect(.degrees(intro ? 0 : -7))
                    Text("NOVI")
                        .font(.system(size: 25, weight: .black, design: .rounded))
                        .tracking(2.2)
                }
                .opacity(intro ? 1 : 0)
                .offset(y: intro ? 0 : 8)
                .animation(.spring(response: 0.62, dampingFraction: 0.78).delay(0.05), value: intro)

                Text(title)
                    .font(.system(size: 38, weight: .black, design: .rounded))
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(intro ? 1 : 0)
                    .offset(y: intro ? 0 : 12)
                    .animation(.spring(response: 0.62, dampingFraction: 0.8).delay(0.14), value: intro)

                Text(subtitle)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(intro ? 1 : 0)
                    .offset(y: intro ? 0 : 10)
                    .animation(.easeOut(duration: 0.55).delay(0.23), value: intro)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ZStack {
                // Free-form pastel swooshes keep the mascot integrated without putting it inside a bubble.
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.clear, Color.blue.opacity(0.11), Color.clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: mascotWidth * 1.08, height: 28)
                    .rotationEffect(.degrees(-17))
                    .offset(x: 2, y: -20)
                    .blur(radius: 5)
                    .scaleEffect(intro ? 1 : 0.65)
                    .opacity(intro ? 1 : 0)
                    .animation(.spring(response: 0.72, dampingFraction: 0.74).delay(0.08), value: intro)

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.clear, Color(red: 0.72, green: 0.88, blue: 0.78).opacity(0.13), Color.clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: mascotWidth * 0.90, height: 22)
                    .rotationEffect(.degrees(16))
                    .offset(x: -14, y: 48)
                    .blur(radius: 5)
                    .scaleEffect(intro ? 1 : 0.55)
                    .opacity(intro ? 1 : 0)
                    .animation(.spring(response: 0.78, dampingFraction: 0.76).delay(0.18), value: intro)

                NoviMascotView(
                    pose: pose,
                    width: mascotWidth,
                    height: mascotHeight,
                    showsCard: false
                )
                .scaleEffect(intro ? (float ? 1.018 : 0.995) : 0.72)
                .rotationEffect(.degrees(intro ? (float ? 1.1 : -1.1) : 7))
                .offset(
                    x: intro ? 0 : 70,
                    y: intro ? (float ? -4 : 3) : 26
                )
                .opacity(intro ? 1 : 0)
                .animation(.spring(response: 0.72, dampingFraction: 0.72).delay(0.12), value: intro)
                .animation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true), value: float)

                // Small moving accents make the launch feel alive without enclosing the mascot.
                Capsule()
                    .stroke(Color.blue.opacity(0.16), lineWidth: 1.4)
                    .frame(width: mascotWidth * 0.48, height: 12)
                    .rotationEffect(.degrees(orbit ? 14 : -12))
                    .offset(x: 56, y: 48)
                    .opacity(intro ? 0.8 : 0)
                    .animation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true), value: orbit)

                Image(systemName: "sparkle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.blue.opacity(0.34))
                    .offset(x: 80, y: -49)
                    .scaleEffect(sparkle ? 1.2 : 0.72)
                    .opacity(intro ? (sparkle ? 1 : 0.38) : 0)
                    .animation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true), value: sparkle)

                Circle()
                    .fill(Color(red: 0.78, green: 0.68, blue: 0.40).opacity(0.68))
                    .frame(width: 6, height: 6)
                    .offset(x: -83, y: -34)
                    .opacity(intro ? 1 : 0)
            }
            .frame(width: mascotWidth + 30, height: mascotHeight + 30)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .onAppear {
            guard !intro else { return }
            intro = true

            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 720_000_000)
                float = true
                orbit = true
                sparkle = true
            }
        }
    }
}

struct NoviCompanionHeader: View {
    let pose: NoviMascotPose
    let title: String
    let subtitle: String
    var mascotWidth: CGFloat = 170
    var mascotHeight: CGFloat = 118

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            ZStack {
                Circle()
                    .fill(Color.blue.opacity(0.08))
                    .frame(width: mascotWidth * 0.82, height: mascotWidth * 0.82)
                    .offset(x: -5, y: 4)
                NoviMascotView(
                    pose: pose,
                    width: mascotWidth,
                    height: mascotHeight,
                    showsCard: false
                )
            }
            .frame(width: mascotWidth + 6, height: mascotHeight + 6)

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    NoviLogo(size: 22)
                    Text("NOVI")
                        .font(.caption.weight(.black))
                        .tracking(1.6)
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }
}

struct StudySheet: View {
    @EnvironmentObject var store: NoviStore
    let bookID: UUID

    @State private var selectedDeck: NoviFlashcardDeck?
    @State private var showPractice = false
    @State private var showTests = false
    @State private var isLoading = false
    @State private var status = ""
    @State private var errorMessage = ""
    @State private var showAIConnection = false
    @State private var showDeckNameSheet = false
    @State private var pendingFlashcards: [NoviFlashcard] = []
    @State private var deckNameDraft = ""
    @State private var renameDeckID: UUID?
    @Environment(\.dismiss) private var dismiss

    private var decks: [NoviFlashcardDeck] { store.flashcardDecks(for: bookID) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    NoviCompanionHeader(
                        pose: .studyFocused,
                        title: "Study with Novi",
                        subtitle: "Flashcards for recall and adaptive Practice for real understanding.",
                        mascotWidth: 172,
                        mascotHeight: 120
                    )
                    .accessibilityLabel("Novi mascot in Study")

                    if !NoviAI.isAvailable {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Apple Intelligence is not ready").font(.subheadline.weight(.semibold))
                                Text("Apple Intelligence needs to be enabled on this iPad. No API key is required.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Check status") { showAIConnection = true }
                                .buttonStyle(.borderedProminent)
                        }
                        .padding(12)
                        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    }

                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                        spacing: 12
                    ) {
                        studyModeCard(
                            title: "Flashcards",
                            subtitle: "Active recall. Tap a card to reveal the answer.",
                            icon: "rectangle.on.rectangle.angled",
                            action: generateFlashcards
                        )
                        studyModeCard(
                            title: "Practice",
                            subtitle: "One question at a time with feedback before you continue.",
                            icon: "pencil.and.outline",
                            action: { showPractice = true }
                        )
                    }

                    studyModeCard(
                        title: "Test",
                        subtitle: "Full-page tests from multiple notebooks, with detailed marking.",
                        icon: "doc.text.magnifyingglass",
                        action: { showTests = true }
                    )

                    if isLoading {
                        HStack(spacing: 9) {
                            ProgressView()
                            Text(status.isEmpty ? "Preparing your material…" : status)
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }

                    if !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    }

                    if !decks.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Saved Flashcards").font(.title3.bold())
                            ForEach(decks) { deck in
                                HStack {
                                    Button {
                                        selectedDeck = deck
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(deck.title).font(.headline).foregroundStyle(.primary)
                                            Text("\(deck.cards.count) cards · \(deck.createdAt.formatted(date: .abbreviated, time: .omitted))")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)

                                    Menu {
                                        Button("Rename", systemImage: "pencil") {
                                            renameDeckID = deck.id
                                            deckNameDraft = deck.title
                                            pendingFlashcards = []
                                            showDeckNameSheet = true
                                        }
                                        Button("Delete", systemImage: "trash", role: .destructive) {
                                            store.deleteFlashcardDeck(deck.id)
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(14)
                                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Study")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showAIConnection) { AppleAIStatusSheet() }
            .sheet(isPresented: $showDeckNameSheet) {
                FlashcardNameSheet(
                    initialName: deckNameDraft,
                    title: renameDeckID == nil ? "Name Flashcards" : "Rename Flashcards"
                ) { name in
                    var generatedDeck: NoviFlashcardDeck?
                    if let renameDeckID {
                        store.renameFlashcardDeck(renameDeckID, to: name)
                    } else if !pendingFlashcards.isEmpty {
                        let deck = NoviFlashcardDeck(
                            bookID: bookID,
                            title: name,
                            cards: pendingFlashcards
                        )
                        store.saveFlashcardDeck(deck)
                        generatedDeck = deck
                    }
                    pendingFlashcards = []
                    renameDeckID = nil
                    deckNameDraft = ""
                    showDeckNameSheet = false

                    if let generatedDeck {
                        DispatchQueue.main.async {
                            selectedDeck = generatedDeck
                        }
                    }
                }
            }
            .sheet(item: $selectedDeck) { deck in
                NoviFlashcardDeckView(deck: deck)
            }
            .fullScreenCover(isPresented: $showTests) {
                NoviTestsHome(defaultNotebookID: bookID).environmentObject(store)
            }
            .sheet(isPresented: $showPractice) {
                NoviPracticeSessionView(bookID: bookID)
                    .environmentObject(store)
            }
        }
    }

    private func studyModeCard(
        title: String,
        subtitle: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.blue)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }

    private func prepareContext() async throws -> String {
        status = "Scanning your study material…"
        let scan = await NoviNotebookContextScanner.scan(
            store: store,
            bookID: bookID,
            maximumDuration: 10,
            progress: { newStatus in status = newStatus }
        )
        guard scan.hasMeaningfulContent else {
            throw NSError(
                domain: "NoviStudy",
                code: 200,
                userInfo: [NSLocalizedDescriptionKey: NoviNotebookContextScanner.emptyMessage]
            )
        }
        return scan.context
    }

    private func generateFlashcards() {
        guard NoviAI.isAvailable else { showAIConnection = true; return }
        guard !isLoading else { return }
        isLoading = true
        errorMessage = ""
        status = "Preparing your material…"

        Task { @MainActor in
            defer { isLoading = false; status = "" }
            do {
                let scan = await NoviNotebookContextScanner.scan(
                    store: store, bookID: bookID, maximumDuration: 30,
                    progress: { status = $0 })
                guard scan.hasMeaningfulContent else {
                    throw NoviRecordingIssue(NoviNotebookContextScanner.emptyMessage)
                }
                let rawContext = scan.context
                status = "Preparing flashcards…"
                let cards = try await NoviFlashcardBuilder.generate(context: rawContext) { status = $0 }
                guard !cards.isEmpty else {
                    throw NSError(domain: "NoviStudy", code: 201, userInfo: [NSLocalizedDescriptionKey: "Novi couldn't build a reliable flashcard deck from this material."])
                }
                pendingFlashcards = cards
                renameDeckID = nil
                let isSampled = NoviPracticeMaterial.passages(from: rawContext, limit: 3_200).count > 8
                deckNameDraft = (store.notebook(bookID)?.name ?? "Notebook") +
                    (isSampled ? " Flashcards (selected sections)" : " Flashcards")
                showDeckNameSheet = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct TalkWithNoviSheet: View {
    @EnvironmentObject var store: NoviStore
    let bookID: UUID

    @State private var messages: [NoviChatMessage] = []
    @State private var draft = ""
    @State private var preparedContext = ""
    @State private var isThinking = false
    @State private var status = ""
    @State private var showAIConnection = false
    @State private var voiceSetupInProgress = false
    @State private var isMuted = false
    @State private var showVoicePicker = false
    @State private var showTranscript = false
    @State private var responseTask: Task<Void, Never>?
    @StateObject private var voice = NoviStudyVoiceController()
    @StateObject private var voiceBrain = NoviLiveVoiceBrain()
    @Environment(\.dismiss) private var dismiss

    private var notebookName: String {
        store.notebook(bookID)?.name ?? "this notebook"
    }

    @State private var lastReaction: NoviVoiceReaction = .neutral

    private var mascotState: NoviVoiceMascotState {
        if isThinking { return .thinking }
        if voice.isSpeaking { return lastReaction == .happy ? .happy : .speaking }
        if voice.isListening { return .listening }
        if voice.callActive { return .ready }
        return .idle
    }

    private var voiceStatusText: String {
        if isThinking { return "Thinking…" }
        if voice.isSpeaking { return lastReaction == .happy ? "You got it!" : "Novi is talking…" }
        if voice.isListening { return "I'm listening…" }
        return voice.callActive ? "Ready for you" : "Tap Start talking"
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Button {
                        voice.endCall()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 48, height: 48)
                            .background(Color.primary.opacity(0.065), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        showTranscript = true
                    } label: {
                        Image(systemName: "text.bubble.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 48, height: 48)
                            .background(Color.primary.opacity(0.065), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(messages.isEmpty)
                    .opacity(messages.isEmpty ? 0.4 : 1)
                    .accessibilityLabel("Conversation transcript")
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)

                Spacer(minLength: 4)

                NoviVoiceMascotStage(state: mascotState, status: voiceStatusText)
                    .frame(maxWidth: 700, maxHeight: .infinity)
                    .padding(.horizontal, 24)

                VStack(spacing: 5) {
                    Text(voiceStatusText)
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)

                    Text(notebookName)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if voice.isListening && !voice.liveText.isEmpty {
                        Text(voice.liveText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 32)
                            .padding(.top, 8)
                            .transition(.opacity)
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, 22)

                HStack(spacing: 42) {
                    VoiceControlButton(
                        icon: voice.isSpeaking ? "stop.fill" : (isMuted ? "mic.slash.fill" : "mic.fill"),
                        title: voice.isSpeaking ? "Interrupt" : (isMuted ? "Unmute" : "Mute"),
                        destructive: false
                    ) {
                        if voice.isSpeaking {
                            voice.interruptSpeech()
                            return
                        }
                        isMuted.toggle()
                        if isMuted {
                            voice.pauseListeningForResponse()
                        } else if voice.callActive && !voice.isSpeaking && !isThinking {
                            voice.resumeCallListening(contextualStrings: speechContext(from: preparedContext))
                        }
                    }

                    VoiceControlButton(
                        icon: voice.callActive ? "phone.down.fill" : "waveform",
                        title: voice.callActive ? "End" : "Talk",
                        destructive: voice.callActive
                    ) {
                        isMuted = false
                        toggleVoiceCall()
                    }

                    VoiceControlButton(
                        icon: "waveform.badge.mic",
                        title: "Voice",
                        destructive: false
                    ) {
                        showVoicePicker = true
                    }
                }
                .padding(.bottom, 30)
            }
        }
        .sheet(isPresented: $showAIConnection) { AppleAIStatusSheet() }
        .sheet(isPresented: $showTranscript) {
            NavigationStack {
                Group {
                    if messages.isEmpty {
                        ContentUnavailableView(
                            "No conversation yet",
                            systemImage: "text.bubble",
                            description: Text("Your Study with Novi transcript will appear here.")
                        )
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ForEach(messages) { message in
                                    VStack(alignment: message.role == "user" ? .trailing : .leading, spacing: 5) {
                                        StudyChatBubble(message: message)
                                        if message.role == "assistant" {
                                            Button {
                                                voice.speak(message.content) { }
                                            } label: {
                                                Label("Replay", systemImage: "speaker.wave.2.fill")
                                                    .font(.caption.weight(.semibold))
                                            }
                                            .buttonStyle(.borderless)
                                            .padding(.leading, 8)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: message.role == "user" ? .trailing : .leading)
                                }
                            }
                            .padding()
                        }
                    }
                }
                .navigationTitle("Conversation")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showTranscript = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Novi voice", isPresented: $showVoicePicker, titleVisibility: .visible) {
            ForEach(voice.availableVoices) { option in
                Button(option.name) { voice.selectedVoiceIdentifier = option.id }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Choose a temporary on-device voice. The live voice provider stays modular so it can be replaced without changing this screen.")
        }
        .onAppear {
            voice.onUtteranceReady = { text in send(text) }
            if voice.selectedVoiceIdentifier.isEmpty, let best = voice.availableVoices.first {
                voice.selectedVoiceIdentifier = best.id
            }
        }
        .onDisappear {
            responseTask?.cancel()
            responseTask = nil
            voice.endCall()
        }
    }

    private var welcomeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "book.closed.fill")
                    .foregroundStyle(.blue)
                Text("I only use this notebook")
                    .font(.headline)
            }

            Text("Ask Novi to explain something, walk you through a confusing section, quiz you, or talk it through by voice. If the answer is not supported by this notebook, Novi will say so instead of filling it in from somewhere else.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                quickPrompt("Explain the main ideas")
                quickPrompt("Quiz me")
                quickPrompt("What should I review?")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func quickPrompt(_ text: String) -> some View {
        Button(text) { send(text) }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isThinking || voice.callActive)
    }

    private var voiceCallCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(voice.isListening ? Color.red.opacity(0.14) : Color.accentColor.opacity(0.12))
                    .frame(width: 48, height: 48)
                Image(systemName: voice.isSpeaking ? "waveform" : voice.isListening ? "mic.fill" : "phone.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(voice.isListening ? .red : Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(voice.isSpeaking ? "Novi is speaking" : voice.isListening ? "Listening…" : isThinking ? "Novi is thinking…" : "Voice call")
                    .font(.subheadline.weight(.semibold))

                Text(voice.liveText.isEmpty ? voice.status : voice.liveText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            Button(role: .destructive) {
                voice.endCall()
            } label: {
                Image(systemName: "phone.down.fill")
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if voice.isListening && !voice.callActive {
                HStack(spacing: 8) {
                    Circle().fill(.red).frame(width: 7, height: 7)
                    Text(voice.liveText.isEmpty ? "Listening… tap the microphone when you're done." : voice.liveText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 4)
            }

            HStack(alignment: .bottom, spacing: 9) {
                TextField("Ask about this notebook…", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .disabled(voice.callActive)
                    .onSubmit { send() }

                Button {
                    toggleOneShotVoice()
                } label: {
                    Image(systemName: voice.isListening && !voice.callActive ? "stop.fill" : "mic.fill")
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.bordered)
                .tint(voice.isListening && !voice.callActive ? .red : .accentColor)
                .disabled(voice.callActive || voiceSetupInProgress || isThinking)
                .accessibilityLabel(voice.isListening ? "Stop voice question" : "Ask by voice")

                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.headline.weight(.bold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isThinking || voice.callActive)
                .accessibilityLabel("Send")
            }
        }
    }

    private func send(_ provided: String? = nil) {
        guard NoviAI.isAvailable else {
            showAIConnection = true
            return
        }

        let clean = (provided ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !isThinking else { return }

        draft = ""
        messages.append(NoviChatMessage(role: "user", content: clean))
        isThinking = true
        voice.markThinking()
        status = preparedContext.isEmpty ? "Reading your notebook…" : "Novi is thinking…"

        // Voice capture must be stopped while Novi answers and speaks.
        if voice.isListening {
            voice.pauseListeningForResponse()
        }

        responseTask?.cancel()
        responseTask = Task { @MainActor in
            do {
                let context = try await ensureContext()
                guard !Task.isCancelled else { return }
                status = "Novi is thinking…"

                // Keep one prewarmed Foundation Models session for the whole call.
                // This preserves conversational memory and avoids rebuilding/re-reading
                // the notebook on every single turn.
                voiceBrain.prepare(notebook: context)
                let answer = try await voiceBrain.reply(to: clean)
                guard !Task.isCancelled else { return }

                let parsed = NoviVoiceReaction.parse(answer)
                lastReaction = parsed.reaction
                let finalAnswer = parsed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "I couldn't find enough in this notebook to answer that."
                    : parsed.text

                messages.append(NoviChatMessage(role: "assistant", content: finalAnswer))
                status = ""
                isThinking = false

                if voice.callActive {
                    voice.speak(finalAnswer) {
                        guard voice.callActive else { return }
                        voice.resumeCallListening(contextualStrings: speechContext(from: preparedContext))
                    }
                }
            } catch {
                guard !Task.isCancelled else {
                    isThinking = false
                    status = ""
                    return
                }
                let errorText = "Novi couldn't answer from this notebook: \(error.localizedDescription)"
                messages.append(NoviChatMessage(role: "assistant", content: errorText))
                status = ""
                isThinking = false

                if voice.callActive {
                    voice.speak(errorText) {
                        guard voice.callActive else { return }
                        voice.resumeCallListening(contextualStrings: speechContext(from: preparedContext))
                    }
                }
            }
        }
    }

    private func ensureContext() async throws -> String {
        if !preparedContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return preparedContext
        }

        let scan = await NoviNotebookContextScanner.scan(
            store: store,
            bookID: bookID,
            maximumDuration: 10,
            progress: { newStatus in status = newStatus }
        )
        guard scan.hasMeaningfulContent else {
            throw NSError(
                domain: "NoviContext",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: NoviNotebookContextScanner.emptyMessage]
            )
        }
        preparedContext = scan.context
        return scan.context
    }

    private func toggleVoiceCall() {
        if voice.callActive {
            responseTask?.cancel()
            responseTask = nil
            isThinking = false
            status = ""
            voice.endCall()
            return
        }
        guard NoviAI.isAvailable else {
            showAIConnection = true
            return
        }
        guard !voiceSetupInProgress else { return }
        voiceSetupInProgress = true
        status = preparedContext.isEmpty ? "Preparing this notebook for voice study…" : "Starting voice call…"

        Task { @MainActor in
            do {
                let context = try await ensureContext()
                voiceBrain.prepare(notebook: context)
                voice.startCall(contextualStrings: speechContext(from: context))
            } catch {
                messages.append(NoviChatMessage(role: "assistant", content: "Novi couldn't start voice study: \(error.localizedDescription)"))
            }
            status = ""
            voiceSetupInProgress = false
        }
    }

    private func toggleOneShotVoice() {
        if voice.isListening {
            voice.finishOneShotAndDeliver()
            return
        }
        guard NoviAI.isAvailable else {
            showAIConnection = true
            return
        }
        guard !voiceSetupInProgress else { return }
        voiceSetupInProgress = true

        Task { @MainActor in
            do {
                let context = try await ensureContext()
                voice.startOneShot(contextualStrings: speechContext(from: context))
            } catch {
                messages.append(NoviChatMessage(role: "assistant", content: "Novi couldn't start the microphone: \(error.localizedDescription)"))
            }
            voiceSetupInProgress = false
        }
    }

    private func speechContext(from text: String) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []

        for raw in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }) {
            let word = String(raw).trimmingCharacters(in: .punctuationCharacters)
            guard word.count >= 4 else { continue }
            let key = word.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            terms.append(word)
            if terms.count >= 60 { break }
        }
        return terms
    }
}
