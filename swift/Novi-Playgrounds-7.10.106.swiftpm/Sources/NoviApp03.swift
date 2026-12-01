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

private struct NoviLoginCompletionTransition: View {
    @State private var animate = false

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
                .opacity(animate ? 0.96 : 0.08)
                .ignoresSafeArea()

            Circle()
                .stroke(Color.blue.opacity(0.16), lineWidth: 2)
                .frame(width: 116, height: 116)
                .scaleEffect(animate ? 4.6 : 0.35)
                .opacity(animate ? 0 : 1)

            Circle()
                .stroke(Color(red: 0.69, green: 0.84, blue: 0.74).opacity(0.22), lineWidth: 2)
                .frame(width: 92, height: 92)
                .scaleEffect(animate ? 3.8 : 0.3)
                .opacity(animate ? 0 : 1)
                .animation(.easeOut(duration: 0.85).delay(0.08), value: animate)

            VStack(spacing: 13) {
                ZStack {
                    Circle()
                        .fill(Color.blue.opacity(0.08))
                        .frame(width: 104, height: 104)
                        .scaleEffect(animate ? 1 : 0.55)

                    NoviLogo(size: 66)
                        .scaleEffect(animate ? 1 : 0.68)
                        .rotationEffect(.degrees(animate ? 0 : -8))
                }

                Text("You’re signed in.")
                    .font(.system(size: 23, weight: .bold, design: .rounded))
                    .opacity(animate ? 1 : 0)
                    .offset(y: animate ? 0 : 8)
            }
            .scaleEffect(animate ? 1 : 0.82)
            .opacity(animate ? 1 : 0)
        }
        .onAppear {
            withAnimation(.spring(response: 0.58, dampingFraction: 0.72)) {
                animate = true
            }
        }
    }
}

struct OnboardingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingIntroduction = true
    @State private var step = 0
    @State private var selections: [Int: Set<String>] = [:]
    @State private var isCompleting = false
    let complete: () -> Void

    private let steps: [(String, [String])] = [
        ("WHO ARE YOU?", ["Middle school student", "High school student", "University student", "Professional", "Independent learner", "Other"]),
        ("WHAT ARE YOU USING NOVI FOR?", ["Taking notes", "Classes & lectures", "Courses", "Exam preparation", "Self-learning", "Teaching", "General organisation"]),
        ("WHAT MATERIALS DO YOU NORMALLY STUDY WITH?", ["Handwritten notes", "Typed notes", "PDFs and worksheets", "Presentations", "Lecture recordings", "Images or diagrams"]),
        ("WHAT WOULD YOU LIKE NOVI TO HELP WITH?", ["Understanding", "Remembering", "Preparing for tests", "Better notes", "Staying organised"])
    ]

    private var multiSelect: Bool { step > 0 }

    var body: some View {
        ZStack {
            if showingIntroduction {
                introduction
                    .transition(.opacity)
            } else if isCompleting {
                NoviOnboardingCompletionTransition()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        guard !Task.isCancelled else { return }
                        complete()
                    }
                .transition(.opacity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 14) {
                        NoviLogo(size: 58)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("NOVI").font(.system(size: 28, weight: .black, design: .rounded)).tracking(2)
                            Text("Learn from everything.").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
    
                    HStack(spacing: 7) {
                        ForEach(0..<steps.count, id: \.self) { index in
                            Capsule().fill(index <= step ? Color.primary : Color.secondary.opacity(0.22)).frame(height: 3)
                        }
                    }
                    .frame(maxWidth: 300)
                    .padding(.top, 44)
    
                    Spacer(minLength: 34)
                    Text(steps[step].0).font(.caption.bold()).tracking(1.3).padding(.bottom, 20)
    
                    FlowChoiceView(options: steps[step].1, selected: selections[step] ?? [], multiSelect: multiSelect) { option in
                        var set = selections[step] ?? []
                        if multiSelect {
                            if set.contains(option) { set.remove(option) } else { set.insert(option) }
                        } else {
                            set = [option]
                        }
                        selections[step] = set
                    }
    
                    Spacer()
                    Button(step == steps.count - 1 ? (isCompleting ? "Opening Library…" : "Start using Novi") : "Continue") {
                        if step == steps.count - 1 {
                            finishOnboarding()
                        } else {
                            withAnimation(.easeInOut(duration: 0.22)) { step += 1 }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .disabled((selections[step] ?? []).isEmpty || isCompleting)
                }
                .padding(36)
                .frame(maxWidth: 820, maxHeight: .infinity, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .scaleEffect(isCompleting ? 0.988 : 1)
                .opacity(isCompleting ? 0.94 : 1)
                .animation(.easeInOut(duration: 0.24), value: isCompleting)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.15 : 0.45), value: showingIntroduction)
        .animation(.easeInOut(duration: reduceMotion ? 0.15 : 0.45), value: isCompleting)
    }

    private var introduction: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 24)
            NoviLogo(size: 92)
            Text("Let’s make Novi yours.")
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
            Text("A few quick questions will help Novi understand how you learn.")
                .font(.system(size: 19, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
            Spacer(minLength: 24)
        }
        .padding(36)
        .frame(maxWidth: 820, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
        .task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: reduceMotion ? 0.15 : 0.45)) {
                showingIntroduction = false
            }
        }
    }

    private func finishOnboarding() {
        guard !isCompleting else { return }
        let identity = selections[0]?.first ?? "Other"
        let useCases = selections[1] ?? []
        let materials = selections[2] ?? []
        let helpGoals = selections[3] ?? []

        NoviPreferenceBridge.persistOnboarding(
            identity: identity,
            useCases: useCases,
            materials: materials,
            helpGoals: helpGoals
        )
        withAnimation(.easeInOut(duration: 0.22)) { isCompleting = true }
    }
}

private struct NoviOnboardingCompletionTransition: View {
    @State private var animate = false
    @State private var sweep = false

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
                .opacity(animate ? 0.98 : 0.06)
                .ignoresSafeArea()

