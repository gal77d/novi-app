import SwiftUI
import PhotosUI
import PencilKit
@preconcurrency import UIKit
@preconcurrency import PDFKit
import UniformTypeIdentifiers
import ImageIO
@preconcurrency import AVFoundation
import FoundationModels
import Speech
import AuthenticationServices
@preconcurrency import Vision

struct LessonGeneratorSheet: View {
    @EnvironmentObject private var store: NoviStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("novi.profile.level") private var profileLevel = "Not set"
    @AppStorage("novi.profile.preferences") private var profilePreferences = ""
    let kind: LessonGeneratorKind
    var preferredFolderID: UUID? = nil
    var onLibraryChanged: (() -> Void)? = nil
    @State private var topic = ""
    @State private var selectedNotebookID = ""
    @State private var audience = "High school"
    @State private var duration = "45 minutes"
    @State private var generated = ""
    @State private var isGenerating = false
    @State private var errorMessage = ""
    @State private var shareItem: ShareItem?
    @State private var showOutput = false
    @State private var draftLesson: SavedLesson?
    @State private var showPresentationImporter = false
    @State private var retrievalStatus = ""
    @State private var showGeneratedFallbackOffer = false
    private let audiences = ["Middle school", "High school", "Undergraduate", "Advanced undergraduate", "Graduate", "Professional", "General audience"]
    private let durations = ["15 minutes", "30 minutes", "45 minutes", "60 minutes", "90 minutes"]

