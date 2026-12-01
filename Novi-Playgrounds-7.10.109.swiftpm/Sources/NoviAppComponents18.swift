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

struct TrashView: View {
    @EnvironmentObject var store: NoviStore
    @ObservedObject private var typedDocuments = NoviTypedDocumentStore.shared
    @State private var pendingPermanentDelete: NoviNotebook?
    @State private var trashedLessons: [SavedLesson] = SavedLessonLibrary.loadTrash()
    @State private var pendingLessonDelete: SavedLesson?
    @State private var pendingDocumentDelete: NoviTypedDocument?

    private var notebookDeletePresented: Binding<Bool> {
        Binding(
            get: { pendingPermanentDelete != nil },
            set: { if !$0 { pendingPermanentDelete = nil } }
        )
    }

    private var lessonDeletePresented: Binding<Bool> {
        Binding(
            get: { pendingLessonDelete != nil },
            set: { if !$0 { pendingLessonDelete = nil } }
        )
    }

    private var documentDeletePresented: Binding<Bool> {
        Binding(
            get: { pendingDocumentDelete != nil },
            set: { if !$0 { pendingDocumentDelete = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                if store.trashed.isEmpty && trashedLessons.isEmpty && typedDocuments.trashed.isEmpty {
                    ContentUnavailableView(
                        "Trash is empty",
                        systemImage: "trash.slash.fill",
                        description: Text(
                            "Deleted notebooks and lessons stay here until you restore or permanently delete them."
                        )
                    )
                } else {
                    notebookSection
                    documentSection
                    lessonSection
                }
            }
            .navigationTitle("Trash")
            .onAppear(perform: reloadLessons)
            .confirmationDialog(
                "Permanently delete this notebook?",
                isPresented: notebookDeletePresented,
                titleVisibility: .visible,
                actions: notebookDeleteActions,
                message: notebookDeleteMessage
            )
            .confirmationDialog(
                "Permanently delete this lesson?",
                isPresented: lessonDeletePresented,
                titleVisibility: .visible,
                actions: lessonDeleteActions,
                message: lessonDeleteMessage
            )
            .confirmationDialog(
                "Permanently delete this typed document?",
                isPresented: documentDeletePresented,
                titleVisibility: .visible,
                actions: documentDeleteActions,
                message: { Text("This cannot be undone. The typed document and its embedded images will be removed from this iPad.") }
            )
        }
    }

    @ViewBuilder
    private var notebookSection: some View {
        if !store.trashed.isEmpty {
            Section("Notebooks") {
                ForEach(store.trashed) { book in
                    TrashNotebookRow(
                        book: book,
                        restore: { store.restore(book.id) },
                        deletePermanently: { pendingPermanentDelete = book }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var documentSection: some View {
        if !typedDocuments.trashed.isEmpty {
            Section("Typed Documents") {
                ForEach(typedDocuments.trashed) { document in
                    TrashTypedDocumentRow(
                        document: document,
                        restore: { typedDocuments.restore(document.id) },
                        deletePermanently: { pendingDocumentDelete = document }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var lessonSection: some View {
        if !trashedLessons.isEmpty {
            Section("Lessons") {
                ForEach(trashedLessons) { lesson in
                    TrashLessonRow(
                        lesson: lesson,
                        restore: {
                            SavedLessonLibrary.restore(lesson.id)
                            reloadLessons()
                        },
                        deletePermanently: { pendingLessonDelete = lesson }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func notebookDeleteActions() -> some View {
        Button("Yes, Delete Permanently", role: .destructive) {
            if let book = pendingPermanentDelete {
                store.deletePermanently(book.id)
            }
            pendingPermanentDelete = nil
        }
        Button("No, Keep It", role: .cancel) {
            pendingPermanentDelete = nil
        }
    }

    @ViewBuilder
    private func notebookDeleteMessage() -> some View {
        Text(
            "This cannot be undone. The notebook, saved flashcards, and lecture audio belonging to it will be removed from this iPad."
        )
    }

    @ViewBuilder
    private func lessonDeleteActions() -> some View {
        Button("Yes, Delete Permanently", role: .destructive) {
            if let lesson = pendingLessonDelete {
                SavedLessonLibrary.deletePermanently(lesson.id)
            }
            pendingLessonDelete = nil
            reloadLessons()
        }
        Button("No, Keep It", role: .cancel) {
            pendingLessonDelete = nil
        }
    }

    @ViewBuilder
    private func lessonDeleteMessage() -> some View {
        Text(
            "This cannot be undone. The lesson and any imported presentation file belonging to it will be removed from this iPad."
        )
    }

    @ViewBuilder
    private func documentDeleteActions() -> some View {
        Button("Yes, Delete Permanently", role: .destructive) {
            if let document = pendingDocumentDelete {
                typedDocuments.deletePermanently(document.id)
            }
            pendingDocumentDelete = nil
        }
        Button("No, Keep It", role: .cancel) {
            pendingDocumentDelete = nil
        }
    }

    private func reloadLessons() {
        trashedLessons = SavedLessonLibrary.loadTrash()
    }
}

struct AppearanceView: View {
    @AppStorage("novi.safe.appearance") private var appearance = "Light"

    var body: some View {
        NavigationStack {
            Form {
                Picker("Appearance", selection: $appearance) {
                    Text("Light").tag("Light")
                    Text("Dark").tag("Dark")
                }
                .pickerStyle(.segmented)
            }
            .navigationTitle("Appearance")
            .onAppear {
                if appearance != "Light" && appearance != "Dark" {
                    appearance = "Light"
                }
            }
        }
    }
}

struct NoviQuickStartGuideView: View {
    private struct GuidePage: Identifiable {
        let id: Int
        let eyebrow: String
        let title: String
        let subtitle: String
        let symbol: String
        let points: [(String, String)]
    }

    private let pages: [GuidePage] = [
        GuidePage(
            id: 0,
            eyebrow: "START HERE",
            title: "Your work lives in the Library",
            subtitle: "Keep notebooks, whiteboards, typed documents, folders, and saved courses together without forcing them into one format.",
            symbol: "square.grid.2x2.fill",
            points: [
                ("Organise", "Move work into folders and mark important items as Favorites."),
                ("Choose the right surface", "Use notebooks for pages, Whiteboard for open space, and Typed Documents for structured writing."),
                ("Covers", "Use a clean automatic cover, a style, or your own image.")
            ]
        ),
        GuidePage(
            id: 1,
            eyebrow: "WRITE",
            title: "Write naturally with Apple Pencil",
            subtitle: "Novi uses native PencilKit for the handwriting path, so the stroke stays under the Pencil with native palm rejection and selection tools.",
            symbol: "pencil.tip.crop.circle.fill",
            points: [
                ("Pen first", "Choose Pen and write directly on the page."),
                ("Navigate with fingers", "Pan and zoom without changing the writing engine."),
                ("Edit ink", "Use eraser, lasso, undo, and redo without converting handwriting into an image.")
            ]
        ),
        GuidePage(
            id: 2,
            eyebrow: "BUILD THE PAGE",
            title: "Mix notes, images, and Visuals",
            subtitle: "A page can hold handwriting and visual material together, so a diagram can stay underneath your annotations instead of living in a separate mode.",
            symbol: "photo.on.rectangle.angled",
            points: [
                ("Paste images", "Add a reference image and continue writing around or over it."),
                ("Generate Visual", "Ask Novi for a useful visual when the notebook has a real topic to work from."),
                ("Keep control", "Move, resize, crop, and manage visual objects independently from your ink.")
            ]
        ),
        GuidePage(
            id: 3,
            eyebrow: "LECTURES",
            title: "Record only when you want to",
            subtitle: "Lecture tools sit beside the notebook. Recording, transcript, questions, and conclusions remain attached to the notebook instead of replacing your notes.",
            symbol: "waveform.circle.fill",
            points: [
                ("Record", "Start a lecture recording from the notebook toolbar."),
                ("Question for Lecturer", "Novi uses actual lecture or notebook context. If there is nothing there, it tells you instead of inventing a topic."),
                ("Review later", "Open saved lecture material from the same notebook.")
            ]
        ),
        GuidePage(
            id: 4,
            eyebrow: "STUDY",
            title: "Turn your own material into study tools",
            subtitle: "Teacher and Study read the notebook before answering. Blank notebooks stay blank until you add notes or describe what you want.",
            symbol: "brain.head.profile.fill",
            points: [
                ("Teacher", "Ask a question and keep the answer grounded in your notebook."),
                ("Flashcards", "Build active-recall cards from material that is actually present."),
                ("Practice", "Work one question at a time instead of generating unrelated filler.")
            ]
        ),
        GuidePage(
            id: 5,
            eyebrow: "COURSES",
            title: "Use Course Finder when you need outside material",
            subtitle: "Course Finder is separate from notebook context: search providers, save promising courses, and return to them without losing your session.",
            symbol: "safari.fill",
            points: [
                ("Search", "Describe the course you need and narrow the providers or filters."),
                ("Save", "Bookmark a course and add a personal note or progress status."),
                ("Return", "Saved Course opens immediately while its stored data loads in the background.")
            ]
        )
    ]

    @State private var selection = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    HStack(spacing: 10) {
                        NoviLogo(size: 34)
                        Text("NOVI GUIDE")
                            .font(.system(size: 15, weight: .black, design: .rounded))
                            .tracking(1.7)
                    }
                    Spacer()
                    Text("\(selection + 1) / \(pages.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Button("Done") { dismiss() }
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 14)

                TabView(selection: $selection) {
                    ForEach(pages) { page in
                        guidePage(page)
                            .tag(page.id)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 20)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                HStack(spacing: 8) {
                    ForEach(pages) { page in
                        Capsule()
                            .fill(page.id == selection ? Color.blue : Color.secondary.opacity(0.22))
                            .frame(width: page.id == selection ? 30 : 8, height: 8)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: selection)
                .padding(.bottom, 20)
            }
        }
        .navigationBarBackButtonHidden(true)
    }

    private func guidePage(_ page: GuidePage) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            Spacer(minLength: 10)
            Text(page.eyebrow)
                .font(.caption.bold())
                .tracking(1.5)
                .foregroundStyle(.blue)

            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(page.title)
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(page.subtitle)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                ZStack {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .fill(Color.blue.opacity(0.10))
                    Image(systemName: page.symbol)
                        .font(.system(size: 48, weight: .semibold))
                        .foregroundStyle(.blue)
                }
                .frame(width: 132, height: 132)
            }

            VStack(spacing: 12) {
                ForEach(Array(page.points.enumerated()), id: \.offset) { index, point in
                    HStack(alignment: .top, spacing: 14) {
                        Text("\(index + 1)")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Color.blue, in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(point.0).font(.headline)
                            Text(point.1).font(.body).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
            Spacer()
        }
        .frame(maxWidth: 850, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

struct HelpView: View {
    var body: some View {
        NavigationStack {
            Form {
                Section("Guide") {
                    NavigationLink("Novi Guide") { NoviQuickStartGuideView() }
                    NavigationLink("Drawing tools & writing response") { NoviDrawingToolsHelpView() }
                }
                Section("Help & Feedback") { Link("ethaninbar@icloud.com", destination: URL(string: "mailto:ethaninbar@icloud.com")!) }
                Section("Native Pencil") { Text("Novi uses Apple's PencilKit for handwriting and palm rejection.") }
                Section("Pages") { Text("Swipe left to turn pages; release halfway to snap back. Turning past the final page adds a new one with the same template.") }
            }
            .navigationTitle("Help & Feedback")
        }
    }
}

struct NoviDrawingToolsHelpView: View {
    var body: some View {
        Form {
            Section("Write & draw") {
                explanation("Pen", symbol: "pencil.tip", text: "Write notes or draw in ink. Ballpoint gives an even line; Pressure Pen responds to Pencil pressure; Fountain Pen gives a calligraphy edge.")
                explanation("Pencil", symbol: "pencil", text: "Choose Pencil for a softer, textured drawing style.")
                explanation("Highlighter", symbol: "highlighter", text: "Add translucent colour to emphasise notes or mark an area without hiding everything underneath.")
            }
            Section("Colour & thickness") {
                explanation("Adjust your tool", symbol: "slider.horizontal.3", text: "Tap the selected pen, pencil or highlighter again, or tap the colour circle, to open its settings. Choose a colour and adjust Thickness for finer or broader strokes.")
            }
            Section("Erase & select") {
                explanation("Eraser (rubber)", symbol: "eraser", text: "Tap Eraser again to open settings. Pixel removes just the part you touch and lets you change the eraser size. Stroke removes an entire stroke when you touch it.")
                explanation("Lasso", symbol: "lasso", text: "Draw around handwriting to select it, then use the selection controls to move or edit it. Image objects have their own controls.")
                explanation("Undo & redo", symbol: "arrow.uturn.backward", text: "Undo reverses your last drawing edit. Redo restores an edit you just undid.")
            }
            Section("Lines & gestures") {
                explanation("Draw & Hold", symbol: "line.diagonal", text: "Enable Draw & Hold in tool settings. Draw a line, circle, ellipse, rectangle or upright triangle in one stroke. Hold still until you feel a tap, then lift to keep the clean shape. Works on notebook pages, imported documents and whiteboards.")
                explanation("Finger drawing", symbol: "hand.draw", text: "Draw with finger is optional in tool settings. Leave it off when you want fingers for navigation and Apple Pencil for writing.")
                explanation("Palm rejection", symbol: "hand.raised", text: "Apple Pencil writing uses PencilKit palm rejection, so you can rest your hand on the screen while writing.")
            }
            Section("Writing response (latency)") {
                explanation("What latency means", symbol: "pencil.tip.crop.circle", text: "Latency is the small delay between moving your Pencil and seeing the ink. Lower latency makes writing feel more immediate. Novi uses native PencilKit for Apple Pencil strokes.")
                explanation("If writing feels delayed", symbol: "clock", text: "Try a blank page to see whether the delay is specific to a busy page. Pause other demanding tasks and reopen the notebook. Latency is a description of response time, not a separate setting in this toolbar.")
            }
        }
        .navigationTitle("Drawing tools")
    }

    private func explanation(_ title: String, symbol: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.headline)
            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
    }
}

struct SettingsView: View {
    @AppStorage("novi.safe.signedIn") private var signedIn = true
    @AppStorage("novi.safe.onboarded.v765") private var onboarded = true
    @AppStorage("novi.safe.name") private var name = ""
    @AppStorage("novi.safe.email") private var email = ""
    @State private var checkingAI = false
    @State private var aiTestResult = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    LabeledContent("Name", value: name)
                    LabeledContent("Email", value: email)
                }

                Section("Novi AI") {
                    HStack {
                        Label(
                            NoviAI.isAvailable ? "Ready" : "Unavailable",
                            systemImage: NoviAI.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(NoviAI.isAvailable ? .green : .orange)
                        Spacer()
                        if checkingAI { ProgressView() }
                    }

                    Text(NoviAI.availabilityDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if NoviAI.isAvailable {
                        Button("Test Novi AI") { testAppleAI() }
                            .disabled(checkingAI)
                    } else {
                        Text("Open iPad Settings → Apple Intelligence & Siri, enable Apple Intelligence, and allow any model download to finish.")
                            .font(.caption)
                    }

                    if !aiTestResult.isEmpty {
                        Text(aiTestResult)
                            .font(.caption)
                            .foregroundStyle(aiTestResult.hasPrefix("Ready") ? .green : .secondary)
                    }

                    Text("Novi uses Apple Intelligence on supported devices and OpenAI through Novi’s secure cloud service. Cloud requests send the relevant study content for processing. Handwriting recognition uses Vision; lecture transcription uses Apple speech services. You do not need to enter an API key.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Novi") {
                    LabeledContent("Version", value: "7.10.109")
                    LabeledContent("Writing", value: "Native PencilKit")
                    LabeledContent("AI", value: NoviAI.textModel)
                    LabeledContent("Handwriting", value: NoviAI.handwritingModel)
                    LabeledContent("Lecture transcription", value: NoviAI.transcriptionModel)
                }

                Section {
                    Button("Show onboarding again") {
                        onboarded = false
                        Task { @MainActor in
                            await NoviHostedAuthClient.shared.setQuestionnaireCompleted(false)
                        }
                    }
                    Button(role: .destructive) {
                        Task { @MainActor in
                            await NoviHostedAuthClient.shared.signOut()
                            signedIn = false
                        }
                    } label: {
                        Label("Log out", systemImage: "rectangle.portrait.and.arrow.right")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .contentShape(Rectangle())
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }

    private func testAppleAI() {
        guard !checkingAI else { return }
        checkingAI = true
        aiTestResult = "Testing Novi AI…"
        Task { @MainActor in
            do {
                let result = try await NoviAI.testConnection()
                aiTestResult = result == "Ready" ? "Ready — Novi AI is responding." : "Ready — received: \(result)"
            } catch {
                aiTestResult = "AI test failed: \(error.localizedDescription)"
            }
            checkingAI = false
        }
    }
}

@MainActor
struct NoviPDFExporter {
    static func export(fileName: String, notebooks: [NoviNotebook]) throws -> URL {
        if !notebooks.isEmpty && notebooks.allSatisfy({ $0.effectiveKind == .notebook }) {
            return try NoviNotebookPDF.export(name: fileName, notebooks: notebooks)
        }
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: rect)
        let data = renderer.pdfData { ctx in
            if notebooks.isEmpty {
                ctx.beginPage()
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 20), .foregroundColor: UIColor.darkGray]
                NSString(string: fileName).draw(at: CGPoint(x: 28, y: 32), withAttributes: attrs)
                NSString(string: "This Novi file is empty.").draw(at: CGPoint(x: 28, y: 70), withAttributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.gray])
            } else {
                for notebook in notebooks {
                    for page in notebook.pages {
                        ctx.beginPage()
                        UIColor(red: 1, green: 0.995, blue: 0.975, alpha: 1).setFill(); UIRectFill(rect)
                        NSString(string: notebook.name).draw(at: CGPoint(x: 22, y: 14), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 8), .foregroundColor: UIColor.gray])
                        if let imageData = page.aiNoteImageData,
                           let image = UIImage(data: imageData) {
                            let target = AVMakeRect(
                                aspectRatio: image.size,
                                insideRect: rect.insetBy(dx: 18, dy: 28)
                            )
                            image.draw(in: target)
                        } else if let aiNote = page.aiNote {
                            let image = NoviAINoteRenderer.image(note: aiNote)
                            let target = AVMakeRect(aspectRatio: image.size, insideRect: rect.insetBy(dx: 18, dy: 28))
                            image.draw(in: target)
                        }
                        if let drawing = try? PKDrawing(data: page.drawingData), !drawing.bounds.isEmpty {
                            let image = drawing.image(from: drawing.bounds, scale: 2)
                            let target = AVMakeRect(aspectRatio: image.size, insideRect: rect.insetBy(dx: 18, dy: 28))
                            image.draw(in: target)
                        }

                        if let visuals = page.pageVisuals {
                            let pageSize = notebook.canvasSize
                            let sx = rect.width / max(pageSize.width, 1)
                            let sy = rect.height / max(pageSize.height, 1)

                            for visual in visuals {
                                guard let image = UIImage(data: visual.imageData) else { continue }
                                let frame = visual.frame
                                let target = CGRect(
                                    x: frame.minX * sx,
                                    y: frame.minY * sy,
                                    width: frame.width * sx,
                                    height: frame.height * sy
                                )
                                image.draw(in: target)
                            }
                        }
                    }
                }
            }
        }
        let safe = fileName.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).pdf")
        try data.write(to: url, options: .atomic)
        return url
    }

    static func export(notebook: NoviNotebook) throws -> URL {
        if notebook.effectiveKind == .notebook {
            return try NoviNotebookPDF.export(name: notebook.name, notebooks: [notebook])
        }
        let rect: CGRect
        if notebook.effectiveOrientation == .landscape {
            rect = CGRect(x: 0, y: 0, width: 792, height: 612)
        } else {
            rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        }
        let renderer = UIGraphicsPDFRenderer(bounds: rect)
        let data = renderer.pdfData { ctx in
            for page in notebook.pages {
                ctx.beginPage()
                UIColor(red: 1, green: 0.995, blue: 0.975, alpha: 1).setFill(); UIRectFill(rect)
                if let imageData = page.aiNoteImageData,
                   let image = UIImage(data: imageData) {
                    let target = AVMakeRect(
                        aspectRatio: image.size,
                        insideRect: rect.insetBy(dx: 18, dy: 18)
                    )
                    image.draw(in: target)
                } else if let aiNote = page.aiNote {
                    let image = NoviAINoteRenderer.image(note: aiNote)
                    let target = AVMakeRect(aspectRatio: image.size, insideRect: rect.insetBy(dx: 18, dy: 18))
                    image.draw(in: target)
                }
                if let drawing = try? PKDrawing(data: page.drawingData), !drawing.bounds.isEmpty {
                    let image = drawing.image(from: drawing.bounds, scale: 2)
                    let target = AVMakeRect(aspectRatio: image.size, insideRect: rect.insetBy(dx: 18, dy: 18))
                    image.draw(in: target)
                }

                if let visuals = page.pageVisuals {
                    let pageSize = notebook.canvasSize
                    let sx = rect.width / max(pageSize.width, 1)
                    let sy = rect.height / max(pageSize.height, 1)

                    for visual in visuals {
                        guard let image = UIImage(data: visual.imageData) else { continue }
                        let frame = visual.frame
                        let target = CGRect(
                            x: frame.minX * sx,
                            y: frame.minY * sy,
                            width: frame.width * sx,
                            height: frame.height * sy
                        )
                        image.draw(in: target)
                    }
                }

                if !page.notes.isEmpty {
                    let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor.darkGray]
                    NSString(string: page.notes).draw(in: CGRect(x: 24, y: 740, width: 564, height: 40), withAttributes: attrs)
                }
            }
        }
        let safe = notebook.name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).pdf")
        try data.write(to: url, options: .atomic)
        return url
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}
