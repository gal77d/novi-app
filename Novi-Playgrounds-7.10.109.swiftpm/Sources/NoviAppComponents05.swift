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

struct NoviEmailMascotView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var floating = false

    var body: some View {
        Image(uiImage: NoviWritingIllustration7108.image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: 460)
            .frame(height: 330)
            .offset(y: reduceMotion ? 0 : (floating ? -4 : 4))
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 2.8).repeatForever(autoreverses: true),
                value: floating
            )
            .accessibilityLabel("Novi writing in a notebook")
            .frame(maxWidth: .infinity)
            .onAppear { floating = !reduceMotion }
    }
}

struct NoviOTPEntry: View {
    @Binding var code: String
    @FocusState private var focused: Bool

    private var digits: [Character] {
        Array(code.filter(\.isNumber).prefix(6))
    }

    var body: some View {
        ZStack {
            HStack(spacing: 10) {
                ForEach(0..<6, id: \.self) { index in
                    let value = index < digits.count ? String(digits[index]) : ""
                    Text(value)
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .frame(height: 58)
                        .background(Color.white.opacity(0.96), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .stroke(index == digits.count && focused ? Color.blue : Color.black.opacity(0.10), lineWidth: index == digits.count && focused ? 1.7 : 1)
                        )
                }
            }

            TextField("", text: Binding(
                get: { code },
                set: { value in
                    code = String(value.filter(\.isNumber).prefix(6))
                }
            ))
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            .focused($focused)
            .opacity(0.01)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onAppear { focused = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("6-digit verification code")
        .accessibilityValue(code)
    }
}

struct NoviAuthField: View {
    let title: String
    @Binding var text: String
    let secure: Bool
    let contentType: UITextContentType?

    var body: some View {
        Group {
            if secure {
                SecureField(title, text: $text)
                    .textContentType(contentType)
            } else {
                TextField(title, text: $text)
                    .textContentType(contentType)
                    .textInputAutocapitalization(contentType == .name ? .words : .never)
                    .autocorrectionDisabled(contentType != .name)
            }
        }
        .font(.system(size: 17, weight: .medium))
        .padding(.horizontal, 16)
        .frame(height: 56)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.black.opacity(0.10), lineWidth: 1)
        )
    }
}

struct NoviPrimaryAuthButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background(Color(red: 0.11, green: 0.36, blue: 0.78), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.992 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
    }
}

struct NoviLoginProviderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.992 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

