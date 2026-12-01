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

struct ImportedPresentationMode: View {
    let url: URL
    let title: String
    let initialPageIndex: Int
    let endPresentation: (Int) -> Void

    @State private var document: PDFDocument?
    @State private var pageIndex: Int
    @AppStorage("novi.presentation.laserTrail") private var laserTrail = true
    @State private var laserReset = UUID()
    @StateObject private var slideImages = NoviPresentationImageCache()
    @State private var laserPoint: CGPoint?
    @State private var controlsVisible = true
    @State private var blankScreen = false
    @State private var startedAt = Date()
    @State private var now = Date()
    @StateObject private var externalPresenter = NoviExternalPresentationCoordinator()
    @State private var presentationCanvasSize: CGSize = .zero

    init(
        url: URL,
        title: String,
        initialPageIndex: Int,
        endPresentation: @escaping (Int) -> Void
    ) {
        self.url = url
        self.title = title
        self.initialPageIndex = initialPageIndex
        self.endPresentation = endPresentation
        _pageIndex = State(initialValue: initialPageIndex)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.ignoresSafeArea()
                    .onAppear {
                        presentationCanvasSize = proxy.size
                    }
                    .onChange(of: proxy.size) { _, newSize in
                        presentationCanvasSize = newSize
                        clearTemporaryMarks()
                        updateAudienceDisplay()
                    }

                if blankScreen {
                    Color.black.ignoresSafeArea()
                } else if let document,
                          document.pageCount > 0,
                          let page = document.page(at: min(max(pageIndex, 0), document.pageCount - 1)) {
                    let image = slideImages.image(page: page, index: pageIndex)

                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        NoviPresentationLaserOverlay(
                            resetID: laserReset,
                            trailEnabled: laserTrail,
                            onPoint: { laserPoint = $0 },
                            onTap: {
                                if !controlsVisible {
                                    withAnimation(.easeInOut(duration: 0.18)) { controlsVisible = true }
                                }
                            }
                        )
                    }
                    .contentShape(Rectangle())
                } else {
                    ContentUnavailableView(
                        "Presentation unavailable",
                        systemImage: "rectangle.on.rectangle.slash",
                        description: Text("Novi could not open this presentation.")
                    )
                    .foregroundStyle(.white)
                }

                if !controlsVisible {
                    NoviPresentationPageButtons(
                        atStart: pageIndex == 0, atEnd: isLastPage,
                        previous: previous, next: next
                    )
                }

