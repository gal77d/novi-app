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

enum NoviLocalAccountValidation {
    static func normalizedEmail(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func isValidEmail(_ value: String) -> Bool {
        let email = normalizedEmail(value)
        guard !email.isEmpty, email.count <= 254 else { return false }
        guard email.filter({ $0 == "@" }).count == 1 else { return false }

        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = String(parts[0])
        let domain = String(parts[1])

        guard !local.isEmpty, local.count <= 64,
              !local.hasPrefix("."), !local.hasSuffix("."),
              !local.contains("..") else { return false }
        guard domain.count >= 4, domain.count <= 253,
              domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix(".") else { return false }

        let localPattern = #"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+$"#
        guard local.range(of: localPattern, options: .regularExpression) != nil else { return false }

        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for labelSub in labels {
            let label = String(labelSub)
            guard !label.isEmpty, label.count <= 63,
                  label.first?.isLetter == true || label.first?.isNumber == true,
                  label.last?.isLetter == true || label.last?.isNumber == true,
                  label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return false }
        }
        guard let tld = labels.last, tld.count >= 2, tld.contains(where: { $0.isLetter }) else { return false }
        return true
    }
}

enum NoviAccountMode: String, CaseIterable {
    case signUp = "Sign Up"
    case logIn = "Log In"
}