    var body: some View {
        NavigationStack {
            Form {
                if kind == .presentation {
                    Section {
                        Button {
                            errorMessage = ""
                            showPresentationImporter = true
                        } label: {
                            Label("Choose presentation file", systemImage: "doc.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        TextField("Name (optional)", text: $topic, axis: .vertical)
                            .lineLimit(1...2)
                    } header: {
                        Text("Import presentation")
                    } footer: {
                        Text("Choose a PDF first. Novi uses its filename unless you enter a name. You can rename it after importing.")
                    }
                } else {
                    Section("Lesson") {
                        TextField("Topic or lesson title", text: $topic, axis: .vertical)
                            .lineLimit(2...4)
                        Picker("Use notebook (optional)", selection: $selectedNotebookID) {
                            Text("No notebook — topic only").tag("")
                            ForEach(store.notebooks) { notebook in
                                Text(notebook.name).tag(notebook.id.uuidString)
                            }
                        }
                        Picker("Audience", selection: $audience) {
                            ForEach(audiences, id: \.self) { Text($0).tag($0) }
                        }
                        Picker("Length", selection: $duration) {
                            ForEach(durations, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }

                if kind != .presentation {
                    Section {
                        Button {
                            if kind == .video {
                                prepareVideoLesson()
                            } else if kind == .presentation {
                                showPresentationImporter = true
                            } else {
                                generateLesson()
                            }
                        } label: {
                            HStack {
                                if isGenerating { ProgressView() }
                                Image(systemName: kind.icon)
                                Text(isGenerating ? "Generating…" :
                                     (kind == .video ? "Find Video Lesson" :
                                      kind == .presentation ? "Import Presentation" :
                                      kind == .completeLesson ? "Find Lesson" :
                                      "Generate \(kind.rawValue)"))
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            isGenerating ||
                            topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }
                }
                if !errorMessage.isEmpty { Section { Label(errorMessage, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) } }
                if !retrievalStatus.isEmpty {
                    Section("Lesson search") {
                        Label(retrievalStatus, systemImage: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        if showGeneratedFallbackOffer {
                            Button("Generate a Novi lesson instead", systemImage: "sparkles.rectangle.stack") {
                                generateLesson(forceGeneratedFallback: true)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
                if !generated.isEmpty {
                    Section {
                        Button { showOutput = true } label: {
                            Label(
                                kind == .completeLesson ? "Open Complete Lesson" :
                                kind == .presentation ? "Open Presentation" :
                                kind == .video ? "Open YouTube Finder" : "Open Lecture Script",
                                systemImage: kind.icon
                            )
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent)
                    } header: {
                        HStack {
                            Label("Preview ready", systemImage: "rectangle.on.rectangle")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Share") { exportGeneratedLesson() }
                        }
                    }
                }
            }
            .navigationTitle(kind.rawValue).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $shareItem) { item in ShareSheet(items: [item.url]) }
            .fullScreenCover(isPresented: $showOutput, onDismiss: {
                // Keep the preview and subsequent opens in sync with an in-viewer rename.
                if let id = draftLesson?.id,
                   let saved = SavedLessonLibrary.load().first(where: { $0.id == id }) {
                    draftLesson = saved
                }
                onLibraryChanged?()
            }) {
                if let draftLesson {
                    SavedLessonViewer(lesson: draftLesson)
                        .environmentObject(store)
                }
            }
            .fileImporter(
                isPresented: $showPresentationImporter,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: false
            ) { result in
                handlePresentationImport(result)
            }
            .onAppear {
                if profileLevel != "Not set", audiences.contains(profileLevel) { audience = profileLevel }
                // Topic-created lessons stay topic-only unless the user EXPLICITLY selects a notebook.
                // Never silently inject the first notebook into an unrelated lesson.
            }
        }
    }

    private func handlePresentationImport(_ result: Result<[URL], Error>) {
        do {
            guard let source = try result.get().first else { return }
            let raw = try ImportedPresentationStore.importPDF(from: source)
            let inferredTitle = source.deletingPathExtension().lastPathComponent
            let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
            let lesson = SavedLesson(
                title: cleanTopic.isEmpty ? inferredTitle : cleanTopic,
                kind: .presentation,
                audience: "Presentation",
                duration: "",
                rawContent: raw,
                folderID: preferredFolderID
            )
            // Importing is a real Library action, not a disposable preview.
            // Persist immediately so the presentation survives closing the viewer/app.
            SavedLessonLibrary.save(lesson)
            onLibraryChanged?()
            generated = "Imported presentation"
            draftLesson = lesson
            showOutput = true
        } catch {
            errorMessage = "Novi could not import that presentation: \(error.localizedDescription)"
        }
    }

    private func prepareVideoLesson() {
        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTopic.isEmpty else { return }

        let lesson = SavedLesson(
            title: cleanTopic,
            kind: .video,
            audience: audience,
            duration: duration,
            rawContent: "",
            folderID: preferredFolderID
        )
        // A video finder created from a folder belongs to that folder immediately.
        // Saving by stable lesson ID also prevents duplicate cards when reopened/saved again.
        SavedLessonLibrary.save(lesson)
        onLibraryChanged?()
        generated = "YouTube lesson finder"
        draftLesson = lesson
        showOutput = true
    }

    private func generateLesson(forceGeneratedFallback: Bool = false) {
        if kind == .video {
            prepareVideoLesson()
            return
        }
        if kind == .presentation {
            showPresentationImporter = true
            return
        }

        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTopic.isEmpty else { return }
        isGenerating = true
        errorMessage = ""
        generated = ""
        retrievalStatus = kind == .completeLesson && !forceGeneratedFallback
            ? "Searching for a strong real teaching presentation…"
            : ""
        showGeneratedFallbackOffer = false

        let notebook = store.notebooks.first { $0.id.uuidString == selectedNotebookID }
        let notebookText = notebook.map { store.sourceText(bookID: $0.id) } ?? ""
        let preferences = profilePreferences
            .split(separator: "|")
            .map(String.init)
            .joined(separator: ", ")

        Task { @MainActor in
            do {
                var retrievedPresentation: NoviTeachingPresentationResource?
                if kind == .completeLesson && !forceGeneratedFallback {
                    retrievedPresentation = await NoviPresentationFinder.find(topic: cleanTopic, audience: audience, duration: duration)
                    guard let retrievedPresentation else {
                        retrievalStatus = "Novi couldn't find a strong, verified real presentation for this topic. Nothing was generated automatically."
                        showGeneratedFallbackOffer = true
                        isGenerating = false
                        return
                    }
                    retrievalStatus = "Found on the web: \(retrievedPresentation.source) · \(retrievedPresentation.format ?? "PDF")"
                } else if forceGeneratedFallback {
                    retrievalStatus = "Using a clearly labelled Novi-generated lesson because you requested the fallback."
                }

                let preparedNotebook = notebookText.isEmpty
                    ? ""
                    : try await NoviAI.contextForModel(notebookText)

                let rawContent: String
                if kind == .completeLesson {
                    let package = try await generateCompleteLessonPackage(
                        topic: cleanTopic,
                        notebook: preparedNotebook,
                        preferences: preferences,
                        presentationOverride: retrievedPresentation
                    )
                    rawContent = NoviGeneratedLessonCodec.encode(package)
                    guard !rawContent.isEmpty else {
                        throw NSError(
                            domain: "NoviLesson",
                            code: 301,
                            userInfo: [NSLocalizedDescriptionKey: "Novi created the lesson but could not save its structured content."]
                        )
                    }
                    generated = """
                    COMPLETE LESSON: \(cleanTopic)

                    SLIDES / TEACHING PRESENTATION
                    \(package.presentation.map { "Found on Web: \($0.title) — \($0.source) — \($0.url)" } ?? "Generated by Novi")
                    \(package.slidesText)

                    INTERACTIVE TEACHING SCRIPT
                    \(package.teachingScript)

                    RECOMMENDED VIDEO SEARCH
                    \(package.videoQuery)

                    CONCLUSION / RECAP
                    \(package.summary)
                    """
                } else {
                    let result = try await NoviAI.performResponse(
                        instructions: lessonInstructions,
                        prompt: lessonPrompt(topic: cleanTopic, notebook: preparedNotebook, preferences: preferences)
                    )
                    generated = result
                    rawContent = result
                }

                let lesson = SavedLesson(
                    title: cleanTopic,
                    kind: kind,
                    audience: audience,
                    duration: duration,
                    rawContent: rawContent,
                    folderID: preferredFolderID
                )
                SavedLessonLibrary.save(lesson)
                onLibraryChanged?()
                draftLesson = lesson
                showOutput = true
            } catch {
                errorMessage = error.localizedDescription
            }
            isGenerating = false
        }
    }
    private var lessonInstructions: String {
        let base = """
        You are Novi's teacher lesson designer. Produce classroom-ready material that a genuinely good teacher could use aloud. Be academically precise, age-appropriate, and faithful to any supplied notebook source. Avoid invented citations, statistics, or unsupported claims. Do not use Markdown heading symbols or bold markers.
        """
        switch kind {
        case .completeLesson:
            return base + "\nBuild a complete lesson package. This path is normally handled by Novi's structured lesson generator."
        case .presentation:
            return base + "\nImported presentations do not use generation. If reached unexpectedly, do not fabricate slides."
        case .video:
            return base + """
            \nCreate a complete educational video storyboard. Every scene MUST use exactly:
            SCENE N — scene title
            Visual: what appears on screen
            On-screen text: short caption
            Narration: natural spoken narration
            Create 6–10 scenes. Keep each Narration on one or more lines after the Narration: label. Never omit the SCENE labels. Create a strong opening, logical progression, examples, comprehension checks, and recap.
            """
        case .lectureScript:
            return base + """
            \nWrite the ACTUAL spoken teaching script, not an essay, outline, or lecture notes.

            The teacher should sound natural, intelligent, and interactive. The script must:
            - open by orienting the learner to what they will understand and why it matters;
            - break difficult ideas into a logical teaching sequence;
            - explain mechanisms and reasoning, not merely define terms;
            - use concrete examples and analogies when they genuinely clarify the subject;
            - regularly ask the learner to predict, recall, compare, or explain before revealing the answer;
            - include short pauses such as [Pause for answer] only where a real teacher would wait;
            - include mini checks for understanding and a correction/explanation after each check;
            - refer naturally to visible material when a notebook or presentation source is supplied;
            - anticipate likely misconceptions and resolve them;
            - transition naturally between ideas rather than sounding like separate paragraphs;
            - adapt difficulty and vocabulary to the requested audience and saved Novi preferences;
            - end by synthesising the most important ideas and giving one useful final check.

            Use section headings only to make the script navigable. Under each heading, write complete spoken language the teacher could actually say aloud. Avoid fake enthusiasm, childish phrases, repetitive rhetorical questions, and generic filler.
            """
        }
    }

    @MainActor
    private func generateCompleteLessonPackage(
        topic: String,
        notebook: String,
        preferences: String,
        presentationOverride: NoviTeachingPresentationResource?
    ) async throws -> NoviGeneratedLessonPackage {
        let sourceMode = notebook.isEmpty
            ? "TOPIC ONLY — no notebook was selected"
            : "TOPIC + EXPLICITLY SELECTED NOTEBOOK"

        // Foundation Models has a relatively small working context. A selected notebook
        // can be huge, so lesson generation gets only the most topic-relevant excerpt.
        // The full notebook remains untouched in the app.
        let compactSource: String
        if notebook.isEmpty {
            compactSource = "[No notebook selected. Build from the requested topic using reliable academic knowledge.]"
        } else {
            compactSource = NoviAI.contextForRequest(
                notebook,
                query: topic,
                maxCharacters: 1_800
            )
        }

        var plan = ""
        var videoQuery = ""
        var slidesText = ""

        // Keep this call deliberately compact. The previous version requested a long plan,
        // long speaker notes, and 5–10 full slides in one response, which could exhaust the
        // on-device model's context window before the lesson was even created.
        do {
            let planAndSlides = try await NoviAI.performResponse(
                instructions: """
                Build a compact teaching plan and a SMALL emergency fallback slide deck for exactly the requested topic.

                SUBJECT LOCK:
                - The lesson topic is authoritative.
                - Do not pull in unrelated notebooks, lessons, chats, or subjects.
                - If a notebook excerpt is supplied, use only material directly relevant to the topic.
                - Remove any cross-subject connection that does not directly help teach the topic.

                Keep the whole response concise.

                Return exactly:
                PLAN:
                <4–7 short sentences describing teaching sequence, key idea, one example, one misconception, and one check for understanding>

                VIDEO_QUERY: <one short YouTube search query>

                SLIDES:
                SLIDE 1 — <title>
                • <short bullet>
                • <short bullet>
                Speaker notes: <one short sentence>
                Visual suggestion: <one concrete teaching visual>

                Create exactly 5 fallback slides.
                CONTENT-FIRST RULES:
                - Slide 1 must begin teaching the first substantive concept immediately.
                - Do NOT create welcome, title-only, lesson objective, agenda, lecturer, course overview, syllabus, policy, assessment, AI-policy, textbook, contact, or administrative slides.
                - Every slide must contain actual subject knowledge specific to the requested topic.
                - Never describe how the lesson will work; teach the material itself.
                VISUAL-FIRST RULES:
                - One main idea per slide.
                - Maximum two very short bullets per slide.
                - No paragraphs and no bullet should read like a sentence-heavy explanation.
                - At least four of the five slides must specify a useful diagram, graph, process, labelled illustration, worked example, comparison, table, or other explanatory visual.
                - Use equations or graphs when they are the clearest way to teach the subject.
                - Speaker notes carry the explanation; the slide itself stays sparse.
                """,
                prompt: """
                AUTHORITATIVE TOPIC: \(topic)
                SOURCE MODE: \(sourceMode)
                AUDIENCE: \(audience)
                DURATION: \(duration)
                LEVEL: \(profileLevel)
                PREFERENCES: \(preferences.isEmpty ? "None" : String(preferences.prefix(420)))

                RELEVANT SOURCE EXCERPT:
                \(compactSource)
                """
            )

            plan = extractLessonSection(
                "PLAN:",
                until: "VIDEO_QUERY:",
                from: planAndSlides
            )
            videoQuery = extractLessonLine("VIDEO_QUERY:", from: planAndSlides)
            slidesText = extractLessonSection(
                "SLIDES:",
                until: nil,
                from: planAndSlides
            )
        } catch {
            // A presentation search should never fail just because Foundation Models
            // hit its context limit. We can still create a complete usable lesson.
            plan = ""
            videoQuery = ""
            slidesText = ""
        }

        // Never show "could not build a reliable slide sequence" again.
        // If the model returned malformed/short slide text, create a guaranteed parser-safe
        // emergency deck. In normal use the web presentation still remains the primary Slides tab.
        if LessonContentParser.slides(from: slidesText).count < 3 {
            slidesText = guaranteedFallbackSlides(topic: topic)
        }

        if plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            plan = """
            Introduce the central purpose of \(topic) and establish the vocabulary the learner needs. Build the main ideas in a logical order, then connect them to one concrete example or application. Check understanding before moving to the more difficult part of the topic. Address one likely misconception directly. Finish by connecting the key ideas back to the lesson objective.
            """
        }

        if videoQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            videoQuery = "\(topic) explained \(audience) educational lesson"
        }

        let foundPresentation = presentationOverride

        // The Teach tab gets a separate, bounded generation call. It does NOT receive the
        // full notebook or an enormous slide deck. This keeps it well below the model context limit.
        let compactPlan = String(plan.prefix(1_600))
        let compactSlides = NoviAI.contextForRequest(
            slidesText,
            query: topic,
            maxCharacters: 1_700
        )

        var teaching = ""
        let spokenWordLimit = lessonWordLimit(for: duration)
        do {
            teaching = try await NoviAI.performResponse(
                instructions: """
                Write the actual spoken teaching script for ONE lesson.

                SUBJECT LOCK:
                - Teach only the authoritative topic.
                - Never import unrelated notebooks, previous lessons, chats, or subjects.
                - Ignore any supplied line that is not directly relevant to the topic.

                STYLE:
                - Natural spoken teaching, not an essay.
                - Explain ideas and why they matter.
                - Use a useful example where appropriate.
                - Ask 2–3 meaningful checks for understanding.
                - Put [Pause for answer] only after a real question.
                - After the pause, explain the answer.
                - Keep the script focused enough to fit comfortably in the on-device model context.
                - The complete spoken script must not exceed (spokenWordLimit) words.
                - Match the requested audience exactly. For Middle school, use concrete language and do not introduce university-level particle physics, formalism, or jargon unless the authoritative topic explicitly asks for it.
                - No Markdown symbols or fake student dialogue.

                End exactly with:
                FINAL SUMMARY:
                <1–3 short natural paragraphs, no bullets>
                """,
                prompt: """
                AUTHORITATIVE TOPIC: \(topic)
                SOURCE MODE: \(sourceMode)
                AUDIENCE: \(audience)
                TARGET DURATION: \(duration)

                COMPACT LESSON PLAN:
                \(compactPlan)

                COMPACT FALLBACK SLIDE CONTEXT:
                \(compactSlides)

                REAL PRESENTATION:
                \(foundPresentation.map { "\($0.title) — \($0.source)" } ?? "[No verified web presentation loaded; fallback slides remain available.]")
                """
            )
        } catch {
            // One much smaller retry for Foundation Models context-limit failures.
            do {
                teaching = try await NoviAI.performResponse(
                    instructions: """
                    Teach the requested topic clearly and naturally. Stay strictly on topic.
                    Give a concise spoken explanation, one example, and two checks for understanding.
                    No Markdown and no unrelated subjects.
                    End with FINAL SUMMARY: followed by one short recap paragraph.
                    """,
                    prompt: """
                    TOPIC: \(topic)
                    AUDIENCE: \(audience)
                    CORE PLAN: \(String(compactPlan.prefix(700)))
                    """
                )
            } catch {
                // Absolute last resort: still open a complete lesson rather than exposing
                // an Apple Intelligence context-limit error to the user.
                teaching = guaranteedFallbackTeachingScript(
                    topic: topic,
                    audience: audience
                )
            }
        }

        let summary = extractLessonSection(
            "FINAL SUMMARY:",
            until: nil,
            from: teaching
        )

        let cleanScript: String
        if let range = teaching.range(of: "FINAL SUMMARY:", options: [.caseInsensitive]) {
            cleanScript = String(teaching[..<range.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            cleanScript = teaching.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let rawRecap = summary.isEmpty
            ? "This lesson introduced the central ideas in \(topic), connected them through a clear teaching sequence, and used checks for understanding to reinforce the main takeaway."
            : summary

        let recapParagraphs = NoviDisplayText.clean(rawRecap)
            .replacingOccurrences(of: "• ", with: "")
            .components(separatedBy: "\n\n")
            .map {
                $0.replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }

        let recap = Array(recapParagraphs.prefix(3)).joined(separator: "\n\n")

        return NoviGeneratedLessonPackage(
            plan: plan,
            slidesText: slidesText,
            teachingScript: boundedLessonText(
                cleanScript.isEmpty
                    ? guaranteedFallbackTeachingScript(topic: topic, audience: audience)
                    : cleanScript,
                maximumWords: spokenWordLimit
            ),
            videoQuery: videoQuery,
            summary: recap,
            presentation: foundPresentation
        )
    }

    private func lessonWordLimit(for duration: String) -> Int {
        let minutes = duration.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.first ?? 30
        // Leaves time for questions, pauses, examples, and learner responses.
        return max(650, min(5_200, minutes * 105))
    }

    private func boundedLessonText(_ text: String, maximumWords: Int) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace })
        guard words.count > maximumWords else { return text }
        return words.prefix(maximumWords).joined(separator: " ") + "…"
    }

    private func guaranteedFallbackSlides(topic: String) -> String {
        """
        SLIDE 1 — \(topic)
        • What this topic is about
        • What you should understand by the end
        Speaker notes: Introduce the lesson goal and establish the central question.
        Visual suggestion: A clean title visual showing the core concept of \(topic).

        SLIDE 2 — Core ideas
        • Identify the most important ideas
        • Connect the key terms
        Speaker notes: Define the essential language before adding detail.
        Visual suggestion: A simple concept map linking the main ideas.

        SLIDE 3 — How it works
        • Follow the main process or reasoning
        • Focus on cause, relationship, or mechanism
        Speaker notes: Walk through the logic in a clear sequence.
        Visual suggestion: A labelled process diagram or flowchart.

        SLIDE 4 — Example and application
        • Apply the idea to one concrete example
        • Explain why the example works
        Speaker notes: Use the example to make the abstract idea easier to understand.
        Visual suggestion: A worked example, comparison, or real-world application.

        SLIDE 5 — Check and recap
        • What is the main idea?
        • How do the key parts connect?
        Speaker notes: Check understanding, correct misconceptions, and summarise the lesson.
        Visual suggestion: Three connected recap boxes with the lesson's key takeaways.
        """
    }

    private func guaranteedFallbackTeachingScript(
        topic: String,
        audience: String
    ) -> String {
        """
        Start by introducing \(topic) and explaining what the learner should be able to understand by the end of the lesson. Establish the most important vocabulary first, then build the explanation from the basic idea toward the more difficult relationships.

        Move through the central mechanism or reasoning carefully. Use the visual material in the Slides tab as the main guide, and explain each important connection rather than simply reading slide text aloud.

        Give one concrete example or application of \(topic). Ask the learner to predict what should happen or explain the relationship in their own words. [Pause for answer] Then clarify the reasoning and correct the most likely misunderstanding.

        Before finishing, ask the learner to state the main idea of \(topic) and connect the most important parts. [Pause for answer] Reinforce anything missing and end with the overall takeaway appropriate for a \(audience) learner.
        """
    }

    private func extractLessonLine(_ prefix: String, from text: String) -> String {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.uppercased().hasPrefix(prefix.uppercased()) {
                return String(line.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    private func extractLessonSection(
        _ prefix: String,
        until next: String?,
        from text: String
    ) -> String {
        guard let start = text.range(of: prefix, options: [.caseInsensitive]) else { return "" }
        let tail = text[start.upperBound...]
        if let next,
           let end = tail.range(of: next, options: [.caseInsensitive]) {
            return String(tail[..<end.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(tail).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func lessonPrompt(topic: String, notebook: String, preferences: String) -> String { """
        LESSON TOPIC: \(topic)
        AUDIENCE: \(audience)
        TARGET DURATION: \(duration)
        TEACHER PROFILE LEVEL: \(profileLevel)
        TEACHER PREFERENCES: \(preferences.isEmpty ? "None specified" : preferences)
        SOURCE NOTEBOOK:\n\(notebook.isEmpty ? "[No notebook selected. Build from the topic.]" : notebook)
        Create the \(kind.rawValue.lowercased()) now.
        """ }
    private func exportGeneratedLesson() {
        guard !generated.isEmpty else { return }
        let safeTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        let fileName = "\(safeTopic.isEmpty ? "Novi Lesson" : safeTopic) - \(kind.rawValue.replacingOccurrences(of: "/", with: "-" )).txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do { try generated.write(to: url, atomically: true, encoding: .utf8); shareItem = ShareItem(url: url) }
        catch { errorMessage = "The generated lesson could not be prepared for sharing." }
    }
}

enum LibraryMode { case all, recent, favorites }

struct LibraryView: View {
    @State private var showUpgrade = false
    @AppStorage("novi.home.showGenerateLesson") private var showGenerateLesson = true
    @EnvironmentObject var store: NoviStore
    let mode: LibraryMode

    @StateObject private var importJob = NoviImportJob()
    @State private var showNewNotebook = false
    @State private var showNewFolder = false
    @State private var showImportFile = false
    @State private var importError: String?
    @State private var newName = ""
    @State private var newTemplate: PaperTemplate = .blank
    @State private var newNotebookKind: NoviNotebookKind = .notebook
    @State private var newOrientation: NoviPageOrientation = .portrait
    @State private var newPaperSize: NoviPaperSize = .a4
    @ObservedObject private var typedDocuments = NoviTypedDocumentStore.shared
    @State private var openTypedDocument: UUID?
    @State private var openBook: UUID?
    @State private var openFolder: UUID?
    @State private var shareItem: ShareItem?
    @State private var lessonKind: LessonGeneratorKind?
    @State private var savedLessons: [SavedLesson] = SavedLessonLibrary.load()
    @State private var openLesson: SavedLesson?
    @State private var libraryPlacementRevision = UUID()

    var books: [NoviNotebook] {
        switch mode {
        case .all:
            return NoviLibraryPlacementStore.sortedNotebooks(
                store.notebooks.filter { $0.fileID == nil },
                parentID: nil
            )
        case .recent:
            return store.notebooks.sorted { $0.createdAt > $1.createdAt }
        case .favorites:
            return store.notebooks.filter(\.isFavorite)
        }
    }

    var rootFolders: [NoviFileContainer] {
        guard mode == .all else { return [] }
        return NoviLibraryPlacementStore.sortedFolders(store.folders(in: nil), parentID: nil)
    }

    var rootLessons: [SavedLesson] {
        switch mode {
        case .all:
            return NoviLibraryPlacementStore.sortedLessons(
                savedLessons.filter { $0.folderID == nil },
                parentID: nil
            )
        case .recent:
            return savedLessons.sorted { $0.createdAt > $1.createdAt }
        case .favorites:
            return savedLessons.filter { $0.favoriteValue }
        }
    }

    var title: String {
        mode == .all ? "Home" : mode == .recent ? "Recent" : "Favorites"
    }

    private var visibleTypedDocuments: [NoviTypedDocument] {
        switch mode {
        case .all:
            return typedDocuments.documents.filter { $0.folderID == nil }
        case .recent:
            return typedDocuments.documents.sorted { $0.createdAt > $1.createdAt }
        case .favorites:
            return typedDocuments.documents.filter(\.isFavorite)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if mode == .all {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 20) {
                                homeBrand
                                Spacer(minLength: 20)
                                upgradeButton
                            }
                            VStack(alignment: .leading, spacing: 20) {
                                homeBrand
                                HStack { Spacer(); upgradeButton }
                            }
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 64)

                        homeActions
                            .padding(.bottom, 24)
                    }

                    if mode == .all && !rootFolders.isEmpty {
                        Text("Folders").font(.title2.bold())
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 18)], spacing: 18) {
                            ForEach(rootFolders) { folder in
                                FolderCard(
                                    folder: folder,
                                    count: folderItemCount(folder.id),
                                    open: { openFolder = folder.id },
                                    export: { exportFolder(folder) }
                                )
                            }
                        }
                    }

                    NoviUnifiedLibraryGrid(
                        books: books, lessons: rootLessons, documents: visibleTypedDocuments,
                        parentID: nil, recent: mode == .recent,
                        openBook: { openBook = $0.id }, exportBook: { exportBook($0) },
                        openLesson: { openLesson = $0 }, openDocument: { openTypedDocument = $0.id },
                        lessonsChanged: { savedLessons = SavedLessonLibrary.load() }
                    )

                    if books.isEmpty && rootFolders.isEmpty && rootLessons.isEmpty && visibleTypedDocuments.isEmpty &&
                        (mode != .all || store.files.isEmpty) {
                        VStack(spacing: 18) {
                            Spacer(minLength: 80)
                            if mode != .all {
                                NoviLogo(size: 66)
                                Text(title).font(.largeTitle.bold())
                            }
                            Text(mode == .all ? "Your folders, lessons, and notebooks will appear here." : "Nothing here yet.")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 80)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 24)
            }
            .overlay(alignment: .bottom) {
                if importJob.running { NoviImportProgressView(message: importJob.message, cancel: importJob.cancel) }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showUpgrade) {
                NoviUpgradePlansSheet()
            }
            .sheet(isPresented: $showNewFolder) {
                NewFolderSheet(name: $newName) {
                    _ = store.addFile(
                        name: newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "Untitled Folder" : newName
                    )
                    newName = ""
                    showNewFolder = false
                }
            }
            .sheet(isPresented: $showNewNotebook) {
                NewNotebookSheet(
                    name: $newName,
                    template: $newTemplate,
                    kind: $newNotebookKind,
                    orientation: $newOrientation,
                    paperSize: $newPaperSize
                ) {
                    let fallbackName = newNotebookKind == .whiteboard ? "Untitled Whiteboard" : "Untitled Notebook"
                    let id = store.addNotebook(
                        name: newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? fallbackName : newName,
                        template: newTemplate,
                        kind: newNotebookKind,
                        orientation: newOrientation,
                        paperSize: newPaperSize
                    )
                    newName = ""
                    showNewNotebook = false
                    openBook = id
                }
            }
            .noviImportPresentation(
                isPresented: $showImportFile,
                errorMessage: $importError,
                onPick: handleLibraryImport
            )
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
            }
            .sheet(item: $lessonKind, onDismiss: {
                savedLessons = SavedLessonLibrary.load()
            }) { kind in
                LessonGeneratorSheet(kind: kind) {
                    savedLessons = SavedLessonLibrary.load()
                }
                .environmentObject(store)
            }
            .fullScreenCover(item: $openLesson, onDismiss: {
                savedLessons = SavedLessonLibrary.load()
            }) { lesson in
                SavedLessonViewer(lesson: lesson)
                    .environmentObject(store)
            }
            .navigationDestination(isPresented: Binding(
                get: { openTypedDocument != nil },
                set: { if !$0 { openTypedDocument = nil } }
            )) {
                if let id = openTypedDocument { NoviTypedDocumentView(documentID: id) }
            }
            .navigationDestination(isPresented: Binding(
                get: { openBook != nil },
                set: { if !$0 { openBook = nil } }
            )) {
                if let id = openBook {
                    NoviLibraryNotebookDestination(notebookID: id)
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { openFolder != nil },
                set: { if !$0 { openFolder = nil } }
            )) {
                if let id = openFolder {
                    FolderDetailView(folderID: id)
                }
            }
            .onAppear {
                savedLessons = SavedLessonLibrary.load()
            }
            .onReceive(NotificationCenter.default.publisher(for: .noviLibraryPlacementDidChange)) { _ in
                savedLessons = SavedLessonLibrary.load()
                libraryPlacementRevision = UUID()
            }
        }
    }

    private func handleLibraryImport(_ urls: [URL]) {
        importJob.start(urls, store: store) { ids, error in
            importError = error
            if ids.count == 1 && error == nil { openBook = ids.first }
        }
    }

    private func folderItemCount(_ id: UUID) -> Int {
        store.folders(in: id).count
        + store.notebooks(in: id).count
        + typedDocuments.documents.filter { $0.folderID == id }.count
        + savedLessons.filter { $0.folderID == id }.count
    }

    private var homeBrand: some View {
        HStack(spacing: 12) {
            NoviLogo(size: 44)
            NoviBrandWordmark(size: 24)
        }
        .fixedSize()
    }

    private var upgradeButton: some View {
        Button { showUpgrade = true } label: {
            Label("Upgrade to Pro or Max", systemImage: "diamond")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.blue)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(.background, in: Capsule())
                .overlay(Capsule().stroke(
                    LinearGradient(colors: [.cyan, .blue, .purple], startPoint: .leading, endPoint: .trailing),
                    lineWidth: 1))
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private var homeActions: some View {
        HStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    homePill("Import", symbol: "square.and.arrow.down") { showImportFile = true }
                    homePill("Notebook", symbol: "book.closed") { beginNotebook(.notebook) }
                    homePill("Whiteboard", symbol: "rectangle.and.pencil.and.ellipsis") { beginNotebook(.whiteboard) }
                    if showGenerateLesson {
                        ForEach(LessonGeneratorKind.allCases) { kind in
                            homePill(kind.rawValue, symbol: kind.icon) { lessonKind = kind }
                        }
                    }
                    homePill("New Document", symbol: "doc.text") { openTypedDocument = typedDocuments.create() }
                    homePill("New Folder", symbol: "folder.badge.plus") { showNewFolder = true }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 1)
            }
            .frame(height: 48)
            .frame(maxWidth: .infinity)
            newItemMenu
                .fixedSize()
        }
    }

    private func homePill(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 15))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                .overlay(Capsule().stroke(Color.secondary.opacity(0.16), lineWidth: 0.8))
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
    }

    private func beginNotebook(_ kind: NoviNotebookKind) {
        newNotebookKind = kind
        if newTemplate == .cornell { newTemplate = .blank }
        showNewNotebook = true
    }

    private var newItemMenu: some View {
                        Menu {
                            Button("New Notebook", systemImage: "book.closed") {
                                newNotebookKind = .notebook
                                if newTemplate == .cornell { newTemplate = .blank }
                                showNewNotebook = true
                            }
                            Button("New Whiteboard", systemImage: "rectangle.and.pencil.and.ellipsis") {
                                newNotebookKind = .whiteboard
                                if newTemplate == .cornell { newTemplate = .blank }
                                showNewNotebook = true
                            }
                            Button("New Typed Document", systemImage: "doc.text") {
                                openTypedDocument = typedDocuments.create()
                            }
                            Button("New Folder", systemImage: "folder.badge.plus") {
                                showNewFolder = true
                            }
                            Button("Import File", systemImage: "square.and.arrow.down") {
                                showImportFile = true
                            }
                            Divider()
                            Button("Generate Lesson", systemImage: "sparkles.rectangle.stack") {
                                lessonKind = .completeLesson
                            }
                            Button("Import Presentation", systemImage: "doc.richtext") {
                                lessonKind = .presentation
                            }
                            Button("Find Video Lesson", systemImage: "play.rectangle.fill") {
                                lessonKind = .video
                            }
                        } label: {
                            Label("New", systemImage: "plus")
                                .font(.system(size: 16, weight: .medium))
                                .padding(.horizontal, 18)
                                .frame(minHeight: 40)
                                .foregroundStyle(.white)
                                .background(Color.blue, in: Capsule())
                        }
        .buttonStyle(.plain)
    }

    private func exportBook(_ book: NoviNotebook) {
        if let url = NoviBuiltInLibraryNotebook.exportURL(for: book) {
            shareItem = ShareItem(url: url)
        }
    }

    private func exportFolder(_ folder: NoviFileContainer) {
        let books = store.notebooksRecursively(in: folder.id)
        if let url = try? NoviPDFExporter.export(fileName: folder.name, notebooks: books) {
            shareItem = ShareItem(url: url)
        }
    }
}