            Capsule()
                .fill(
                    LinearGradient(
                        colors: [Color.clear, Color.blue.opacity(0.14), Color.clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 360, height: 42)
                .rotationEffect(.degrees(-13))
                .offset(x: sweep ? 250 : -280, y: -34)
                .blur(radius: 8)
                .opacity(animate ? 1 : 0)
                .animation(.easeInOut(duration: 0.9), value: sweep)

            Capsule()
                .fill(
                    LinearGradient(
                        colors: [Color.clear, Color(red: 0.71, green: 0.87, blue: 0.77).opacity(0.18), Color.clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 300, height: 34)
                .rotationEffect(.degrees(11))
                .offset(x: sweep ? -220 : 250, y: 48)
                .blur(radius: 9)
                .opacity(animate ? 1 : 0)
                .animation(.easeInOut(duration: 1.0).delay(0.04), value: sweep)

            VStack(spacing: 14) {
                NoviLogo(size: 72)
                    .scaleEffect(animate ? 1 : 0.58)
                    .rotationEffect(.degrees(animate ? 0 : -10))

                Text("Ready to start")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .opacity(animate ? 1 : 0)
                    .offset(y: animate ? 0 : 8)

                Text("Everything starts here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .opacity(animate ? 1 : 0)
            }
            .scaleEffect(animate ? 1 : 0.84)
            .opacity(animate ? 1 : 0)
        }
        .onAppear {
            withAnimation(.spring(response: 0.58, dampingFraction: 0.74)) { animate = true }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 180_000_000)
                sweep = true
            }
        }
    }
}

struct FlowChoiceView: View {
    let options: [String]
    let selected: Set<String>
    let multiSelect: Bool
    let tap: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], alignment: .leading, spacing: 10) {
            ForEach(options, id: \.self) { option in
                Button { tap(option) } label: {
                    HStack {
                        Text(option).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 8)
                        if selected.contains(option) { Image(systemName: "checkmark") }
                    }
                    .padding(.horizontal, 16).frame(minHeight: 48)
                    .frame(maxWidth: .infinity)
                    .background(selected.contains(option) ? Color.primary : Color(uiColor: .secondarySystemBackground))
                    .foregroundStyle(selected.contains(option) ? Color(uiColor: .systemBackground) : Color.primary)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.secondary.opacity(0.18)))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Library / Navigation

enum SidebarItem: String, CaseIterable, Identifiable {
    case profile = "Profile"
    case library = "Library"
    case courseFinder = "Course Finder"
    case favorites = "Favorites"
    case trash = "Trash"
    case appearance = "Appearance"
    case usage = "Usage"
    case settings = "Settings"

    static var mainItems: [SidebarItem] {
        [.profile, .library, .courseFinder, .favorites, .trash, .appearance, .usage]
    }

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .profile: return "person.crop.circle.fill"
        case .library: return "books.vertical.fill"
        case .courseFinder: return "graduationcap.fill"
        case .favorites: return "star.fill"
        case .trash: return "trash.slash.fill"
        case .appearance: return "circle.lefthalf.filled"
        case .usage: return "chart.bar.xaxis"
        case .settings: return "gearshape.fill"
        }
    }
}



// MARK: - Lesson generation

enum LessonGeneratorKind: String, CaseIterable, Identifiable, Codable {
    case completeLesson = "Generate Lesson"
    case presentation = "Import Presentation"
    case video = "Find Video Lesson"
    // Retained only so old saved data can still decode safely. It is intentionally
    // excluded from allCases and every normal Novi UI surface.
    case lectureScript = "Lecture Script"

    static var allCases: [LessonGeneratorKind] {
        [.completeLesson, .presentation, .video]
    }

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .completeLesson: return "person.wave.2.fill"
        case .presentation: return "rectangle.on.rectangle.angled"
        case .video: return "play.rectangle.fill"
        case .lectureScript: return "text.document"
        }
    }
    var subtitle: String {
        switch self {
        case .completeLesson: return "Find a real teaching deck online when possible, then build the lesson, video, and recap around it."
        case .presentation: return "Import a PDF presentation and present it with temporary annotation tools."
        case .video: return "Find a real educational video on YouTube for your lesson topic."
        case .lectureScript: return "Create a natural interactive teaching script with questions, examples, pacing, and recap."
        }
    }
}

struct SavedLesson: Identifiable, Codable {
    var id = UUID()
    var title: String
    var kind: LessonGeneratorKind
    var audience: String
    var duration: String
    var rawContent: String
    var createdAt = Date()
    // Optional for backwards-compatible decoding of lessons saved before Favorites existed.
    var isFavorite: Bool? = nil
    // Lessons are first-class Library items and may live at the root or in any Folder.
    var folderID: UUID? = nil
    var coverStyle: String? = nil
    var coverImageBase64: String? = nil

    var favoriteValue: Bool { isFavorite ?? false }
}

enum SavedLessonLibrary {
    static let key = "novi.teacher.savedLessons.v1"
    static let trashKey = "novi.teacher.trashedLessons.v1"

