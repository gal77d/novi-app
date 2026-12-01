import SwiftUI
import UniformTypeIdentifiers

enum NoviExamRoute: Hashable { case source(UUID), deeper(UUID) }

/// Dedicated full-screen navigation, never the compact Practice/Flashcards sheet.
struct NoviTestsHome: View {
    @EnvironmentObject private var store: NoviStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = NoviExamController()
    @State private var path: [NoviExamRoute] = []
    let defaultNotebookID: UUID

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let document = model.active {
                    NoviExamPage(model: model, document: document).environmentObject(store)
                } else { library }
            }
            .navigationTitle(model.active?.configuration.title ?? "Tests")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if model.active != nil {
                        Button("Save & Exit") { Task { _ = await model.saveAndExit() } }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Return to Novi") {
                        Task { if await model.saveAndExit() { dismiss() } }
                    }
                }
            }
            .navigationDestination(for: NoviExamRoute.self) { route in
                switch route {
                case .source(let id):
                    if let source = model.active?.sources.first(where: { $0.id == id }) { NoviExamSourceView(source: source) }
                case .deeper(let id):
                    NoviExamDeepView(model: model, questionID: id)
                }
            }
        }
        .interactiveDismissDisabled()
        .onChange(of: model.activeID) { _, _ in path.removeAll() }
        .task { await model.load() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.pause(); Task { _ = await model.flush() } }
            else { model.resumeClock() }
        }
        .onDisappear { model.pause(); Task { _ = await model.flush() } }
    }
    private var library: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Tests").font(.largeTitle.bold())
                Text("Build an assessment from your notebooks and added material. Resume a saved test or review its results.")
                    .foregroundStyle(.secondary)
                if !model.storageMessage.isEmpty { Text(model.storageMessage).foregroundStyle(.red) }
                Button("Create Test", systemImage: "plus") { model.create(defaultNotebook: defaultNotebookID) }
                    .buttonStyle(.borderedProminent).disabled(!model.loaded)
                ForEach(model.documents.sorted { $0.updatedAt > $1.updatedAt }) { document in
                    Button { model.open(document.id) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(document.configuration.title).font(.headline)
                                Text("\(document.configuration.level.rawValue) · \(document.questions.count) questions · \(document.stage.rawValue.capitalized)")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                Text(document.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                        }.padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain)
                }
            }.frame(maxWidth: 980, alignment: .leading).padding(28).frame(maxWidth: .infinity)
        }
    }
}