struct LoginView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("novi.onboarding.pending.email.v7108") private var pendingQuestionnaireEmail = ""
    @AppStorage("novi.safe.name") private var savedName = ""
    @AppStorage("novi.safe.email") private var savedEmail = ""
    @AppStorage("novi.safe.onboarded.v765") private var onboarded = false
    @AppStorage("novi.account.name") private var accountName = ""
    @AppStorage("novi.account.email") private var accountEmail = ""
    @AppStorage("novi.account.created.v1") private var accountCreated = false
    @AppStorage("novi.account.provider") private var accountProvider = ""
    @AppStorage("novi.google.connected.email") private var connectedGoogleEmail = ""

    @State private var showEmailFlow = false
    @State private var authMode: NoviAccountMode = .signUp
    @State private var isAuthenticating = false
    @State private var authError = ""
    @State private var isCompleting = false

    let complete: () -> Void

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, 34)
                        .padding(.top, 22)

                    mascotHero
                        .padding(.top, proxy.size.height < 900 ? 8 : 16)

                    VStack(spacing: 8) {
                        Text(authMode == .signUp ? "Welcome to Novi" : "Welcome back")
                            .font(.system(size: authMode == .signUp ? 44 : 39, weight: .black, design: .rounded))
                            .foregroundStyle(Color(red: 0.06, green: 0.08, blue: 0.10))

                        Text(authMode == .signUp ? "Notes, but better." : "Log in to your Novi account.")
                            .font(.system(size: 20, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
                    .padding(.top, 6)

                    authContent
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 30)
                        .padding(.top, 26)

                    footerCopy
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 30)
                        .padding(.top, 24)
                        .padding(.bottom, 34)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: proxy.size.height)
            }
            .background(
                LinearGradient(
                    colors: [
                        Color.white,
                        Color(red: 0.972, green: 0.985, blue: 0.998),
                        Color(red: 0.982, green: 0.994, blue: 0.986)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            )
        }
        .preferredColorScheme(.light)
        .onAppear {
            if accountCreated { authMode = .logIn }
        }
        .onChange(of: authMode) { _ in authError = "" }
        .overlay {
            if showEmailFlow {
                NoviEmailOTPAuthSheet(
                    mode: authMode,
                    onBack: { showEmailFlow = false },
                    onModeChange: { newMode in
                        authMode = newMode
                        showEmailFlow = false
                    },
                    onComplete: { profile in finish(profile) }
                )
                .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 14)))
                .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.15 : 0.38), value: showEmailFlow)
        .allowsHitTesting(!isCompleting && !isAuthenticating)
    }

    private var topBar: some View {
        HStack {
            HStack(spacing: 10) {
                NoviLogo(size: 44)
                NoviBrandWordmark(size: 25)
            }
            .foregroundStyle(Color(red: 0.06, green: 0.08, blue: 0.10))

            Spacer()

            NoviAuthModeSwitch(mode: $authMode)
                .frame(width: 190)
        }
        .frame(maxWidth: 690)
        .frame(maxWidth: .infinity)
    }

    private var mascotHero: some View {
        ZStack {
            Circle()
                .stroke(Color.blue.opacity(0.10), lineWidth: 1.3)
                .frame(width: authMode == .signUp ? 375 : 310, height: authMode == .signUp ? 375 : 310)
            Circle()
                .stroke(Color.blue.opacity(0.08), lineWidth: 1.3)
                .frame(width: authMode == .signUp ? 330 : 270, height: authMode == .signUp ? 330 : 270)
            Circle()
                .stroke(Color.blue.opacity(0.065), lineWidth: 1.3)
                .frame(width: authMode == .signUp ? 286 : 232, height: authMode == .signUp ? 286 : 232)

            NoviVoiceMascotStage(state: .idle, status: "")
                .frame(width: authMode == .signUp ? 360 : 300, height: authMode == .signUp ? 330 : 275)
                .accessibilityLabel("Animated Novi mascot")
        }
        .frame(height: authMode == .signUp ? 390 : 315)
        .animation(.spring(response: 0.42, dampingFraction: 0.84), value: authMode)
    }

    private var authContent: some View {
        VStack(spacing: 12) {
            NoviAuthProviderButton(kind: .google, title: "Continue with Google") {
                signIn(provider: "google")
            }
            NoviAuthProviderButton(kind: .apple, title: "Continue with Apple") {
                signIn(provider: "apple")
            }
            NoviAuthProviderButton(kind: .email, title: "Continue with Email") {
                authError = ""
                showEmailFlow = true
            }

            if isAuthenticating {
                ProgressView(authMode == .signUp ? "Opening secure sign-in…" : "Signing in…")
                    .tint(.blue)
                    .padding(.top, 5)
            }

            if !authError.isEmpty {
                Text(authError)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
            }
        }
    }

    private var footerCopy: some View {
        VStack(spacing: 8) {
            Text("Your account is remembered on this iPad.")
                .font(.footnote.weight(.semibold))
            Text(authMode == .signUp
                 ? "First time only: sign in, complete the Novi questionnaire, then you’ll go straight to your library."
                 : "Use the same provider or email address to return to your account.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func signIn(provider: String) {
        guard !isAuthenticating else { return }
        authError = ""
        isAuthenticating = true
        Task { @MainActor in
            defer { isAuthenticating = false }
            do {
                let scopes = provider == "google" ? ["openid", "email", "profile"] : []
                let profile = try await NoviAuthBridge.shared.authenticate(provider: provider, scopes: scopes, creatingAccount: authMode == .signUp)
                finish(profile)
            } catch NoviHostedAuthError.cancelled {
                // User cancelled intentionally; keep the screen calm.
            } catch let error as NoviHostedAuthError {
                authError = error.localizedDescription
            } catch is URLError {
                authError = "Novi couldn't reach the sign-in service. Check your connection and try again."
            } catch {
                authError = "We couldn’t sign you in. Please try again."
            }
        }
    }

    private func finish(_ profile: NoviHostedAuthProfile) {
        let cleanEmail = NoviLocalAccountValidation.normalizedEmail(profile.email)
        accountName = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        accountEmail = cleanEmail
        accountProvider = profile.provider
        accountCreated = true
        savedName = accountName
        savedEmail = accountEmail
        if profile.provider == "google" { connectedGoogleEmail = cleanEmail }
        authError = ""

        withAnimation(.easeInOut(duration: 0.20)) { isCompleting = true }
        Task { @MainActor in
            // Account existence is checked after verified authentication.
            // The saved questionnaire state, never the selected tab, decides routing.
            if let backendOnboarding = await NoviHostedAuthClient.shared.questionnaireCompleted() {
                onboarded = backendOnboarding
                pendingQuestionnaireEmail = backendOnboarding ? "" : cleanEmail
            } else {
                onboarded = false
                pendingQuestionnaireEmail = cleanEmail
            }
            try? await Task.sleep(nanoseconds: 420_000_000)
            complete()
        }
    }
}

struct NoviAuthModeSwitch: View {
    @Binding var mode: NoviAccountMode

    var body: some View {
        HStack(spacing: 3) {
            ForEach(NoviAccountMode.allCases, id: \.self) { item in
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { mode = item }
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(mode == item ? (item == .logIn ? Color.blue : Color.black.opacity(0.88)) : Color.black.opacity(0.48))
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background {
                            if mode == item {
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .fill(Color.white)
                                    .shadow(color: Color.black.opacity(0.06), radius: 9, y: 3)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.045), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.black.opacity(0.035), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose sign up or log in")
    }
}

enum NoviAuthProviderKind {
    case google, apple, email
}

struct NoviAuthProviderButton: View {
    let kind: NoviAuthProviderKind
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    switch kind {
                    case .google:
                        Text("G")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .foregroundStyle(Color(red: 0.18, green: 0.45, blue: 0.95))
                    case .apple:
                        Image(systemName: "apple.logo")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.black)
                    case .email:
                        Image(systemName: "envelope.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Color.black.opacity(0.86))
                    }
                }
                .frame(width: 26, height: 26)

                Text(title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color(red: 0.07, green: 0.09, blue: 0.11))

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.black.opacity(0.14), lineWidth: 1.15)
            )
            .shadow(color: Color.black.opacity(0.035), radius: 10, y: 4)
        }
        .buttonStyle(NoviLoginProviderButtonStyle())
    }
}