struct NoviLoginCompletionTransition: View {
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

struct NoviOnboardingCompletionTransition: View {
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

enum SidebarItem: String, CaseIterable, Identifiable {
    case profile = "Profile"
    case library = "Home"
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

struct RootView: View {
    @State private var selection: SidebarItem? = .library
    @State private var columnVisibility: NavigationSplitViewVisibility = .detailOnly

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            VStack(spacing: 0) {
                List(SidebarItem.mainItems, selection: $selection) { item in
                    Group {
                        if item == .profile {
                            HStack(spacing: 11) {
                                ProfileAvatarView(size: 29)
                                Text("Profile")
                            }
                        } else {
                            Label(item.rawValue, systemImage: item.icon)
                        }
                    }
                    .tag(item)
                }
                .listStyle(.sidebar)

                Divider()

                HStack {
                    Spacer()
                    Button {
                        selection = .settings
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(selection == .settings ? Color.white : Color.primary)
                            .frame(width: 48, height: 48)
                            .background(
                                selection == .settings ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                                in: Circle()
                            )
                            .overlay(Circle().stroke(Color.secondary.opacity(0.12), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Settings")
                    .padding(.trailing, 14)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("Novi")
        } detail: {
            switch selection ?? .library {
            case .profile: ProfileView()
            case .library: LibraryView(mode: .all)
            case .courseFinder: CourseFinderView()
            case .favorites: LibraryView(mode: .favorites)
            case .trash: TrashView()
            case .appearance: AppearanceView()
            case .usage: NoviUsageView()
            case .settings: SettingsView()
            }
        }
    }
}

struct ProfileAvatarView: View {
    @AppStorage("novi.safe.name") private var name = ""
    @AppStorage("novi.profile.imageBase64") private var imageBase64 = ""
    let size: CGFloat

    private var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? "?"
    }

    private var storedImage: UIImage? {
        guard !imageBase64.isEmpty, let data = Data(base64Encoded: imageBase64) else { return nil }
        return UIImage(data: data)
    }

    var body: some View {
        Group {
            if let storedImage {
                Image(uiImage: storedImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Circle().fill(Color.blue.opacity(0.12))
                    Text(initial)
                        .font(.system(size: size * 0.43, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.blue)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.secondary.opacity(0.16), lineWidth: 1))
        .contentShape(Circle())
    }
}

struct ProfileView: View {
    @AppStorage("novi.home.showGenerateLesson") private var showGenerateLesson = true
    @AppStorage("novi.safe.signedIn") private var signedIn = true
    @State private var signingOut = false
    @AppStorage("novi.safe.name") private var name = ""
    @AppStorage("novi.safe.email") private var email = ""
    @AppStorage("novi.account.name") private var accountName = ""
    @AppStorage("novi.account.email") private var accountEmail = ""
    @AppStorage("novi.account.created.v1") private var accountCreated = false
    @AppStorage("novi.profile.level") private var level = "Not set"
    @AppStorage("novi.profile.preferences") private var preferencesRaw = ""
    @AppStorage("novi.profile.imageBase64") private var imageBase64 = ""
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var photoError = ""

    private let levels = [
        "Not set",
        "Middle school",
        "High school",
        "Undergraduate",
        "Advanced undergraduate",
        "Graduate",
        "Professional",
        "Independent learner",
        "Other"
    ]

    private let preferenceOptions = [
        "Handwriting",
        "Typing",
        "Lecture recording",
        "Visual explanations",
        "Concise explanations",
        "Detailed explanations",
        "Practice questions",
        "Step-by-step help"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 18) {
                        ProfileAvatarView(size: 82)

                        VStack(alignment: .leading, spacing: 7) {
                            Text(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Your profile" : "\(name)’s profile")
                                .font(.title2.bold())
                            Text(email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Add your email" : email)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            HStack(spacing: 10) {
                                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                                    Label(imageBase64.isEmpty ? "Choose photo" : "Change photo", systemImage: "photo")
                                }
                                .buttonStyle(.bordered)

                                if !imageBase64.isEmpty {
                                    Button("Remove", role: .destructive) { imageBase64 = "" }
                                        .buttonStyle(.borderless)
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }

                Section {
                    NavigationLink {
                        NoviUsageView(embedded: true)
                    } label: {
                        NoviMembershipCard()
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                Section {
                    Toggle("Show Generate Lesson", isOn: $showGenerateLesson)
                } header: {
                    Text("Home preferences")
                } footer: {
                    Text("Show lesson generation shortcuts in the Home action bar. They are also available in the New menu.")
                }

                Section("Development") {
                    NoviDevelopmentPlanControls()
                }

                Section("About you") {
                    TextField("Name", text: $name)
                        .textContentType(.name)
                    Text("Google can supply your account name. Email sign-in does not guess it from your address. You can choose the name shown in Novi here.")
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("Email", text: $email)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)

                    Picker("Level", selection: $level) {
                        ForEach(levels, id: \.self) { Text($0).tag($0) }
                    }
                }

                Section {
                    ForEach(preferenceOptions, id: \.self) { preference in
                        Toggle(preference, isOn: preferenceBinding(for: preference))
                    }
                } header: {
                    Text("Preferences")
                } footer: {
                    Text("These preferences are saved immediately and used by Novi AI, Course Finder, lesson generation, Study, and future tutoring responses.")
                }

                if !photoError.isEmpty {
                    Section {
                        Text(photoError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        guard !signingOut else { return }
                        signingOut = true
                        Task { @MainActor in
                            await NoviHostedAuthClient.shared.signOut()
                            signedIn = false
                            signingOut = false
                        }
                    } label: {
                        HStack {
                            Label("Log out", systemImage: "rectangle.portrait.and.arrow.right")
                            Spacer()
                            if signingOut { ProgressView() }
                        }
                    }
                    .disabled(signingOut)
                }
            }
            .navigationTitle("Profile")
            .onChange(of: selectedPhoto) { _, newItem in
                guard let newItem else { return }
                Task { await loadPhoto(from: newItem) }
            }
            .onChange(of: name) { _, newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                accountName = trimmed
                let identity = accountEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !identity.isEmpty { UserDefaults.standard.set(trimmed, forKey: "novi.profile.name." + identity) }
                if NoviLocalAccountValidation.isValidEmail(accountEmail) { accountCreated = true }
            }
            .onChange(of: email) { _, newValue in
                let normalized = NoviLocalAccountValidation.normalizedEmail(newValue)
                guard NoviLocalAccountValidation.isValidEmail(normalized) else { return }
                accountEmail = normalized
                if !accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { accountCreated = true }
            }
        }
    }

    private func preferenceBinding(for preference: String) -> Binding<Bool> {
        Binding(
            get: { storedPreferences.contains(preference) },
            set: { isSelected in
                var values = storedPreferences
                if isSelected { values.insert(preference) } else { values.remove(preference) }
                preferencesRaw = values.sorted().joined(separator: "|")
            }
        )
    }

    private var storedPreferences: Set<String> {
        Set(preferencesRaw.split(separator: "|").map(String.init))
    }

    @MainActor
    private func loadPhoto(from item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                photoError = "That image could not be loaded."
                return
            }

            let maxDimension: CGFloat = 900
            let scale = min(1, maxDimension / max(image.size.width, image.size.height))
            let targetSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: targetSize)
            let resized = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }

            guard let jpeg = resized.jpegData(compressionQuality: 0.82) else {
                photoError = "That image could not be saved."
                return
            }
            imageBase64 = jpeg.base64EncodedString()
            photoError = ""
        } catch {
            photoError = "That image could not be loaded."
        }
    }
}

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