struct NoviExamPage: View {
    @ObservedObject var model: NoviExamController
    let document: NoviExamDocument
    var body: some View {
        VStack(spacing: 0) {
            if !model.storageMessage.isEmpty { Text(model.storageMessage).foregroundStyle(.red).padding() }
            if model.busy {
                HStack { ProgressView(); Text(model.progress).font(.callout); Spacer(); Button("Pause") { model.pause() } }
                    .padding().background(Color(uiColor: .secondarySystemBackground))
            }
            if !document.error.isEmpty { Text(document.error).foregroundStyle(.red).padding().textSelection(.enabled) }
            switch document.stage {
            case .draft: NoviExamSetupView(model: model, document: document)
            case .preparing: NoviExamPreparingView(model: model, document: document)
            case .ready: NoviExamReadyView(model: model, document: document)
            case .taking: NoviExamTakingView(model: model, document: document)
            case .grading:
                VStack(spacing: 18) {
                    Text("Marking your test").font(.title2.bold())
                    Text("\(document.grades.filter { $0.issue == nil }.count) of \(document.questions.count) questions graded. Your answers are saved.")
                    if !model.busy { Button("Resume Marking") { model.submit() }.buttonStyle(.borderedProminent) }
                    Text("You can save and exit. Marking resumes when you return; it is not guaranteed to run while Novi is suspended.")
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(32).frame(maxWidth: 800).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .results: NoviExamResultsView(model: model, document: document)
            }
        }
    }
}

struct NoviExamSetupView: View {
    @EnvironmentObject private var store: NoviStore
    @ObservedObject var model: NoviExamController
    let document: NoviExamDocument
    @State private var choosingFiles = false
    @State private var pasteTitle = ""
    @State private var pasteText = ""
    private func binding<Value>(_ key: WritableKeyPath<NoviExamConfiguration, Value>) -> Binding<Value> {
        Binding(get: { document.configuration[keyPath: key] }, set: { model.configure(key, $0) })
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Create your test").font(.largeTitle.bold())
                configuration
                Divider()
                notebookSelection
                Divider()
                additionalMaterial
                sourceList
                if !document.notices.isEmpty { NoviExamNotices(notices: document.notices) }
                Text("Tap Generate Test when ready. Novi reads selected notebooks automatically and includes added files or pasted text. File imports are optional; original notebooks stay unchanged.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Generate Test") {
                    if !pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        model.paste(title: pasteTitle, text: pasteText)
                        pasteTitle = ""; pasteText = ""
                    }
                    model.prepare(store: store)
                }.buttonStyle(.borderedProminent)
                    .disabled(model.busy || (document.passages.isEmpty && document.selectedNotebookIDs.isEmpty && pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }.frame(maxWidth: 980, alignment: .leading).padding(28).frame(maxWidth: .infinity)
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.pdf, .plainText, .rtf, .image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): model.importFiles(urls)
            case .failure(let error): model.mutate(document.id) { $0.error = error.localizedDescription }
            }
        }
    }
    private var configuration: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("Test title", text: binding(\.title)).textFieldStyle(.roundedBorder)
            Toggle("Time limit", isOn: Binding(
                get: { document.configuration.durationMinutes != nil },
                set: { model.configure(\.durationMinutes, $0 ? 60 : nil) }))
            if document.configuration.durationMinutes != nil {
                HStack {
                    Text("Minutes")
                    TextField("Minutes", value: Binding(
                        get: { document.configuration.durationMinutes ?? 60 },
                        set: { model.configure(\.durationMinutes, max(1, min(1440, $0))) }), format: .number)
                        .keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                }
                Text("The timer pauses when you leave the test. When it reaches zero, your saved answers are submitted.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Academic level", selection: binding(\.level)) {
                ForEach(NoviExamLevel.allCases) { level in Text(level.rawValue).tag(level) }
            }.pickerStyle(.menu)
            if document.configuration.level == .custom {
                TextField("Describe your level (up to 160 characters)", text: binding(\.customLevel)).textFieldStyle(.roundedBorder)
            }
            TextField("Subject / course, e.g. AP Biology (optional)", text: binding(\.subject)).textFieldStyle(.roundedBorder)
            Picker("Question format", selection: binding(\.format)) {
                ForEach(NoviExamFormat.allCases) { format in Text(format.rawValue).tag(format) }
            }.pickerStyle(.segmented)
            if document.configuration.format != .multipleChoice {
                Picker("Written responses", selection: binding(\.writing)) {
                    ForEach(NoviExamWriting.allCases) { style in Text(style.rawValue).tag(style) }
                }.pickerStyle(.menu)
            }
            DisclosureGroup("Teacher instructions and marking rubric (optional)") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Instructions · up to 1,000 characters").font(.caption)
                    TextEditor(text: binding(\.instructions)).frame(minHeight: 100).border(Color.secondary.opacity(0.25))
                    Text("Written-answer rubric · up to 3,000 characters").font(.caption)
                    TextEditor(text: binding(\.rubric)).frame(minHeight: 140).border(Color.secondary.opacity(0.25))
                    Text("Supplied rubric weights apply to written questions. Multiple-choice questions are worth one mark each. Proposed rubric criteria are shown before you start.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 10)
            }
        }.disabled(model.busy)
    }
    private var notebookSelection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Notebooks").font(.title2.bold())
            Text("Select notebooks and tap Generate Test. You can also use added material alone.").foregroundStyle(.secondary)
            ForEach(store.notebooks) { notebook in
                Toggle(notebook.name, isOn: Binding(
                    get: { document.selectedNotebookIDs.contains(notebook.id) },
                    set: { _ in model.toggleNotebook(notebook.id) }))
                    .disabled(model.busy)
            }
            if !document.selectedNotebookIDs.isEmpty {
                Button("Preview Selected Notebook Material (optional)") { model.readNotebooks(store: store) }
                    .buttonStyle(.bordered).disabled(model.busy)
            }
        }
    }
    private var additionalMaterial: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add material (optional)").font(.title2.bold())
            Button("Choose Files", systemImage: "doc.badge.plus") { choosingFiles = true }
                .buttonStyle(.bordered).disabled(model.busy)
            Text("PDF, text, RTF and images · up to 50 MB per file. Export Word documents as PDF.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Paste study material") {
                VStack(spacing: 10) {
                    TextField("Source title", text: $pasteTitle).textFieldStyle(.roundedBorder)
                    TextEditor(text: $pasteText).frame(height: 180).border(Color.secondary.opacity(0.25))
                        .accessibilityLabel("Pasted study material")
                    Button("Add Pasted Material") {
                        model.paste(title: pasteTitle, text: pasteText); pasteTitle = ""; pasteText = ""
                    }.buttonStyle(.bordered).disabled(model.busy || pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(.top, 10)
            }
        }
    }
    private var sourceList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Included material").font(.title2.bold())
            NoviExamPaperLinksView(document: document)
            if document.sources.isEmpty { Text("No sources read yet.").foregroundStyle(.secondary) }
            ForEach(document.sources) { source in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        NavigationLink(value: NoviExamRoute.source(source.id)) {
                            VStack(alignment: .leading) {
                                Text(source.title).font(.headline)
                                Text("\(source.passages.count) readable excerpts · Preview source").font(.caption)
                            }
                        }
                        Spacer()
                        Button("Remove", role: .destructive) { model.removeSource(source.id) }.disabled(model.busy)
                    }
                    if source.notebookID == nil { NoviExamSourceOptions(model: model, document: document, source: source) }
                    if !source.notices.isEmpty { NoviExamNotices(notices: source.notices) }
                }.padding().background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