    static func load() -> [SavedLesson] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode([SavedLesson].self, from: data) else { return [] }
        return value.sorted { $0.createdAt > $1.createdAt }
    }

    static func loadTrash() -> [SavedLesson] {
        guard let data = UserDefaults.standard.data(forKey: trashKey),
              let value = try? JSONDecoder().decode([SavedLesson].self, from: data) else { return [] }
        return value.sorted { $0.createdAt > $1.createdAt }
    }

    private static func write(_ lessons: [SavedLesson], key: String) {
        if let data = try? JSONEncoder().encode(lessons) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func contains(_ id: UUID) -> Bool {
        load().contains { $0.id == id }
    }

    static func save(_ lesson: SavedLesson) {
        var all = load()
        let existed = all.contains { $0.id == lesson.id }
        all.removeAll { $0.id == lesson.id }
        all.insert(lesson, at: 0)
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
        if !existed {
            NoviLibraryPlacementStore.record(
                NoviLibraryDragPayload(kind: .lesson, id: lesson.id),
                parentID: lesson.folderID
            )
        }
    }

    static func move(_ lessonID: UUID, to folderID: UUID?) {
        var all = load()
        guard let index = all.firstIndex(where: { $0.id == lessonID }) else { return }
        all[index].folderID = folderID
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
        NoviLibraryPlacementStore.record(
            NoviLibraryDragPayload(kind: .lesson, id: lessonID),
            parentID: folderID
        )
    }

    static func updateCover(_ lessonID: UUID, style: String?, imageBase64: String?) {
        var all = load()
        guard let index = all.firstIndex(where: { $0.id == lessonID }) else { return }
        all[index].coverStyle = style
        all[index].coverImageBase64 = imageBase64
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func rename(_ lessonID: UUID, to rawTitle: String) {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        var all = load()
        guard let index = all.firstIndex(where: { $0.id == lessonID }) else { return }
        all[index].title = title
        write(all, key: key)
    }

    static func toggleFavorite(_ lessonID: UUID) {
        var all = load()
        guard let index = all.firstIndex(where: { $0.id == lessonID }) else { return }
        all[index].isFavorite = !all[index].favoriteValue
        write(all, key: key)
    }

    static func moveToTrash(_ lessonID: UUID) {
        var all = load()
        guard let lesson = all.first(where: { $0.id == lessonID }) else { return }
        all.removeAll { $0.id == lessonID }
        var trash = loadTrash()
        trash.removeAll { $0.id == lessonID }
        trash.insert(lesson, at: 0)
        write(all, key: key)
        write(trash, key: trashKey)
    }

    static func restore(_ lessonID: UUID) {
        var trash = loadTrash()
        guard let lesson = trash.first(where: { $0.id == lessonID }) else { return }
        trash.removeAll { $0.id == lessonID }
        var all = load()
        all.removeAll { $0.id == lessonID }
        all.insert(lesson, at: 0)
        write(trash, key: trashKey)
        write(all, key: key)
    }

    static func deletePermanently(_ lessonID: UUID) {
        var trash = loadTrash()
        guard let lesson = trash.first(where: { $0.id == lessonID }) else { return }

        // Imported presentation PDFs belong to the lesson and are deleted only here,
        // never when the lesson is merely moved to Trash.
        if let url = ImportedPresentationStore.url(from: lesson.rawContent) {
            try? FileManager.default.removeItem(at: url)
        }

        trash.removeAll { $0.id == lessonID }
        write(trash, key: trashKey)
    }

    // Compatibility for any legacy call site: "delete" now means safe Trash, not destruction.
    static func delete(_ lessonID: UUID) {
        moveToTrash(lessonID)
    }

    static func lessons(in folderID: UUID?) -> [SavedLesson] {
        load().filter { $0.folderID == folderID }
    }
}

struct LessonSlide: Identifiable {
    let id = UUID()
    var title: String
    var bullets: [String]
    var notes: String
    var visual: String
}

struct LessonScene: Identifiable {
    let id = UUID()
    var title: String
    var visual: String
    var onScreen: String
    var narration: String
}




enum ImportedPresentationStore {
    static let prefix = "NOVI_IMPORTED_PDF:"

    static var directory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("NoviImportedPresentations", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func importPDF(from sourceURL: URL) throws -> String {
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let destinationName = UUID().uuidString + ".pdf"
        let destination = directory.appendingPathComponent(destinationName)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return prefix + destinationName
    }

    static func url(from rawContent: String) -> URL? {
        guard rawContent.hasPrefix(prefix) else { return nil }
        let name = String(rawContent.dropFirst(prefix.count))
        guard !name.isEmpty else { return nil }
        return directory.appendingPathComponent(name)
    }

    static func isImported(_ rawContent: String) -> Bool {
        rawContent.hasPrefix(prefix)
    }
}

enum LessonContentParser {
    static func slides(from text: String) -> [LessonSlide] {
        let cleaned = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "###", with: "")
        let lines = cleaned.components(separatedBy: .newlines)
        var result: [LessonSlide] = []
        var current: LessonSlide?
        var mode = "bullets"
        func finish() { if let c = current { result.append(c) } }
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("SLIDE ") {
                finish()
                let parts = line.components(separatedBy: "—")
                let title = parts.count > 1 ? parts.dropFirst().joined(separator: "—").trimmingCharacters(in: .whitespaces) : line.replacingOccurrences(of: #"(?i)^slide\s+\d+[:\-–—]?\s*"#, with: "", options: .regularExpression)
                current = LessonSlide(title: title.isEmpty ? "Lesson" : title, bullets: [], notes: "", visual: "")
                mode = "bullets"
            } else if upper.hasPrefix("SPEAKER NOTES") || upper.hasPrefix("SPEAKER NOTE") {
                mode = "notes"
                let value = line.components(separatedBy: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { current?.notes = value }
            } else if upper.hasPrefix("VISUAL SUGGESTION") || upper.hasPrefix("VISUAL:") {
                mode = "visual"
                let value = line.components(separatedBy: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { current?.visual = value }
            } else if current != nil {
                let value = line.replacingOccurrences(of: #"^[•*\-]\s*"#, with: "", options: .regularExpression)
                if var item = current {
                    if mode == "notes" {
                        if !item.notes.isEmpty { item.notes += " " }
                        item.notes += value
                    } else if mode == "visual" {
                        if !item.visual.isEmpty { item.visual += " " }
                        item.visual += value
                    } else {
                        item.bullets.append(value)
                    }
                    current = item
                }
            }
        }
        finish()
        if result.isEmpty && !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let chunks = cleaned.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return chunks.enumerated().map { i, chunk in
                let ls = chunk.components(separatedBy: .newlines).filter { !$0.isEmpty }
                return LessonSlide(title: ls.first ?? "Slide \(i + 1)", bullets: Array(ls.dropFirst()), notes: "", visual: "")
            }
        }
        return result
    }

    static func scenes(from text: String) -> [LessonScene] {
        let cleaned = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "###", with: "")
        let lines = cleaned.components(separatedBy: .newlines)
        var result: [LessonScene] = []
        var current: LessonScene?
        var mode = ""
        func finish() { if let c = current { result.append(c) } }
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("SCENE ") {
                finish(); current = LessonScene(title: line, visual: "", onScreen: "", narration: ""); mode = ""
            } else if upper.hasPrefix("VISUAL:") { mode = "visual"; current?.visual = String(line.dropFirst("Visual:".count)).trimmingCharacters(in: .whitespaces) }
            else if upper.hasPrefix("ON-SCREEN TEXT:") || upper.hasPrefix("ON SCREEN TEXT:") { mode = "screen"; current?.onScreen = line.components(separatedBy: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces) }
            else if upper.hasPrefix("NARRATION:") { mode = "narration"; current?.narration = line.components(separatedBy: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces) }
            else if var item = current {
                if mode == "visual" {
                    if !item.visual.isEmpty { item.visual += " " }
                    item.visual += line
                } else if mode == "screen" {
                    if !item.onScreen.isEmpty { item.onScreen += " " }
                    item.onScreen += line
                } else {
                    if !item.narration.isEmpty { item.narration += " " }
                    item.narration += line
                }
                current = item
            }
        }
        finish()
        if result.isEmpty && !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Foundation Models may occasionally ignore the requested SCENE labels. Do not throw
            // away a successfully generated lesson: recover useful scenes from paragraphs/sections.
            let paragraphs = cleaned.components(separatedBy: "\n\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !paragraphs.isEmpty {
                result = paragraphs.prefix(12).enumerated().map { offset, paragraph in
                    let lines = paragraph.components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let first = lines.first ?? "Lesson"
                    let looksLikeHeading = first.count < 90 && lines.count > 1
                    let sceneTitle = looksLikeHeading ? first : "Part \(offset + 1)"
                    let narration = looksLikeHeading ? lines.dropFirst().joined(separator: " ") : lines.joined(separator: " ")
                    return LessonScene(title: "SCENE \(offset + 1) — \(sceneTitle)", visual: sceneTitle, onScreen: sceneTitle, narration: narration)
                }
            }
        }
        return result
    }
}