enum NoviEmailOTPStage {
    case email
    case code
}

struct NoviEmailOTPAuthSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let mode: NoviAccountMode
    let onBack: () -> Void
    let onModeChange: (NoviAccountMode) -> Void
    let onComplete: (NoviHostedAuthProfile) -> Void

    @State private var stage: NoviEmailOTPStage = .email
    @State private var email = ""
    @State private var code = ""
    @State private var error = ""
    @State private var existingAccount = false
    @State private var working = false
    @State private var resendSecondsRemaining = 0

    private var normalizedEmail: String {
        NoviLocalAccountValidation.normalizedEmail(email)
    }

    private var validEmail: Bool {
        NoviLocalAccountValidation.isValidEmail(normalizedEmail)
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, 28)
                        .padding(.top, 20)

                    VStack(spacing: 24) {
                        header
                        content
                            .id(stage == .email ? "email" : "code")
                            .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 10)))

                        if working {
                            ProgressView()
                                .tint(.blue)
                        }

                        if !error.isEmpty {
                            Text(error)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                        }
                        if existingAccount {
                            Button("Log in instead") { onModeChange(.logIn) }
                                .font(.subheadline.weight(.semibold))
                                .disabled(working)
                        }
                    }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, 28)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 18)
                    .padding(.bottom, 38)
                }
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
            }
            .background(
                LinearGradient(
                    colors: [Color.white, Color(red: 0.972, green: 0.985, blue: 0.998), Color(red: 0.982, green: 0.994, blue: 0.986)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            )
        }
        .preferredColorScheme(.light)
        .animation(.easeInOut(duration: reduceMotion ? 0.15 : 0.32), value: stage)
    }

    private var topBar: some View {
        HStack {
            Button { onBack() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.84))
                    .frame(width: 42, height: 42)
                    .background(Color.white.opacity(0.92), in: Circle())
                    .overlay(Circle().stroke(Color.black.opacity(0.07), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Spacer()

            NoviAuthModeSwitch(
                mode: Binding(
                    get: { mode },
                    set: { newMode in
                        guard newMode != mode else { return }
                        onModeChange(newMode)
                    }
                )
            )
            .frame(width: 190)
        }
        .frame(maxWidth: 690)
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        VStack(spacing: 6) {
            NoviEmailMascotView()
                .frame(height: 390)

            VStack(spacing: 8) {
                Text(stage == .code ? "Check your email" : (mode == .signUp ? "Sign up with Email" : "Log in with Email"))
                    .font(.system(size: 44, weight: .black, design: .rounded))
                    .foregroundStyle(Color(red: 0.06, green: 0.08, blue: 0.10))
                    .multilineTextAlignment(.center)

                Text(stage == .code
                     ? "We sent a 6-digit code to\n\(normalizedEmail)."
                     : "We’ll email you a 6-digit code to sign in.")
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch stage {
        case .email:
            VStack(spacing: 14) {
                NoviAuthField(title: "Email address", text: $email, secure: false, contentType: .emailAddress)

                Button(resendSecondsRemaining > 0
                       ? "Try again in \(resendSecondsRemaining)s"
                       : (mode == .signUp ? "Send verification code" : "Send login code")) {
                    sendCode()
                }
                .buttonStyle(NoviPrimaryAuthButtonStyle())
                .disabled(!validEmail || working || resendSecondsRemaining > 0)
                .opacity(validEmail ? 1 : 0.5)

                Text("Novi never asks for your Gmail, iCloud, Outlook, or other email-provider password.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

        case .code:
            VStack(spacing: 24) {
                NoviOTPEntry(code: $code)
                    .frame(maxWidth: 500)

                HStack(spacing: 5) {
                    Text("Didn’t receive a code?")
                        .foregroundStyle(Color.black.opacity(0.45))
                    Button(resendSecondsRemaining > 0 ? "Resend in \(resendSecondsRemaining)s" : "Resend code") {
                        sendCode()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.blue)
                    .disabled(working || resendSecondsRemaining > 0)
                }
                .font(.system(size: 14, weight: .medium))

                HStack(spacing: 18) {
                    Image(systemName: "paperplane")
                        .font(.system(size: 27, weight: .medium))
                        .foregroundStyle(Color.blue)
                        .frame(width: 48, height: 48)
                        .background(Color.blue.opacity(0.055), in: Circle())

                    Rectangle()
                        .fill(Color.blue.opacity(0.10))
                        .frame(width: 1, height: 64)

                    Text("Open your email and enter the 6-digit verification code Novi sent you.")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.black.opacity(0.48))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 18)
                .background(Color.white.opacity(0.76), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.blue.opacity(0.08), lineWidth: 1))

                Button("Continue") { verifyCode() }
                    .buttonStyle(NoviPrimaryAuthButtonStyle())
                    .disabled(code.filter(\.isNumber).count != 6 || working)
                    .opacity(code.filter(\.isNumber).count == 6 ? 1 : 0.34)

                Button("Use a different email") {
                    stage = .email
                    code = ""
                    error = ""
                    resendSecondsRemaining = 0
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.blue)
            }
        }
    }

    private func sendCode() {
        guard validEmail, !working, resendSecondsRemaining == 0 else { return }
        error = ""
        existingAccount = false
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                try await NoviHostedAuthClient.shared.sendEmailCode(
                    to: normalizedEmail,
                    createUser: mode == .signUp
                )
                code = ""
                stage = .code
                startResendCountdown()
            } catch NoviHostedAuthError.accountAlreadyExists {
                stage = .email
                code = ""
                existingAccount = true
                error = "This email already has a Novi account. Log in instead."
            } catch NoviHostedAuthError.emailNotFound {
                error = "No Novi account was found for that email. Switch to Sign Up to create one."
            } catch NoviHostedAuthError.rateLimited {
                // A rejected request did not send an email. Keep the user on the
                // email screen and quietly prevent immediate repeat requests.
                error = ""
                code = ""
                if resendSecondsRemaining == 0 { startResendCountdown() }
            } catch let authError {
                error = (authError as? LocalizedError)?.errorDescription ?? "We couldn’t send the code. Check your connection and try again."
            }
        }
    }

    private func verifyCode() {
        guard code.filter(\.isNumber).count == 6, !working else { return }
        error = ""
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                let profile = try await NoviHostedAuthClient.shared.verifyEmailCode(
                    email: normalizedEmail,
                    code: code,
                    creatingAccount: mode == .signUp
                )
                onComplete(profile)
            } catch NoviHostedAuthError.codeExpired {
                error = "That code is incorrect or has expired. Request a new code and try again."
            } catch let authError {
                error = (authError as? LocalizedError)?.errorDescription ?? "That code couldn’t be verified. Please try again."
            }
        }
    }

    private func startResendCountdown() {
        resendSecondsRemaining = 60
        Task { @MainActor in
            while resendSecondsRemaining > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard resendSecondsRemaining > 0 else { return }
                resendSecondsRemaining -= 1
            }
        }
    }
}