struct NoviExamPreparingView: View {
    @EnvironmentObject private var store: NoviStore
    @ObservedObject var model: NoviExamController
    let document: NoviExamDocument
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Preparing your test").font(.largeTitle.bold())
                Text("\(document.plannedPassageIDs.count)/\(document.passages.count) excerpts planned · \(document.questions.count) questions validated")
                Text("Questions and marking criteria are prepared before you begin. Preparation can be paused and resumed.")
                    .foregroundStyle(.secondary)
                if !model.busy {
                    Button("Resume Preparation") { model.prepare(store: store) }.buttonStyle(.borderedProminent)
                    Button("Return to Setup") { model.reviseSetup() }.buttonStyle(.bordered)
                }
                NoviExamPaperLinksView(document: document)
                NoviExamNotices(notices: document.notices)
            }.frame(maxWidth: 980, alignment: .leading).padding(28).frame(maxWidth: .infinity)
        }
    }
}

struct NoviExamReadyView: View {
    @ObservedObject var model: NoviExamController
    let document: NoviExamDocument
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Your test is ready").font(.largeTitle.bold())
                Text("\(document.questions.count) questions · \(document.total) marks").font(.title2)
                Text("\(document.configuration.level.rawValue) · \(document.configuration.subject)")
                Text("\(document.questions.filter { $0.kind == .multipleChoice }.count) multiple choice · \(document.questions.filter { $0.kind != .multipleChoice }.count) written")
                Text("All questions appear on one scrollable test page. The timer begins when you start, pauses while you are away, and stops on submission. A timed test submits automatically when its time runs out. Answers remain hidden until submission. Written marking includes a criterion breakdown.")
                    .foregroundStyle(.secondary)
                Text("Included sources").font(.headline)
                ForEach(document.sources) { source in
                    NavigationLink(source.title, value: NoviExamRoute.source(source.id))
                    if !source.notices.isEmpty { NoviExamNotices(notices: source.notices) }
                }
                if !document.suppliedCriteria.isEmpty {
                    Text("Your supplied rubric, as prepared").font(.headline)
                    ForEach(document.suppliedCriteria) { criterion in
                        Text("\(criterion.title): \(criterion.maximum) marks\n\(criterion.requirement)")
                    }
                    Text("If this interpretation differs from your teacher's rubric, return to setup before starting.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                NoviExamPaperLinksView(document: document)
                NoviExamNotices(notices: document.notices)
                Button("Start Test") { model.beginTest() }.buttonStyle(.borderedProminent)
                Button("Return to Setup") { model.reviseSetup() }.buttonStyle(.bordered)
            }.frame(maxWidth: 980, alignment: .leading).padding(28).frame(maxWidth: .infinity)
        }
    }
}

struct NoviExamNotices: View {
    let notices: [String]
    var body: some View {
        if !notices.isEmpty {
            DisclosureGroup("Source / preparation notes (\(notices.count))") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(notices.enumerated()), id: \.offset) { item in
                        Text(item.element).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.top, 8)
            }
        }
    }
}
struct NoviExamSourceView: View {
    let source: NoviExamSource
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                Text(source.title).font(.title.bold())
                NoviExamNotices(notices: source.notices)
                ForEach(source.passages) { passage in
                    Text(passage.label).font(.headline)
                    Text(passage.text).textSelection(.enabled)
                    Divider()
                }
            }.frame(maxWidth: 980, alignment: .leading).padding(28).frame(maxWidth: .infinity)
        }.navigationTitle("Source Preview")
    }
}
