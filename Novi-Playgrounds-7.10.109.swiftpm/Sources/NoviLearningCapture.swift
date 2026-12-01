import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
@preconcurrency import AVFoundation

/// Presented only by the existing Record action. Opening this view never starts capture.
struct NoviRecordingMethodSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: NoviStore
    @ObservedObject private var processing = NoviRecordingImports.shared
    let notebookID: UUID
    let onLiveLecture: () -> Void
    @State private var method: Method?
    @State private var link = ""
    @State private var choosingFile = false
    @State private var staged: NoviRecordingImports.Staged?
    @State private var preparing = false
    @State private var message: String?
    @State private var selectedVideo: PhotosPickerItem?
    @State private var importTitle = ""
    @State private var pastingTranscript = false
    @State private var pastedTranscript = ""
    @State private var transcriptTitle = ""
    @State private var failedPreparation = false
    enum Method { case link, file }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let method {
                        workflow(method)
                    } else {
                        Text("What would you like to record?").font(.title2.bold())
                        Text("Choose how Novi captures your learning.").foregroundStyle(.secondary)
                        choice("Live Lecture", "mic.fill", "Record your professor, class, or discussion using your microphone.") {
                            onLiveLecture()
                        }
                        choice("Record from Link", "link", "Paste a video or lecture link for Novi to analyze.") { method = .link }
                        choice("Import Recording", "doc.richtext", "Turn an existing recording into intelligent notes.") { method = .file }
                    }
                    if let completed = processing.jobs.last(where: { $0.notebookID == notebookID }), completed.state == .completed,
                       !processing.jobs.contains(where: { $0.notebookID == notebookID && ($0.state == .queued || $0.state == .processing) }) {
                        VStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 42)).foregroundStyle(.green)
                            Text("Finished").font(.title.bold())
                            Text(completed.title).font(.headline)
                            Text(completed.captionName == nil
                                 ? "Your recording is saved in Lectures."
                                 : "Your lecture transcript is saved in Lectures.")
                                .multilineTextAlignment(.center)
                            Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity).padding(22)
                        .background(Color.green.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityElement(children: .contain)
                    }
                    if preparing { ProgressView("Preparing recording…") }
                    if failedPreparation {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("This recording couldn’t be imported.").font(.callout)
                            Button("Continue") { failedPreparation = false; selectedVideo = nil; message = nil }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
                    let jobs = processing.jobs.filter { $0.notebookID == notebookID && $0.state != .completed }
                    if !jobs.isEmpty {
                        Divider()
                        Text("Processing recordings").font(.headline)
                        ForEach(jobs) { job in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(job.title).font(.subheadline.bold())
                                if job.state == .interrupted {
                                    Text("This recording couldn’t be processed.").font(.callout).foregroundStyle(.secondary)
                                    Button("Continue") {
                                        do { try processing.discardFailed(job.id, store: store); message = nil }
                                        catch { message = "Novi couldn’t remove this item. Please close and reopen Novi." }
                                    }.buttonStyle(.borderedProminent)
                                } else {
                                    Text(job.detail).font(.caption).foregroundStyle(.secondary)
                                    ProgressView()
                                }
                            }
                        }
                    }
                }.padding(24)
            }
            .navigationTitle("Record")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                if method != nil {
                    ToolbarItem(placement: .primaryAction) { Button("Back") { method = nil; message = nil } }
                }
            }
        }
        .presentationDetents([.large])
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.audio, .movie], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else {
                if case .failure(let error) = result { message = error.localizedDescription }
                return
            }
            preparing = true
            message = nil
            Task { @MainActor in
                defer { preparing = false }
                do { staged = try await processing.stage(url); importTitle = staged?.title ?? "" }
                catch { failedPreparation = true; message = nil }
            }
        }
        .onChange(of: selectedVideo) { _, item in
            guard let item else { return }
            preparing = true; message = nil
            Task { @MainActor in
                defer { preparing = false }
                do {
                    guard let video = try await item.loadTransferable(type: NoviPickedRecording.self) else {
                        throw NSError(domain: "NoviImport", code: 1, userInfo: [NSLocalizedDescriptionKey: "The video could not be loaded. Download it in Photos, then try again."])
                    }
                    defer { try? FileManager.default.removeItem(at: video.url) }
                    staged = try await processing.stage(video.url)
                    importTitle = "Imported video"
                } catch { failedPreparation = true; message = nil; selectedVideo = nil }
            }
        }
    }

    private func choice(_ title: String, _ icon: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.title2).foregroundStyle(.blue).frame(width: 34)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .padding(17).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.12)))
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func workflow(_ method: Method) -> some View {
        switch method {
        case .link:
            Text("Paste your lecture link").font(.title2.bold())
            Text("Turn a video or lecture into organized notes.").foregroundStyle(.secondary)
            TextField("Paste a YouTube or lecture URL...", text: $link)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .padding(14).background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            Button("Analyze Lecture") {
                do {
                    try processing.enqueueLink(link, notebookID: notebookID, store: store)
                    message = "Novi is preparing your lecture. You can close this sheet; its progress is saved."
                } catch { message = error.localizedDescription }
            }.buttonStyle(.borderedProminent).disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Text("Novi transcribes accessible audio even without subtitles. YouTube uses the connected transcript service when configured. Unavailable videos can use pasted transcript text; other sites must expose playable media or captions.")
                .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("Have a transcript? Paste it here", isExpanded: $pastingTranscript) {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Lecture title", text: $transcriptTitle).textFieldStyle(.roundedBorder)
                    Text("Paste the actual lecture transcript. Novi preserves the text; it does not invent missing speech.").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $pastedTranscript).frame(minHeight: 180)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2)))
                    Button("Save Transcript to Lectures") {
                        do {
                            try processing.enqueueTranscript(pastedTranscript, title: transcriptTitle, sourceLink: link, notebookID: notebookID, store: store)
                            pastedTranscript = ""; pastingTranscript = false; message = nil
                        } catch { message = error.localizedDescription }
                    }.buttonStyle(.borderedProminent)
                        .disabled(pastedTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(.top, 10)
            }
        case .file:
            Text("Import a Recording").font(.title2.bold())
            Text("Already have a lecture recording? Let Novi turn it into notes.").foregroundStyle(.secondary)
            Button("Choose File", systemImage: "folder") { choosingFile = true }
                .buttonStyle(.borderedProminent).disabled(preparing || staged != nil)
            PhotosPicker(selection: $selectedVideo, matching: .videos) {
                Label("Choose Video from Photos", systemImage: "photo.on.rectangle")
            }.buttonStyle(.bordered).disabled(preparing || staged != nil)
            Text("No subtitles needed. Novi transcribes the audio and saves progress as it goes.")
                .font(.footnote).foregroundStyle(.secondary)
            if let staged {
                TextField("Recording title", text: $importTitle)
                    .textFieldStyle(.roundedBorder)
                Text(staged.title).font(.caption).foregroundStyle(.secondary)
                Text("Duration: \(LectureRecorder.format(staged.duration))").foregroundStyle(.secondary)
                Button("Import & Process") {
                    do {
                        let title = importTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let named = NoviRecordingImports.Staged(title: title.isEmpty ? staged.title : title, fileName: staged.fileName, duration: staged.duration)
                        try processing.enqueue(named, notebookID: notebookID, store: store)
                        self.staged = nil
                        selectedVideo = nil
                        message = "Novi is preparing your lecture from its audio. Subtitles aren’t needed."
                    } catch { message = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
                Button("Cancel selection") {
                    try? FileManager.default.removeItem(at: LectureRecorder.documentsURL.appendingPathComponent(staged.fileName))
                    self.staged = nil; selectedVideo = nil
                }
            }
        }
    }
}