struct TeacherLessonLibraryPanel: View {
    let choose: (LessonGeneratorKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Generate Lesson")
                        .font(.title2.bold())
                    Text("Turn a topic or one of your notebooks into teaching material.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                ForEach(LessonGeneratorKind.allCases) { kind in
                    Button {
                        choose(kind)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: kind.icon)
                                .font(.title3)
                                .frame(width: 26)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(kind.rawValue)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text(kind.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 116, maxHeight: 116, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .background(Color.blue.opacity(0.055),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}


enum NoviCoverStyle: String, CaseIterable, Identifiable {
    case none = "No Cover"
    case transparent = "Transparent"
    case auto = "Automatic"
    case ocean = "Ocean"
    case violet = "Violet"
    case mint = "Mint"
    case sunset = "Sunset"
    case rose = "Rose"
    case graphite = "Graphite"
    case paper = "Paper"

    var id: String { rawValue }

    var colors: [Color] {
        switch self {
        case .none, .transparent: return [Color.clear, Color.clear]
        case .auto: return [Color.blue.opacity(0.82), Color.cyan.opacity(0.58)]
        case .ocean: return [Color.indigo.opacity(0.88), Color.blue.opacity(0.62)]
        case .violet: return [Color.purple.opacity(0.84), Color.indigo.opacity(0.58)]
        case .mint: return [Color.green.opacity(0.72), Color.teal.opacity(0.62)]
        case .sunset: return [Color.orange.opacity(0.86), Color.pink.opacity(0.60)]
        case .rose: return [Color.pink.opacity(0.80), Color.purple.opacity(0.54)]
        case .graphite: return [Color.black.opacity(0.78), Color.gray.opacity(0.62)]
        case .paper: return [Color(red: 1.0, green: 0.99, blue: 0.94), Color(red: 0.91, green: 0.93, blue: 0.95)]
        }
    }
}

enum NoviLibraryCoverKind {
    case folder
    case notebook
    case whiteboard
    case lesson
    case document

    var label: String {
        switch self {
        case .folder: return "FOLDER"
        case .notebook: return "NOTEBOOK"
        case .whiteboard: return "WHITEBOARD"
        case .lesson: return "LESSON"
        case .document: return "DOCUMENT"
        }
    }

    var defaultSymbol: String {
        switch self {
        case .folder: return "folder.fill"
        case .notebook: return "book.closed.fill"
        case .whiteboard: return "rectangle.and.pencil.and.ellipsis"
        case .lesson: return "rectangle.stack.fill"
        case .document: return "doc.text.fill"
        }
    }
}

enum NoviCoverDesign {
    static func automaticStyle(for title: String, kind: NoviLibraryCoverKind) -> NoviCoverStyle {
        let lower = title.lowercased()
        if lower.contains("bio") || lower.contains("cell") || lower.contains("med") || lower.contains("health") { return .mint }
        if lower.contains("physics") || lower.contains("math") || lower.contains("calculus") || lower.contains("engineering") { return .ocean }
        if lower.contains("law") || lower.contains("politic") || lower.contains("history") || lower.contains("literature") { return .violet }
        if lower.contains("chem") || lower.contains("art") || lower.contains("design") { return .sunset }
        if lower.contains("computer") || lower.contains("code") || lower.contains("ai") || lower.contains("machine") { return .graphite }
        return kind == .folder ? .violet : .auto
    }

    static func symbol(for title: String, kind: NoviLibraryCoverKind) -> String {
        let lower = title.lowercased()
        if lower.contains("cell") || lower.contains("bio") { return "microbe.fill" }
        if lower.contains("chem") { return "flask.fill" }
        if lower.contains("physics") { return "atom" }
        if lower.contains("math") || lower.contains("calculus") { return "function" }
        if lower.contains("computer") || lower.contains("code") { return "chevron.left.forwardslash.chevron.right" }
        if lower.contains("ai") || lower.contains("machine") { return "brain.head.profile.fill" }
        if lower.contains("law") { return "building.columns.fill" }
        if lower.contains("history") { return "clock.arrow.circlepath" }
        return kind.defaultSymbol
    }
}

struct NoviLibraryCover: View {
    let title: String
    let kind: NoviLibraryCoverKind
    let styleRaw: String?
    let imageBase64: String?
    var previewImage: UIImage? = nil
    var previewKey: String? = nil
    var previewLoader: (@MainActor () async -> UIImage?)? = nil
    var contentPreview: Bool = false
    var contentLabel: String? = nil
    @State private var resolvedCustomImage: UIImage?
    @State private var generatedPreview: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        title: String,
        kind: NoviLibraryCoverKind,
        styleRaw: String?,
        imageBase64: String?,
        previewImage: UIImage? = nil,
        previewKey: String? = nil,
        previewLoader: (@MainActor () async -> UIImage?)? = nil,
        contentPreview: Bool = false,
        contentLabel: String? = nil
    ) {
        self.title = title
        self.kind = kind
        self.styleRaw = styleRaw
        self.imageBase64 = imageBase64
        self.previewImage = previewImage
        self.previewKey = previewKey
        self.previewLoader = previewLoader
        self.contentPreview = contentPreview
        self.contentLabel = contentLabel
        _resolvedCustomImage = State(initialValue: nil)
        _generatedPreview = State(initialValue: previewKey.flatMap { NoviCoverPreviewCache.shared.image(for: $0) })
    }

    private var image: UIImage? {
        imageBase64?.isEmpty == false ? resolvedCustomImage : nil
    }
    private var activePreview: UIImage? { generatedPreview ?? previewImage }
    private var shouldUseGeneratedPreview: Bool {
        styleRaw == nil || styleRaw == NoviCoverStyle.auto.rawValue || styleRaw == NoviCoverStyle.none.rawValue || styleRaw == NoviCoverStyle.transparent.rawValue
    }

    private var style: NoviCoverStyle {
        if let styleRaw,
           let explicit = NoviCoverStyle(rawValue: styleRaw),
           explicit != .auto {
            return explicit
        }
        return NoviCoverDesign.automaticStyle(for: title, kind: kind)
    }

    private var lightPaper: Bool { image == nil && style == .paper }
    private var coverForeground: Color { lightPaper ? Color.black.opacity(0.78) : .white }
    private var noCover: Bool { image == nil && style == .none }

    var body: some View {
        Group {
            if let image {
                fittedContent(image, glass: false)
            } else if kind == .folder, shouldUseGeneratedPreview {
                if let activePreview { folderCover(activePreview) }
                else { emptyFolderCover }
            } else if style == .transparent {
                if let activePreview { transparentCover(activePreview) }
                else { transparentFallback }
            } else if contentPreview, shouldUseGeneratedPreview {
                if let activePreview { contentCover(activePreview) }
                else { contentFallback }
            } else if noCover {
                pagePreview
            } else {
                designedCover
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 248)
        .background {
            if style == .transparent || (image == nil && activePreview == nil) {
                NoviCoverFrameBackground()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .task(id: imageBase64) {
            let decoded = await NoviCoverImageProcessor.previewImage(fromBase64: imageBase64)
            guard !Task.isCancelled else { return }
            resolvedCustomImage = decoded
        }
        .task(id: "\(previewKey ?? "")|\(shouldUseGeneratedPreview)|\(imageBase64?.isEmpty == false)") {
            guard imageBase64?.isEmpty != false,
                  shouldUseGeneratedPreview,
                  let previewKey,
                  let previewLoader else {
                generatedPreview = nil
                return
            }
            if let cached = NoviCoverPreviewCache.shared.image(for: previewKey) {
                generatedPreview = cached
                return
            }
            let loaded = await previewLoader()
            guard !Task.isCancelled, previewKey == self.previewKey else { return }
            generatedPreview = loaded
        }
    }

    private var contentFallback: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: style.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(.white.opacity(0.12))
                .frame(width: 180, height: 180)
                .offset(x: 150, y: -54)
            VStack(alignment: .leading, spacing: 10) {
                Text(contentLabel ?? kind.label)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.18), in: Capsule())
                Text(title.isEmpty ? "Untitled" : title)
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .lineLimit(2)
                    .foregroundStyle(.white)
                Image(systemName: contentLabel == "VIDEO" ? "play.rectangle.fill" : NoviCoverDesign.symbol(for: title, kind: kind))
                    .font(.system(size: 28, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white.opacity(0.88))
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(.white.opacity(0.17), lineWidth: 1))
    }

    private var emptyFolderCover: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.system(size: 92, weight: .ultraLight))
                .foregroundStyle(LinearGradient(colors: [Color(red: 0.65, green: 0.79, blue: 0.87).opacity(0.65), Color.blue.opacity(0.24)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
            Text("Empty folder")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var transparentFallback: some View {
        VStack(spacing: 12) {
            Image(systemName: kind.defaultSymbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.white.opacity(0.65))
            Text(title.isEmpty ? "Preview unavailable" : title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func transparentCover(_ image: UIImage) -> some View {
        fittedContent(image, glass: true)
    }

    private func contentCover(_ image: UIImage) -> some View {
        fittedContent(image, glass: false)
    }

    /// Size the actual sheet first. Material belongs to its edges, never to a
    /// larger portrait container and never across the text or paper rules.
    private func fittedContent(_ image: UIImage, glass: Bool) -> some View {
        GeometryReader { geometry in
            let aspect = image.size.width / max(1, image.size.height)
            let width = min(max(1, geometry.size.width - 24), max(1, geometry.size.height - 24) * aspect)
            let height = width / max(0.01, aspect)
            Image(uiImage: image)
                .resizable()
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(glass
                            ? LinearGradient(colors: [.white.opacity(0.24), .blue.opacity(0.04), .white.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            : LinearGradient(colors: [.primary.opacity(0.12), .primary.opacity(0.12)], startPoint: .top, endPoint: .bottom), lineWidth: glass ? 1.5 : 0.7)
                }
                .padding(12)
                .background { NoviCoverFrameBackground() }
                .shadow(color: .black.opacity(0.12), radius: 5, y: 3)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .center)
        }
    }

    private func folderCover(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .padding(16)
            .background { NoviCoverFrameBackground() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
    }

    /// No Cover means: show the entire first page as a real page preview.
    /// Keep its natural portrait/landscape aspect and never crop handwriting or visuals.
    private var pagePreview: some View {
        Group {
            if let activePreview { fittedContent(activePreview, glass: true) }
            else { transparentFallback }
        }
    }

    private var designedCover: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: style.colors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Circle()
                    .fill(.white.opacity(0.10))
                    .frame(width: 140, height: 140)
                    .offset(x: 105, y: -62)

                Image(systemName: NoviCoverDesign.symbol(for: title, kind: kind))
                    .font(.system(size: 42, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(lightPaper ? Color.blue.opacity(0.80) : Color.white.opacity(0.94))
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }

            // Cover art is intentionally text-free. The Library card below owns the
            // single authoritative title/metadata layout, so long names can never
            // collide with labels baked into arbitrary photographs.
            LinearGradient(
                colors: [.clear, lightPaper ? .black.opacity(0.025) : .black.opacity(0.14)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        )
    }

}

enum NoviCoverImageProcessor {
    static func base64JPEG(from data: Data) async -> String? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { return nil }
            let properties = [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
            CGImageDestinationAddImage(destination, thumbnail, properties)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return (output as Data).base64EncodedString()
        }.value
    }

    static func previewImage(fromBase64 base64: String?) async -> UIImage? {
        guard let base64, !base64.isEmpty else { return nil }
        let thumbnailData = await Task.detached(priority: .utility) { () -> Data? in
            guard let data = Data(base64Encoded: base64),
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { return nil }
            CGImageDestinationAddImage(destination, thumbnail, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
        }.value
        guard let thumbnailData else { return nil }
        return UIImage(data: thumbnailData)
    }
}

struct NoviCoverFrameBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.157, green: 0.169, blue: 0.188), Color(red: 0.098, green: 0.106, blue: 0.125)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 0.75)
            }
    }
}

struct NoviCoverPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let kind: NoviLibraryCoverKind
    let initialStyle: String?
    let initialImageBase64: String?
    var previewLoader: (@MainActor () async -> UIImage?)?
    let save: (String?, String?) -> Void
    @State private var style: NoviCoverStyle
    @State private var draftImage: String?
    @State private var sourcePreview: UIImage?

    init(title: String, kind: NoviLibraryCoverKind, initialStyle: String?, initialImageBase64: String?,
         previewLoader: (@MainActor () async -> UIImage?)? = nil,
         save: @escaping (String?, String?) -> Void) {
        self.title = title
        self.kind = kind
        self.initialStyle = initialStyle
        self.initialImageBase64 = initialImageBase64
        self.previewLoader = previewLoader
        self.save = save
        let existing = NoviCoverStyle(rawValue: initialStyle ?? "") ?? .auto
        _style = State(initialValue: existing == .none ? .transparent : existing)
        _draftImage = State(initialValue: initialImageBase64)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    NoviLibraryCover(title: title, kind: kind, styleRaw: style.rawValue,
                                     imageBase64: draftImage, previewImage: sourcePreview, contentPreview: true)
                        .frame(maxWidth: 420)
                        .frame(maxWidth: .infinity)
                    if draftImage != nil {
                        Button("Use content preview", systemImage: "doc.richtext") {
                            draftImage = nil
                            style = .transparent
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Cover style").font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 10)], spacing: 10) {
                            ForEach(NoviCoverStyle.allCases.filter { $0 != .none }) { option in
                                Button {
                                    var transaction = Transaction(animation: nil)
                                    transaction.disablesAnimations = true
                                    withTransaction(transaction) {
                                        style = option
                                        draftImage = nil
                                    }
                                } label: {
                                    Text(option.rawValue)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1).minimumScaleFactor(0.76)
                                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                                        .background(style == option && draftImage == nil ? Color.accentColor.opacity(0.15) : Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 11))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(24)
            }
            .navigationTitle("Change Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(style == .auto ? nil : style.rawValue, draftImage)
                        dismiss()
                    }
                }
            }
        }
        .task {
            sourcePreview = await previewLoader?()

        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .presentationDetents([.large])
    }
}

struct LessonLibrarySection: View {
    @EnvironmentObject private var store: NoviStore
    let lessons: [SavedLesson]
    let open: (SavedLesson) -> Void
    let onLibraryChanged: () -> Void
    var compact = false
    @State private var coverTarget: SavedLesson?
    @State private var moveTarget: SavedLesson?
    @State private var renameTarget: SavedLesson?
    @State private var renameDraft = ""
    @State private var targetedLessonID: UUID?

    private var visibleLessons: [SavedLesson] {
        lessons
    }

    var body: some View {
        if !visibleLessons.isEmpty {
            Group {
                if compact, let lesson = visibleLessons.first {
                    lessonCard(lesson)
                } else {
                    sectionContents
                }
            }

            .sheet(item: $coverTarget) { lesson in
                NoviCoverPickerSheet(
                    title: lesson.title,
                    kind: .lesson,
                    initialStyle: lesson.coverStyle,
                    initialImageBase64: lesson.coverImageBase64,
                    previewLoader: { await NoviContentCoverRenderer.lessonPreview(lesson) }
                ) { style, image in
                    SavedLessonLibrary.updateCover(lesson.id, style: style, imageBase64: image)
                    onLibraryChanged()
                }
            }
            .sheet(item: $moveTarget) { lesson in
                NoviMoveLibraryItemSheet(
                    payload: NoviLibraryDragPayload(kind: .lesson, id: lesson.id),
                    currentParentID: lesson.folderID,
                    onMoved: onLibraryChanged
                )
                .environmentObject(store)
            }
            .alert("Rename Lesson", isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField("Lesson name", text: $renameDraft)
                Button("Cancel", role: .cancel) { renameTarget = nil }
                Button("Rename") {
                    if let lesson = renameTarget {
                        SavedLessonLibrary.rename(lesson.id, to: renameDraft)
                        onLibraryChanged()
                    }
                    renameTarget = nil
                }
            }
        }
    }

    private var sectionContents: some View {
        VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Lessons")
                        .font(.title2.bold())
                    Spacer()
                    Text("\(visibleLessons.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 18)], spacing: 18) {
                    ForEach(visibleLessons) { lesson in
                        lessonCard(lesson)
                    }
                }
            }
    }

    private func lessonCard(_ lesson: SavedLesson) -> some View {
        let payload = NoviLibraryDragPayload(kind: .lesson, id: lesson.id)
        let coverKey = NoviContentCoverRenderer.key(for: lesson)
        return VStack(alignment: .leading, spacing: 10) {
            Button { open(lesson) } label: {
                NoviLibraryCover(
                    title: lesson.title,
                    kind: .lesson,
                    styleRaw: lesson.coverStyle,
                    imageBase64: lesson.coverImageBase64,
                    previewKey: coverKey,
                    previewLoader: { await NoviContentCoverRenderer.lessonPreview(lesson, cacheKey: coverKey) },
                    contentPreview: true,
                    contentLabel: lesson.kind == .presentation ? "PRESENTATION" : (lesson.kind == .video ? "VIDEO" : "LESSON")
                )
            }
            .buttonStyle(.plain)

            HStack(alignment: .firstTextBaseline) {
                Button { open(lesson) } label: {
                    Text(lesson.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                Menu {
                    Button("Change Cover", systemImage: "rectangle.on.rectangle.angled") { coverTarget = lesson }
                    Button("Rename", systemImage: "pencil") {
                        renameDraft = lesson.title
                        renameTarget = lesson
                    }
                    Button("Move…", systemImage: "folder") { moveTarget = lesson }
                    Button("Open", systemImage: "arrow.up.right.square") { open(lesson) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .buttonStyle(.borderless)
            }

            Text("\(lesson.kind.rawValue) · \(lesson.createdAt.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)

            HStack {
                Button {
                    SavedLessonLibrary.toggleFavorite(lesson.id)
                    onLibraryChanged()
                } label: {
                    Image(systemName: lesson.favoriteValue ? "star.fill" : "star")
                        .foregroundStyle(Color.blue)
                }
                .buttonStyle(.borderless)

                NoviLessonExportButton(lesson: lesson)
                Spacer()
                Button(role: .destructive) {
                    SavedLessonLibrary.moveToTrash(lesson.id)
                    onLibraryChanged()
                } label: {
                    Image(systemName: "trash").foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Move lesson to Trash")
            }
            .font(.caption.weight(.semibold))
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(targetedLessonID == lesson.id ? Color.accentColor : Color.secondary.opacity(0.10), lineWidth: targetedLessonID == lesson.id ? 2 : 1)
        }
        .scaleEffect(targetedLessonID == lesson.id ? 1.015 : 1)
        .animation(.easeOut(duration: 0.14), value: targetedLessonID)
        .draggable(payload)
        .dropDestination(for: NoviLibraryDragPayload.self) { items, _ in
            var moved = false
            for item in items {
                moved = NoviLibraryMover.move(item, before: payload, parentID: lesson.folderID, store: store) || moved
            }
            if moved { onLibraryChanged() }
            return moved
        } isTargeted: { targeted in
            targetedLessonID = targeted ? lesson.id : (targetedLessonID == lesson.id ? nil : targetedLessonID)
        }
    }
}

struct SavedLessonViewer: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: NoviStore

    @State private var workingLesson: SavedLesson
    @State private var isSaved: Bool
    @State private var showDestination = false
    @State private var showNotebookPicker = false
    @State private var confirmDelete = false
    @State private var showRename = false
    @State private var renameTitle = ""

    init(lesson: SavedLesson) {
        _workingLesson = State(initialValue: lesson)
        _isSaved = State(initialValue: SavedLessonLibrary.contains(lesson.id))
    }

    var body: some View {
        NavigationStack {
            Group {
                switch workingLesson.kind {
                case .completeLesson:
                    if let package = NoviGeneratedLessonCodec.decode(workingLesson.rawContent) {
                        NoviCompleteLessonView(
                            package: package,
                            title: workingLesson.title,
                            audience: workingLesson.audience
                        )
                    } else {
                        ScrollView {
                            Text(workingLesson.rawContent)
                                .padding(28)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                case .presentation:
                    if let url = ImportedPresentationStore.url(from: workingLesson.rawContent) {
                        ImportedPresentationViewer(url: url, title: workingLesson.title)
                    } else {
                        PresentationViewer(
                            slides: LessonContentParser.slides(from: workingLesson.rawContent),
                            title: workingLesson.title
                        )
                    }
                case .video:
                    VideoLessonFinderView(
                        topic: workingLesson.title,
                        audience: workingLesson.audience
                    )
                case .lectureScript:
                    ScrollView {
                        Text(workingLesson.rawContent)
                            .padding(28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle(workingLesson.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(workingLesson.title).font(.headline).lineLimit(1)
                        Text([workingLesson.audience, workingLesson.duration].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }

                ToolbarItemGroup(placement: .confirmationAction) {
                    if workingLesson.kind == .presentation || workingLesson.kind == .completeLesson {
                        Button("Rename", systemImage: "pencil") {
                            renameTitle = workingLesson.title
                            showRename = true
                        }
                    }
                    NoviLessonExportButton(lesson: workingLesson)
                    Button {
                        showNotebookPicker = true
                    } label: {
                        Label("Add to Notebook", systemImage: "book.closed")
                    }

                    Button {
                        showDestination = true
                    } label: {
                        Label(isSaved ? "Move" : "Save Lesson",
                              systemImage: isSaved ? "folder" : "square.and.arrow.down")
                    }

                    if isSaved {
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("Delete Lesson", systemImage: "trash")
                        }
                    }
                }
            }
            .alert("Rename presentation", isPresented: $showRename) {
                TextField("Name", text: $renameTitle)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let name = renameTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    workingLesson.title = name
                    SavedLessonLibrary.save(workingLesson)
                    isSaved = true
                }
                .disabled(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .sheet(isPresented: $showDestination) {
                LessonDestinationSheet(
                    folders: store.flattenedFolders(),
                    selectedFolderID: workingLesson.folderID,
                    title: isSaved ? "Move Lesson" : "Save Lesson"
                ) { folderID in
                    workingLesson.folderID = folderID
                    SavedLessonLibrary.save(workingLesson)
                    isSaved = true
                    showDestination = false
                }
            }
            .sheet(isPresented: $showNotebookPicker) {
                AddLessonToNotebookSheet(
                    lesson: workingLesson,
                    notebooks: store.notebooks
                ) { notebookID in
                    store.addLessonTextToNotebook(
                        bookID: notebookID,
                        title: workingLesson.title,
                        text: notebookText
                    )
                    showNotebookPicker = false
                }
            }
            .confirmationDialog(
                "Delete this lesson?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Move to Trash", role: .destructive) {
                    SavedLessonLibrary.moveToTrash(workingLesson.id)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The lesson will move to Trash, where it can be restored or permanently deleted.")
            }
        }
    }

    private var notebookText: String {
        switch workingLesson.kind {
        case .completeLesson:
            if let package = NoviGeneratedLessonCodec.decode(workingLesson.rawContent) {
                return """
                Complete lesson: \(workingLesson.title)

                \(package.summary)

                Teaching script:
                \(package.teachingScript)
                """
            }
            return workingLesson.rawContent
        case .presentation:
            if ImportedPresentationStore.isImported(workingLesson.rawContent) {
                return "Imported presentation: \(workingLesson.title)\nSaved in Novi as an interactive lesson with temporary presentation annotations."
            }
            let slides = LessonContentParser.slides(from: workingLesson.rawContent)
            return slides.enumerated().map { index, slide in
                let bullets = slide.bullets.map { "• \($0)" }.joined(separator: "\n")
                let notes = slide.notes.isEmpty ? "" : "\nSpeaker notes: \(slide.notes)"
                return "Slide \(index + 1): \(slide.title)\n\(bullets)\(notes)"
            }.joined(separator: "\n\n")
        case .video:
            return "Video lesson search topic: \(workingLesson.title)\nAudience: \(workingLesson.audience)\nUse Novi's Find Video Lesson tool to open the current YouTube searches."
        case .lectureScript:
            return workingLesson.rawContent
        }
    }
}

struct LessonDestinationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let folders: [(folder: NoviFileContainer, depth: Int)]
    let selectedFolderID: UUID?
    let title: String
    let choose: (UUID?) -> Void

    var body: some View {
        NavigationStack {
            List {
                Button {
                    choose(nil)
                } label: {
                    HStack {
                        Image(systemName: "rectangle.grid.2x2")
                            .foregroundStyle(.blue)
                        Text("Main Library")
                        Spacer()
                        if selectedFolderID == nil {
                            Image(systemName: "checkmark").foregroundStyle(.blue)
                        }
                    }
                }

                Section("Folders") {
                    ForEach(folders.indices, id: \.self) { index in
                        let item = folders[index]
                        Button {
                            choose(item.folder.id)
                        } label: {
                            HStack {
                                Color.clear.frame(width: CGFloat(item.depth) * 18)
                                Image(systemName: "folder.fill").foregroundStyle(.blue)
                                Text(item.folder.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if selectedFolderID == item.folder.id {
                                    Image(systemName: "checkmark").foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

struct AddLessonToNotebookSheet: View {
    @Environment(\.dismiss) private var dismiss
    let lesson: SavedLesson
    let notebooks: [NoviNotebook]
    let choose: (UUID) -> Void

    var body: some View {
        NavigationStack {
            List {
                if notebooks.isEmpty {
                    ContentUnavailableView(
                        "No notebooks yet",
                        systemImage: "book.closed",
                        description: Text("Create a notebook first, then you can add lesson material to it.")
                    )
                } else {
                    ForEach(notebooks.sorted { $0.createdAt > $1.createdAt }) { notebook in
                        Button {
                            choose(notebook.id)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "book.closed.fill")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading) {
                                    Text(notebook.name).foregroundStyle(.primary)
                                    Text("\(notebook.pages.count) pages")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add to Notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}


struct ImportedPresentationViewer: View {
    let url: URL
    let title: String

    @State private var document: PDFDocument?
    @State private var pageIndex = 0
    @AppStorage("novi.presentation.laserTrail") private var laserTrail = true
    @State private var laserReset = UUID()
    @StateObject private var slideImages = NoviPresentationImageCache()
    @State private var laserPoint: CGPoint?
    @State private var showPresentationMode = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.opacity(0.94).ignoresSafeArea()

                if let document, document.pageCount > 0,
                   let page = document.page(at: min(max(pageIndex, 0), document.pageCount - 1)) {
                    let image = slideImages.image(page: page, index: pageIndex)

                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        NoviPresentationLaserOverlay(
                            resetID: laserReset,
                            trailEnabled: laserTrail
                        )
                    }
                    .contentShape(Rectangle())
                    .padding(.bottom, 64)

                    VStack {
                        Spacer()
                        HStack(spacing: 14) {
                            Button {
                                pageIndex = max(0, pageIndex - 1)
                                clearTemporaryMarks()
                            } label: {
                                Image(systemName: "chevron.left")
                                    .frame(width: 44, height: 44)
                            }
                            .disabled(pageIndex == 0)

                            Text("\(pageIndex + 1) / \(document.pageCount)")
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(minWidth: 72)

                            Button {
                                pageIndex = min(document.pageCount - 1, pageIndex + 1)
                                clearTemporaryMarks()
                            } label: {
                                Image(systemName: "chevron.right")
                                    .frame(width: 44, height: 44)
                            }
                            .disabled(pageIndex + 1 >= document.pageCount)

                            Divider()
                                .frame(height: 28)
                                .overlay(Color.white.opacity(0.22))

                            Toggle("Laser trail", isOn: $laserTrail)
                                .toggleStyle(.button)
                                .accessibilityHint("A short red trail that fades automatically")

                            Spacer()

                            Button {
                                clearTemporaryMarks()
                            } label: {
                                Label("Clear", systemImage: "eraser")
                            }
                            .buttonStyle(.bordered)

                            Button {
                                clearTemporaryMarks()
                                showPresentationMode = true
                            } label: {
                                Label("Present", systemImage: "play.rectangle.fill")
                                    .fontWeight(.semibold)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial)
                    }
                } else {
                    ContentUnavailableView(
                        "Presentation unavailable",
                        systemImage: "doc.richtext",
                        description: Text("Novi could not open this imported PDF.")
                    )
                    .foregroundStyle(.white)
                }
            }
        }
        .onAppear {
            document = PDFDocument(url: url)
        }
        .fullScreenCover(isPresented: $showPresentationMode) {
            ImportedPresentationMode(
                url: url,
                title: title,
                initialPageIndex: pageIndex
            ) { finalPage in
                pageIndex = finalPage
                clearTemporaryMarks()
                showPresentationMode = false
            }
        }
    }

    private func clearTemporaryMarks() {
        laserReset = UUID()
        laserPoint = nil
    }
}
