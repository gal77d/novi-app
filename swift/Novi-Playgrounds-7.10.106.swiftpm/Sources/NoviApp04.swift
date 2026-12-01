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