                if controlsVisible {
                    VStack(spacing: 0) {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title)
                                    .font(.headline)
                                    .lineLimit(1)
                                Text(elapsedText)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if externalPresenter.isConnected {
                                Label("Audience Display", systemImage: "rectangle.connected.to.line.below")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                            } else {
                                Label(NoviPlatform.localPresentationStatus, systemImage: "ipad")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }

                            Button {
                                blankScreen.toggle()
                                clearTemporaryMarks()
                            } label: {
                                Label(blankScreen ? "Show Slide" : "Blank Screen",
                                      systemImage: blankScreen ? "rectangle" : "rectangle.fill")
                            }
                            .buttonStyle(.bordered)

                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    blankScreen = false
                                    clearTemporaryMarks()
                                    controlsVisible = false
                                }
                            } label: {
                                Label("Hide Controls", systemImage: "eye.slash")
                            }
                            .buttonStyle(.bordered)

                            Button(role: .destructive) {
                                externalPresenter.stop()
                                endPresentation(pageIndex)
                            } label: {
                                Label("End", systemImage: "xmark.circle.fill")
                                    .fontWeight(.semibold)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial)

                        Spacer()

                        HStack(spacing: 14) {
                            Button {
                                previous()
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.title3.weight(.semibold))
                                    .frame(width: 46, height: 46)
                            }
                            .disabled(pageIndex == 0)

                            Text(pageCounter)
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .frame(minWidth: 76)

                            Button {
                                next()
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.title3.weight(.semibold))
                                    .frame(width: 46, height: 46)
                            }
                            .disabled(isLastPage)

                            Divider()
                                .frame(height: 30)

                            Toggle("Laser trail", isOn: $laserTrail)
                                .toggleStyle(.button)
                            Text("Tap the slide to restore hidden controls")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Spacer()
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .foregroundStyle(.white)
                        .background(.ultraThinMaterial)
                    }
                    .transition(.opacity)
                }
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            document = PDFDocument(url: url)
            startedAt = Date()
            now = Date()
            externalPresenter.attachIfPossible()
            updateAudienceDisplay()
        }
        .onDisappear {
            externalPresenter.stop()
        }
        .onChange(of: pageIndex) { _, _ in
            updateAudienceDisplay()
        }
        .onChange(of: blankScreen) { _, _ in
            updateAudienceDisplay()
        }
        .onChange(of: laserPoint) { _, _ in
            updateAudienceDisplay()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                now = Date()
            }
        }
    }

    private func updateAudienceDisplay() {
        guard let document,
              document.pageCount > 0,
              let page = document.page(at: min(max(pageIndex, 0), document.pageCount - 1)) else {
            externalPresenter.update(image: nil, laserPoint: nil, blank: blankScreen)
            return
        }

        let image = slideImages.image(page: page, index: pageIndex)

        // The slide is aspect-fitted on the iPad. Normalize the pointer inside that
        // fitted slide rectangle, then the audience screen can fit it independently.
        let normalizedLaser: CGPoint?
        if let laserPoint, presentationCanvasSize.width > 0, presentationCanvasSize.height > 0 {
            let imageAspect = image.size.width / max(image.size.height, 1)
            let canvasAspect = presentationCanvasSize.width / max(presentationCanvasSize.height, 1)
            let fittedWidth = canvasAspect > imageAspect
                ? presentationCanvasSize.height * imageAspect
                : presentationCanvasSize.width
            let fittedHeight = canvasAspect > imageAspect
                ? presentationCanvasSize.height
                : presentationCanvasSize.width / imageAspect
            let originX = (presentationCanvasSize.width - fittedWidth) / 2
            let originY = (presentationCanvasSize.height - fittedHeight) / 2
            let fittedRect = CGRect(x: originX, y: originY, width: fittedWidth, height: fittedHeight)
            normalizedLaser = fittedRect.contains(laserPoint) ? CGPoint(
                x: (laserPoint.x - originX) / max(fittedWidth, 1),
                y: (laserPoint.y - originY) / max(fittedHeight, 1)
            ) : nil
        } else {
            normalizedLaser = nil
        }

        externalPresenter.update(
            image: image,
            laserPoint: normalizedLaser,
            blank: blankScreen
        )
    }

    private var pageCounter: String {
        guard let document else { return "—" }
        return "\(pageIndex + 1) / \(document.pageCount)"
    }

    private var isLastPage: Bool {
        guard let document else { return true }
        return pageIndex + 1 >= document.pageCount
    }

    private var elapsedText: String {
        let total = max(0, Int(now.timeIntervalSince(startedAt)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func previous() {
        pageIndex = max(0, pageIndex - 1)
        blankScreen = false
        clearTemporaryMarks()
    }

    private func next() {
        guard let document else { return }
        pageIndex = min(document.pageCount - 1, pageIndex + 1)
        blankScreen = false
        clearTemporaryMarks()
    }

    private func clearTemporaryMarks() {
        laserReset = UUID()
        laserPoint = nil
    }
}

struct PresentationViewer: View {
    let slides: [LessonSlide]
    let title: String

    @State private var index = 0
    @State private var showNotes = false
    @State private var showPresenter = false
    @State private var controlsVisible = true
    @State private var laserEnabled = false
    @State private var laserReset = UUID()
    @AppStorage("novi.presentation.laserTrail") private var laserTrail = true

    var body: some View {
        GeometryReader { proxy in
            let usableWidth = max(proxy.size.width - 52, 320)
            let usableHeight = max(proxy.size.height - 82, 260)
            let slideWidth = min(usableWidth, usableHeight * 16.0 / 9.0)
            let slideHeight = slideWidth * 9.0 / 16.0

            ZStack {
                Color(uiColor: .secondarySystemBackground).ignoresSafeArea()

                if slides.isEmpty {
                    ContentUnavailableView(
                        "Couldn’t build slides",
                        systemImage: "rectangle.on.rectangle.slash"
                    )
                } else {
                    VStack(spacing: 12) {
                        Spacer(minLength: 8)

                        TabView(selection: $index) {
                            ForEach(Array(slides.enumerated()), id: \.offset) { i, slide in
                                slideCanvas(slide, number: i + 1)
                                    .frame(width: slideWidth, height: slideHeight)
                                    .tag(i)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .frame(height: slideHeight)
                        .overlay {
                            if laserEnabled {
                                NoviPresentationLaserOverlay(resetID: laserReset, trailEnabled: laserTrail)
                            }
                        }

                        HStack(spacing: 16) {
                            Button {
                                if index > 0 { index -= 1 }
                            } label: {
                                Image(systemName: "chevron.left")
                                    .frame(width: 42, height: 42)
                            }
                            .disabled(index == 0)

                            Text("\(index + 1) / \(slides.count)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 54)

                            Button {
                                if index + 1 < slides.count { index += 1 }
                            } label: {
                                Image(systemName: "chevron.right")
                                    .frame(width: 42, height: 42)
                            }
                            .disabled(index + 1 >= slides.count)

                            Spacer()
                            Menu {
                                Toggle("Laser pointer", isOn: $laserEnabled)
                                Toggle("Temporary trail", isOn: $laserTrail)
                            } label: {
                                Label("Laser", systemImage: "dot.circle")
                            }
                            Button("Present", systemImage: "play.rectangle.fill") {
                                laserReset = UUID()
                                controlsVisible = true
                                showPresenter = true
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showNotes.toggle()
                                }
                            } label: {
                                Label(showNotes ? "Hide Notes" : "Speaker Notes",
                                      systemImage: "text.bubble")
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.horizontal, 28)

                        if showNotes,
                           slides.indices.contains(index),
                           !slides[index].notes.isEmpty {
                            ScrollView {
                                Text(slides[index].notes)
                                    .font(.body)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                            }
                            .frame(maxHeight: 135)
                            .background(Color(uiColor: .systemBackground),
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .padding(.horizontal, 28)
                        }

                        Spacer(minLength: 8)
                    }
                }
            }
        }
        .onChange(of: index) { _, _ in laserReset = UUID() }
        .onChange(of: laserEnabled) { _, _ in laserReset = UUID() }
        .fullScreenCover(isPresented: $showPresenter) {
            generatedPresentationMode
        }
    }

    private var generatedPresentationMode: some View {
        GeometryReader { proxy in
            let width = min(max(1, proxy.size.width - 20), max(1, proxy.size.height - 20) * 16 / 9)
            ZStack {
                Color.black.ignoresSafeArea()
                if slides.indices.contains(index) {
                    slideCanvas(slides[index], number: index + 1)
                        .frame(width: width, height: width * 9 / 16)
                }
                NoviPresentationLaserOverlay(
                    resetID: laserReset, trailEnabled: laserTrail,
                    onTap: {
                        if !controlsVisible {
                            withAnimation(.easeInOut(duration: 0.18)) { controlsVisible = true }
                        }
                    }
                )
                if controlsVisible {
                    VStack {
                        HStack {
                            Text(title).font(.headline).lineLimit(1)
                            Spacer()
                            Button("Hide Controls", systemImage: "eye.slash") {
                                laserReset = UUID()
                                withAnimation(.easeInOut(duration: 0.18)) { controlsVisible = false }
                            }
                            Button("End", systemImage: "xmark.circle.fill") {
                                laserReset = UUID()
                                showPresenter = false
                            }
                        }
                        .padding(18)
                        .background(.ultraThinMaterial)
                        Spacer()
                        HStack(spacing: 18) {
                            Button { previousSlide() } label: {
                                Image(systemName: "chevron.left").frame(width: 46, height: 46)
                            }
                            .disabled(index == 0)
                            .accessibilityLabel("Previous page")
                            Text("\(index + 1) / \(slides.count)").monospacedDigit()
                            Button { nextSlide() } label: {
                                Image(systemName: "chevron.right").frame(width: 46, height: 46)
                            }
                            .disabled(index + 1 >= slides.count)
                            .accessibilityLabel("Next page")
                            Toggle("Laser trail", isOn: $laserTrail).toggleStyle(.button)
                            Spacer()
                            Text("Tap the slide to restore hidden controls").font(.caption)
                        }
                        .padding(.horizontal, 18)
                        .background(.ultraThinMaterial)
                    }
                    .foregroundStyle(.white)
                    .transition(.opacity)
                } else {
                    NoviPresentationPageButtons(
                        atStart: index == 0, atEnd: index + 1 >= slides.count,
                        previous: previousSlide, next: nextSlide
                    )
                }
            }
            .onChange(of: proxy.size) { _, _ in laserReset = UUID() }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }

    private func previousSlide() {
        index = max(0, index - 1)
        laserReset = UUID()
    }

    private func nextSlide() {
        guard !slides.isEmpty else { return }
        index = min(slides.count - 1, index + 1)
        laserReset = UUID()
    }

    private func slideCanvas(_ slide: LessonSlide, number: Int) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
                .shadow(color: .black.opacity(0.11), radius: 18, y: 7)

            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(slide.title)
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .minimumScaleFactor(0.68)
                            .lineLimit(2)

                        Capsule()
                            .fill(Color.blue)
                            .frame(width: 58, height: 4)
                    }

                    Spacer()

                    Text(String(format: "%02d", number))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(slide.bullets.prefix(5), id: \.self) { bullet in
                            HStack(alignment: .top, spacing: 11) {
                                Circle()
                                    .fill(Color.blue)
                                    .frame(width: 7, height: 7)
                                    .padding(.top, 8)
                                Text(bullet)
                                    .font(.system(size: 20, weight: .regular, design: .rounded))
                                    .minimumScaleFactor(0.72)
                                    .lineLimit(3)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !slide.visual.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(Color.blue.opacity(0.075))
                                VStack(spacing: 10) {
                                    Image(systemName: visualSymbol(for: slide))
                                        .font(.system(size: 48, weight: .semibold))
                                        .symbolRenderingMode(.hierarchical)
                                        .foregroundStyle(.blue)
                                    Text("KEY EVIDENCE / VISUAL")
                                        .font(.caption2.bold())
                                        .tracking(0.7)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 210, height: 122)

                            Text(slide.visual)
                                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(5)
                                .frame(width: 210, alignment: .leading)
                                .padding(12)
                                .background(Color(uiColor: .secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                }

                Spacer(minLength: 0)

                HStack {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text("Novi")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(34)
        }
        .padding(.horizontal, 6)
    }

    private func visualSymbol(for slide: LessonSlide) -> String {
        let text = (slide.title + " " + slide.visual + " " + slide.bullets.joined(separator: " ")).lowercased()
        if text.contains("cell") || text.contains("biology") { return "circle.hexagongrid" }
        if text.contains("brain") || text.contains("neuro") { return "brain.head.profile" }
        if text.contains("gene") || text.contains("dna") || text.contains("crispr") { return "circle.hexagongrid.fill" }
        if text.contains("machine learning") || text.contains("ai") || text.contains("computer") { return "cpu" }
        if text.contains("chem") || text.contains("atom") || text.contains("molecule") { return "atom" }
        if text.contains("physics") || text.contains("force") || text.contains("motion") { return "waveform.path.ecg" }
        if text.contains("math") || text.contains("equation") { return "function" }
        if text.contains("data") || text.contains("graph") { return "chart.bar.xaxis" }
        return "sparkles.rectangle.stack"
    }
}

struct VideoLessonFinderView: View {
    @Environment(\.openURL) private var openURL
    let topic: String
    let audience: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Find Video Lesson", systemImage: "play.rectangle.fill")
                        .font(.largeTitle.bold())
                    Text("Open real educational videos on YouTube. Novi does not generate or imitate the video.")
                        .foregroundStyle(.secondary)
                }

                searchCard(
                    title: "Best educational match",
                    subtitle: "A broad, high-quality YouTube search for \(topic).",
                    query: "\(topic) explained lesson \(audience)"
                )

                searchCard(
                    title: "Short video · about 5 min",
                    subtitle: "Prioritise concise educational explainers around 3–7 minutes.",
                    query: "\(topic) explained in 5 minutes short educational lesson"
                )

                searchCard(
                    title: "University lecture",
                    subtitle: "Look for lectures from universities and academic channels.",
                    query: "\(topic) university lecture"
                )

                searchCard(
                    title: "Visual explanation",
                    subtitle: "Prioritise animations, diagrams and visual teaching.",
                    query: "\(topic) visual explanation animation"
                )

                searchCard(
                    title: "Trusted education channels",
                    subtitle: "Search established educational creators and institutions.",
                    query: "\(topic) Khan Academy Crash Course MIT OpenCourseWare"
                )

                Text("YouTube chooses the actual videos shown in its results. Novi is sending the topic directly to YouTube rather than inventing a video or pretending a link has been verified.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .padding(28)
        }
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private func searchCard(title: String, subtitle: String, query: String) -> some View {
        Button {
            if let url = youtubeSearchURL(query) {
                openURL(url)
            }
        } label: {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.red.opacity(0.10))
                        .frame(width: 58, height: 58)
                    Image(systemName: "play.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer()

                Image(systemName: "arrow.up.right.square")
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .background(Color(uiColor: .systemBackground),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func youtubeSearchURL(_ query: String) -> URL? {
        var components = URLComponents(string: "https://www.youtube.com/results")
        components?.queryItems = [URLQueryItem(name: "search_query", value: query)]
        return components?.url
    }
}

@MainActor
final class LessonVideoNarrator: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var isSpeaking = false
    @Published private(set) var lastError: String?
    private let synthesizer = AVSpeechSynthesizer()
    var didFinish: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
        NotificationCenter.default.addObserver(forName: .noviWillStartLectureRecording,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self, self.synthesizer.isSpeaking || self.synthesizer.isPaused else { return }
            self.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func speak(_ text: String) {
        guard !NoviEngineRecorder.isBusy else {
            lastError = "Finish the lecture recording before starting narration."
            return
        }
        stop()
        lastError = nil

        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            didFinish?()
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true, options: [])
        } catch {
            lastError = "Audio output could not be activated."
        }

        let utterance = AVSpeechUtterance(string: clean)
        utterance.rate = 0.47
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        utterance.preUtteranceDelay = 0.05
        utterance.postUtteranceDelay = 0.08

        let language = detectedLanguage(for: clean)
        utterance.voice = bestVoice(for: language)

        guard utterance.voice != nil else {
            lastError = "No compatible system voice is installed for this lesson."
            isSpeaking = false
            return
        }

        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    func pause() {
        if synthesizer.isSpeaking {
            synthesizer.pauseSpeaking(at: .word)
            isSpeaking = false
        }
    }

    func resume() {
        guard !NoviEngineRecorder.isBusy else { return }
        if synthesizer.isPaused {
            synthesizer.continueSpeaking()
            isSpeaking = true
        }
    }

    private func detectedLanguage(for text: String) -> String {
        let scalars = text.unicodeScalars
        let hebrewCount = scalars.filter { scalar in
            let v = scalar.value
            return v >= 0x0590 && v <= 0x05FF
        }.count
        let totalLetters = scalars.filter { CharacterSet.letters.contains($0) }.count
        if totalLetters > 0 && Double(hebrewCount) / Double(totalLetters) > 0.25 {
            return "he-IL"
        }
        return "en-US"
    }

    private func bestVoice(for language: String) -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()

        if let premium = voices.first(where: {
            $0.language == language && $0.quality == .premium
        }) {
            return premium
        }

        if let enhanced = voices.first(where: {
            $0.language == language && $0.quality == .enhanced
        }) {
            return enhanced
        }

        if let exact = voices.first(where: { $0.language == language }) {
            return exact
        }

        let base = language.split(separator: "-").first.map(String.init) ?? language
        if let sameBase = voices.first(where: { $0.language.hasPrefix(base) }) {
            return sameBase
        }

        if language != "en-US" {
            return AVSpeechSynthesisVoice(language: "en-US")
        }
        return AVSpeechSynthesisVoice(language: language)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        isSpeaking = true
        lastError = nil
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        isSpeaking = false
        didFinish?()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        isSpeaking = false
    }
}

struct VideoLessonViewer: View {
    let scenes: [LessonScene]
    let title: String
    @State private var index = 0
    @State private var playing = false
    @State private var showCaptions = true
    @StateObject private var narrator = LessonVideoNarrator()

    var body: some View {
        VStack(spacing: 14) {
            if scenes.isEmpty {
                ContentUnavailableView("Couldn’t build video", systemImage: "video.slash")
            } else {
                GeometryReader { proxy in
                    let landscape = proxy.size.width > proxy.size.height
                    ZStack {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(Color(uiColor: .systemBackground))
                            .shadow(color: .black.opacity(0.12), radius: 18, y: 7)

                        HStack(spacing: landscape ? 36 : 18) {
                            sceneVisual
                                .frame(maxWidth: landscape ? proxy.size.width * 0.42 : .infinity)

                            VStack(alignment: .leading, spacing: 18) {
                                Text(cleanTitle(current.title))
                                    .font(.system(size: landscape ? 34 : 27, weight: .bold, design: .rounded))
                                    .minimumScaleFactor(0.7)
                                    .lineLimit(3)

                                if !current.onScreen.isEmpty {
                                    Text(current.onScreen)
                                        .font(landscape ? .title3.weight(.medium) : .headline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(4)
                                }

                                if showCaptions && !current.narration.isEmpty {
                                    Divider()
                                    Text(current.narration)
                                        .font(.body)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(landscape ? 5 : 4)
                                        .transition(.opacity)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                        .padding(landscape ? 38 : 26)
                    }
                    .padding(.horizontal, 24)
                }
                .aspectRatio(16/9, contentMode: .fit)

                VStack(spacing: 10) {
                    ProgressView(value: Double(index + 1), total: Double(max(scenes.count, 1)))
                        .tint(.blue)
                        .padding(.horizontal, 32)

                    HStack(spacing: 24) {
                        Button { previous() } label: { Image(systemName: "backward.fill") }
                            .disabled(index == 0)
                        Button { togglePlay() } label: {
                            Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 52))
                        }
                        Button { next(manual: true) } label: { Image(systemName: "forward.fill") }
                            .disabled(index + 1 >= scenes.count)
                    }
                    .buttonStyle(.plain)
                    .font(.title2)

                    HStack {
                        Label("Scene \(index + 1) of \(scenes.count)", systemImage: narrator.isSpeaking ? "speaker.wave.2.fill" : "speaker.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(showCaptions ? "Hide captions" : "Show captions") { showCaptions.toggle() }
                            .font(.caption)
                    }
                    .padding(.horizontal, 32)

                    if let error = narrator.lastError {
                        Label(error, systemImage: "speaker.slash.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 32)
                    }
                }
            }
        }
        .padding(.vertical, 20)
        .background(Color(uiColor: .secondarySystemBackground))
        .onAppear {
            narrator.didFinish = { advanceAfterNarration() }
        }
        .onDisappear {
            playing = false
            narrator.stop()
        }
        .onChange(of: index) { _, _ in
            if playing { speakCurrentScene() }
        }
    }

    private var current: LessonScene { scenes[min(max(index, 0), scenes.count - 1)] }

    @ViewBuilder
    private var sceneVisual: some View {
        let symbol = symbolForScene(current)
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(Color.blue.opacity(0.09))
                Circle()
                    .fill(Color.blue.opacity(0.10))
                    .frame(width: 150, height: 150)
                Image(systemName: symbol)
                    .font(.system(size: 74, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.blue)
            }
            .aspectRatio(1.25, contentMode: .fit)

            if !current.visual.isEmpty {
                Text(current.visual)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 8)
            }
        }
    }

    private func symbolForScene(_ scene: LessonScene) -> String {
        let text = (scene.title + " " + scene.visual + " " + scene.onScreen).lowercased()
        if text.contains("brain") || text.contains("neuro") { return "brain.head.profile" }
        if text.contains("gene") || text.contains("dna") || text.contains("crispr") { return "circle.hexagongrid.fill" }
        if text.contains("cell") || text.contains("biology") { return "microbe.fill" }
        if text.contains("chem") || text.contains("molecule") || text.contains("atom") { return "atom" }
        if text.contains("machine learning") || text.contains("artificial intelligence") || text.contains("algorithm") { return "cpu.fill" }
        if text.contains("computer") || text.contains("code") || text.contains("program") { return "laptopcomputer" }
        if text.contains("data") || text.contains("chart") || text.contains("graph") { return "chart.bar.xaxis" }
        if text.contains("math") || text.contains("equation") || text.contains("calculus") { return "function" }
        if text.contains("earth") || text.contains("world") || text.contains("global") { return "globe.americas.fill" }
        if text.contains("medicine") || text.contains("health") || text.contains("clinical") { return "cross.case.fill" }
        if text.contains("physics") || text.contains("energy") || text.contains("wave") { return "waveform.path.ecg" }
        if text.contains("question") || text.contains("check") || text.contains("quiz") { return "questionmark.bubble.fill" }
        if text.contains("summary") || text.contains("recap") { return "checkmark.seal.fill" }
        return "lightbulb.fill"
    }

    private func cleanTitle(_ s: String) -> String {
        s.replacingOccurrences(of: #"(?i)^scene\s+\d+\s*[—\-:]?\s*"#, with: "", options: .regularExpression)
    }

    private func previous() {
        narrator.stop()
        index = max(0, index - 1)
        if playing { speakCurrentScene() }
    }

    private func next(manual: Bool) {
        narrator.stop()
        if index + 1 < scenes.count {
            index += 1
            if playing && manual { speakCurrentScene() }
        } else {
            playing = false
        }
    }

    private func togglePlay() {
        if playing {
            playing = false
            narrator.pause()
        } else {
            playing = true
            if narrator.isSpeaking { return }
            narrator.resume()
            if !narrator.isSpeaking { speakCurrentScene() }
        }
    }

    private func speakCurrentScene() {
        guard scenes.indices.contains(index) else { return }
        let scene = scenes[index]
        let spoken = [cleanTitle(scene.title), scene.narration].filter { !$0.isEmpty }.joined(separator: ". ")
        narrator.speak(spoken)
    }

    private func advanceAfterNarration() {
        guard playing else { return }
        if index + 1 < scenes.count {
            index += 1
        } else {
            playing = false
        }
    }
}
