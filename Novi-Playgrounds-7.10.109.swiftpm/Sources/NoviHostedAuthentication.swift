import Foundation
import UIKit
import AuthenticationServices
import Security
import CryptoKit

struct NoviHostedAuthProfile: Sendable {
    let name: String
    let email: String
    let provider: String
}

struct NoviHostedAuthConfiguration: Sendable {
    let baseURL: URL
    let publicKey: String
    let redirectURI: URL

    static var current: NoviHostedAuthConfiguration? {
        guard let url = Bundle.main.url(forResource: "NoviAuthConfig", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let base = (raw["NoviAuthBaseURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let key = (raw["NoviAuthPublicKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let redirect = (raw["NoviAuthRedirectURI"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !base.isEmpty, !key.isEmpty, !redirect.isEmpty,
              let baseURL = URL(string: base),
              let redirectURL = URL(string: redirect),
              redirectURL.scheme != nil else {
            return nil
        }
        return NoviHostedAuthConfiguration(baseURL: baseURL, publicKey: key, redirectURI: redirectURL)
    }
}

struct NoviHostedSession: Codable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var email: String
    var name: String
    var provider: String
    var userID: String?

    var isUsable: Bool {
        !accessToken.isEmpty && expiresAt > Date().addingTimeInterval(45)
    }
}

enum NoviHostedSessionStore {
    private static let service = "com.novi.auth.hosted"
    private static let account = "session"

    static func load() -> NoviHostedSession? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(NoviHostedSession.self, from: data)
    }

    static func save(_ session: NoviHostedSession) throws {
        let data = try JSONEncoder().encode(session)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            attributes.forEach { add[$0.key] = $0.value }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(addStatus))
            }
        } else if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum NoviHostedAuthError: LocalizedError {
    case unavailable
    case providerUnavailable
    case invalidResponse
    case cancelled
    case emailNotFound
    case accountAlreadyExists
    case accountCheckUnavailable
    case codeExpired
    case rateLimited
    case server(String)
    case oauthProviderFailure(String)
    case oauthCallbackFailure
    case oauthSessionFailure

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Novi couldn't connect to its sign-in service. Please try again."
        case .providerUnavailable:
            return "We couldn't start this sign-in method. Please try again."
        case .invalidResponse:
            return "We couldn't complete sign in. Please try again."
        case .cancelled:
            return "Sign in was cancelled."
        case .accountCheckUnavailable:
            return "We couldn’t check your account. Please try again before requesting a code."
        case .accountAlreadyExists:
            return "This account already exists. Switch to Log In to continue."
        case .emailNotFound:
            return "No Novi account was found for that email. Switch to Sign Up to create one."
        case .codeExpired:
            return "That code is incorrect or has expired. Request a new code and try again."
        case .rateLimited:
            return "A code was just requested. Wait a moment before requesting another one."
        case .oauthProviderFailure(let provider):
            return "\(provider) sign-in could not be completed by our sign-in service. You can use email while we resolve it."
        case .oauthCallbackFailure:
            return "Novi didn't receive a valid sign-in response. Please start sign-in again."
        case .oauthSessionFailure:
            return "Novi couldn't finish creating your sign-in session. Please start sign-in again."
        case .server(let message):
            return message.isEmpty ? "We couldn't complete sign in. Please try again." : message
        }
    }
}

@MainActor
final class NoviHostedAuthClient: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = NoviHostedAuthClient()
    private var authSession: ASWebAuthenticationSession?

    var isConfigured: Bool { NoviHostedAuthConfiguration.current != nil }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) { return window }
        if let scene = scenes.first { return ASPresentationAnchor(windowScene: scene) }
        return ASPresentationAnchor()
    }

    // MARK: Email OTP

    func sendEmailCode(to email: String, createUser: Bool) async throws {
        guard let config = NoviHostedAuthConfiguration.current else { throw NoviHostedAuthError.unavailable }
        // Check BEFORE calling /otp: duplicate signup must neither send a code
        // nor advance the email-entry form. Verification-time checks remain.
        let exists = try await emailAccountExists(email, config: config)
        if createUser && exists { throw NoviHostedAuthError.accountAlreadyExists }
        if !createUser && !exists { throw NoviHostedAuthError.emailNotFound }
        _ = try await request(
            config: config,
            path: "auth/v1/otp",
            method: "POST",
            json: [
                "email": email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                "create_user": createUser
            ],
            accessToken: nil
        )
    }

    private func emailAccountExists(_ email: String, config: NoviHostedAuthConfiguration) async throws -> Bool {
        let url = config.baseURL.appendingPathComponent("functions/v1/novi-email-account-check")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(config.publicKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "email": email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard data.count < 4096, let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exists = result["exists"] as? Bool else {
            throw NoviHostedAuthError.accountCheckUnavailable
        }
        return exists
    }

    func verifyEmailCode(email: String, code: String, creatingAccount: Bool? = nil) async throws -> NoviHostedAuthProfile {
        guard let config = NoviHostedAuthConfiguration.current else { throw NoviHostedAuthError.unavailable }
        // Supabase generates six ASCII digits. Spaces from a pasted email code
        // are harmless, but malformed codes must not reach the verification API.
        let token = code.filter { !$0.isWhitespace }
        guard token.count == 6, token.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw NoviHostedAuthError.codeExpired
        }
        let json = try await request(
            config: config,
            path: "auth/v1/verify",
            method: "POST",
            json: [
                "email": email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                "token": token,
                "type": "email"
            ],
            accessToken: nil
        )
        let session = try sessionFrom(json: json, providerHint: "email")
        return try await completeVerifiedSignIn(session, creatingAccount: creatingAccount)
    }

    // MARK: Google / Apple OAuth via Supabase

    func providerIsEnabled(_ provider: String) async -> Bool {
        guard let config = NoviHostedAuthConfiguration.current else { return false }
        do {
            let settings = try await request(config: config, path: "auth/v1/settings", method: "GET", json: nil, accessToken: nil)
            guard let external = settings["external"] as? [String: Any] else { return false }
            if let enabled = external[provider] as? Bool { return enabled }
            if let enabled = external[provider] as? NSNumber { return enabled.boolValue }
            return false
        } catch {
            return false
        }
    }

    func signInWithOAuth(provider: String, scopes: [String] = [], creatingAccount: Bool? = nil) async throws -> NoviHostedAuthProfile {
        guard let config = NoviHostedAuthConfiguration.current else { throw NoviHostedAuthError.unavailable }
        guard await providerIsEnabled(provider) else { throw NoviHostedAuthError.providerUnavailable }

        // Release the browser session after success, cancellation, or an error.
        defer { authSession = nil }
        let verifier = try Self.pkceVerifier()
        let challenge = Self.pkceChallenge(verifier)

        var components = URLComponents(url: config.baseURL.appendingPathComponent("auth/v1/authorize"), resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "provider", value: provider),
            URLQueryItem(name: "redirect_to", value: config.redirectURI.absoluteString),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "s256")
        ]
        if !scopes.isEmpty {
            items.append(URLQueryItem(name: "scopes", value: scopes.joined(separator: " ")))
        }
        components.queryItems = items

        guard let authorizeURL = components.url,
              let callbackScheme = config.redirectURI.scheme else {
            throw NoviHostedAuthError.invalidResponse
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: authorizeURL, callbackURLScheme: callbackScheme) { url, error in
                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: NoviHostedAuthError.cancelled)
                    return
                }
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let url else {
                    continuation.resume(throwing: NoviHostedAuthError.invalidResponse)
                    return
                }
                continuation.resume(returning: url)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.authSession = session
            guard session.start() else {
                self.authSession = nil
                continuation.resume(throwing: NoviHostedAuthError.invalidResponse)
                return
            }
        }
        // Supabase validates Google's OAuth state on its server. Novi receives
        // a PKCE authorization code, bound to the verifier created above.
        // ASWebAuthenticationSession filters the scheme; also validate the host
        // and path so unrelated URLs using that scheme cannot complete login.
        guard callbackURL.scheme?.lowercased() == config.redirectURI.scheme?.lowercased(),
              callbackURL.host?.lowercased() == config.redirectURI.host?.lowercased(),
              callbackURL.port == config.redirectURI.port,
              callbackURL.path == config.redirectURI.path else {
            throw NoviHostedAuthError.oauthCallbackFailure
        }
        let callback = Self.callbackValues(callbackURL)
        if let rawError = callback["error_description"] ?? callback["error"], !rawError.isEmpty {
            // Never show or persist the raw provider error: it may contain codes.
            let providerName = provider == "google" ? "Google" : "Apple"
            throw NoviHostedAuthError.oauthProviderFailure(providerName)
        }
        let session: NoviHostedSession
        if let code = callback["code"], !code.isEmpty {
            let tokenJSON: [String: Any]
            do {
                tokenJSON = try await request(
                    config: config,
                    path: "auth/v1/token?grant_type=pkce",
                    method: "POST",
                    json: ["auth_code": code, "code_verifier": verifier],
                    accessToken: nil
                )
                session = try sessionFrom(json: tokenJSON, providerHint: provider)
            } catch let error as URLError {
                throw error
            } catch {
                throw NoviHostedAuthError.oauthSessionFailure
            }

            if provider == "google",
               let providerToken = tokenJSON["provider_token"] as? String,
               !providerToken.isEmpty {
                let expiresIn = (tokenJSON["expires_in"] as? NSNumber)?.doubleValue ?? 3600
                try? NoviGoogleGrantStore.save(
                    accessToken: providerToken,
                    refreshToken: tokenJSON["provider_refresh_token"] as? String,
                    expiresIn: expiresIn,
                    scope: scopes.joined(separator: " ")
                )
            }
        } else {
            throw NoviHostedAuthError.oauthCallbackFailure
        }

        var completed = session
        if completed.userID == nil {
            let userJSON = try await request(config: config, path: "auth/v1/user", method: "GET", json: nil, accessToken: completed.accessToken)
            let profile = Self.profile(from: userJSON, providerHint: provider)
            completed.email = profile.email
            completed.name = profile.name
            completed.userID = userJSON["id"] as? String
        }

        return try await completeVerifiedSignIn(completed, creatingAccount: creatingAccount)
    }

    /// Completes a Supabase email magic-link redirect delivered to Novi's URL scheme.
    /// The hosted confirmation page redirects with a real Supabase session in the
    /// URL fragment; Novi persists that session exactly like OTP verification.
    func handleIncomingAuthURL(_ url: URL) async throws -> NoviHostedAuthProfile? {
        guard let config = NoviHostedAuthConfiguration.current,
              url.scheme?.lowercased() == config.redirectURI.scheme?.lowercased() else {
            return nil
        }

        let callback = Self.callbackValues(url)
        if callback["error"] != nil || callback["error_description"] != nil {
            throw NoviHostedAuthError.server("We couldn’t complete sign in. Please request a new email and try again.")
        }

        guard let accessToken = callback["access_token"], !accessToken.isEmpty else {
            throw NoviHostedAuthError.invalidResponse
        }

        let refreshToken = callback["refresh_token"]
        let expiresIn = TimeInterval(callback["expires_in"] ?? "3600") ?? 3600
        let user = try await request(
            config: config,
            path: "auth/v1/user",
            method: "GET",
            json: nil,
            accessToken: accessToken
        )
        let profile = Self.profile(from: user, providerHint: "email")
        let provider = ((user["app_metadata"] as? [String: Any])?["provider"] as? String) ?? "email"
        let session = NoviHostedSession(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(max(60, expiresIn)),
            email: profile.email,
            name: profile.name,
            provider: provider,
            userID: user["id"] as? String
        )

        try NoviHostedSessionStore.save(session)
        try await ensureNoviProfile(using: session)
        return NoviHostedAuthProfile(name: session.name, email: session.email, provider: session.provider)
    }

    // MARK: Session lifecycle

    private var restoreTask: Task<NoviHostedAuthProfile?, Never>?
    func restoreSessionProfile(forceRefresh: Bool = false) async -> NoviHostedAuthProfile? {
        if let restoreTask { return await restoreTask.value }
        let task = Task { await self.restoreSessionProfileOnce(forceRefresh: forceRefresh) }
        restoreTask = task
        defer { restoreTask = nil }
        return await task.value
    }

    private func restoreSessionProfileOnce(forceRefresh: Bool) async -> NoviHostedAuthProfile? {
        guard let config = NoviHostedAuthConfiguration.current,
              var stored = NoviHostedSessionStore.load() else { return nil }

        let preferred = UserDefaults.standard.string(forKey: "novi.profile.name." + stored.email.lowercased())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !preferred.isEmpty { stored.name = preferred }
        if stored.isUsable && !forceRefresh {
            do {
                let user = try await request(config: config, path: "auth/v1/user", method: "GET", json: nil, accessToken: stored.accessToken)
                let profile = Self.profile(from: user, providerHint: stored.provider)
                guard NoviHostedSessionStore.load()?.accessToken == stored.accessToken else { return nil }
                stored.email = profile.email
                stored.name = profile.name
                stored.userID = (user["id"] as? String) ?? stored.userID
                try NoviHostedSessionStore.save(stored)
                try? await ensureNoviProfile(using: stored)
                return NoviHostedAuthProfile(name: stored.name, email: stored.email, provider: stored.provider)
            } catch let error as URLError {
                // A still-valid cached token can keep the app usable while temporarily offline.
                if error.code == .notConnectedToInternet || error.code == .networkConnectionLost || error.code == .timedOut {
                    return NoviHostedAuthProfile(name: stored.name, email: stored.email, provider: stored.provider)
                }
            } catch {
                // Fall through to refresh before declaring the session invalid.
            }
        }

        guard let refresh = stored.refreshToken, !refresh.isEmpty else {
            NoviHostedSessionStore.clear()
            return nil
        }

        do {
            let json = try await request(
                config: config,
                path: "auth/v1/token?grant_type=refresh_token",
                method: "POST",
                json: ["refresh_token": refresh],
                accessToken: nil
            )
            var refreshed = try sessionFrom(json: json, providerHint: stored.provider)
            if refreshed.refreshToken == nil { refreshed.refreshToken = refresh }
            guard NoviHostedSessionStore.load()?.refreshToken == refresh else { return nil }
            try NoviHostedSessionStore.save(refreshed)
            try? await ensureNoviProfile(using: refreshed)
            return NoviHostedAuthProfile(name: refreshed.name, email: refreshed.email, provider: refreshed.provider)
        } catch {
            // A transport/server failure does not revoke a user's login. Keep the
            // refresh token for the next attempt; callers still require isUsable.
            return nil
        }
    }

    func signOut() async {
        guard let config = NoviHostedAuthConfiguration.current,
              let session = NoviHostedSessionStore.load() else {
            NoviHostedSessionStore.clear()
            return
        }
        _ = try? await request(config: config, path: "auth/v1/logout", method: "POST", json: nil, accessToken: session.accessToken)
        NoviHostedSessionStore.clear()
    }

    // MARK: Novi onboarding profile

    func questionnaireCompleted() async -> Bool? {
        guard let config = NoviHostedAuthConfiguration.current,
              let session = NoviHostedSessionStore.load(),
              let userID = session.userID, !userID.isEmpty else { return nil }
        do {
            let rows = try await restRows(
                config: config,
                path: "rest/v1/novi_profiles?select=questionnaire_completed&user_id=eq.\(Self.percentEncode(userID))",
                method: "GET",
                json: nil,
                accessToken: session.accessToken,
                prefer: nil
            )
            if let first = rows.first,
               let completed = first["questionnaire_completed"] as? Bool {
                return completed
            }
            try await ensureNoviProfile(using: session)
            return false
        } catch {
            return nil
        }
    }

    func setQuestionnaireCompleted(_ completed: Bool) async {
        guard let config = NoviHostedAuthConfiguration.current,
              let session = NoviHostedSessionStore.load(),
              let userID = session.userID, !userID.isEmpty else { return }
        _ = try? await restRows(
            config: config,
            path: "rest/v1/novi_profiles?on_conflict=user_id",
            method: "POST",
            json: [[
                "user_id": userID,
                "questionnaire_completed": completed,
                "updated_at": ISO8601DateFormatter().string(from: Date())
            ]],
            accessToken: session.accessToken,
            prefer: "resolution=merge-duplicates,return=minimal"
        )
    }

    /// Check intent only after Google or email verification. No unauthenticated
    /// email-directory endpoint is exposed. Never reset a returning profile.
    private func completeVerifiedSignIn(_ session: NoviHostedSession, creatingAccount: Bool?) async throws -> NoviHostedAuthProfile {
        guard let config = NoviHostedAuthConfiguration.current,
              let userID = session.userID, !userID.isEmpty else {
            throw NoviHostedAuthError.invalidResponse
        }
        do {
            if let creatingAccount {
                if creatingAccount {
                    // Atomic insert-if-absent: duplicate signup cannot overwrite
                    // a completed questionnaire, even on concurrent devices.
                    let inserted = try await restRows(
                        config: config,
                        path: "rest/v1/novi_profiles?on_conflict=user_id&select=user_id",
                        method: "POST",
                        json: [["user_id": userID, "email": session.email,
                                "display_name": session.name, "auth_provider": session.provider]],
                        accessToken: session.accessToken,
                        prefer: "resolution=ignore-duplicates,return=representation"
                    )
                    guard inserted.contains(where: { ($0["user_id"] as? String) == userID }) else {
                        throw NoviHostedAuthError.accountAlreadyExists
                    }
                } else {
                    let existing = try await restRows(
                        config: config,
                        path: "rest/v1/novi_profiles?select=user_id&user_id=eq.\(Self.percentEncode(userID))",
                        method: "GET", json: nil, accessToken: session.accessToken, prefer: nil
                    )
                    guard existing.contains(where: { ($0["user_id"] as? String) == userID }) else {
                        throw NoviHostedAuthError.emailNotFound
                    }
                }
            } else {
                // Existing internal provider-connection callers have no signup
                // intent; preserve their existing profile-completion behavior.
                try await ensureNoviProfile(using: session)
            }
            // Rejected signup/login must not restore itself on the next launch.
            try NoviHostedSessionStore.save(session)
        } catch {
            _ = try? await request(config: config, path: "auth/v1/logout", method: "POST",
                                   json: nil, accessToken: session.accessToken)
            throw error
        }
        return NoviHostedAuthProfile(name: session.name, email: session.email, provider: session.provider)
    }

    private func ensureNoviProfile(using session: NoviHostedSession) async throws {
        guard let config = NoviHostedAuthConfiguration.current,
              let userID = session.userID, !userID.isEmpty else { return }
        _ = try await restRows(
            config: config,
            path: "rest/v1/novi_profiles?on_conflict=user_id",
            method: "POST",
            json: [[
                "user_id": userID,
                "email": session.email,
                "display_name": session.name,
                "auth_provider": session.provider,
                "updated_at": ISO8601DateFormatter().string(from: Date())
            ]],
            accessToken: session.accessToken,
            prefer: "resolution=merge-duplicates,return=minimal"
        )
    }

    // MARK: Network helpers

    private func fetchProfile(accessToken: String, providerHint: String) async throws -> NoviHostedAuthProfile {
        guard let config = NoviHostedAuthConfiguration.current else { throw NoviHostedAuthError.unavailable }
        let json = try await request(config: config, path: "auth/v1/user", method: "GET", json: nil, accessToken: accessToken)
        return Self.profile(from: json, providerHint: providerHint)
    }

    private func sessionFrom(json: [String: Any], providerHint: String) throws -> NoviHostedSession {
        guard let access = json["access_token"] as? String, !access.isEmpty else {
            throw NoviHostedAuthError.invalidResponse
        }
        let refresh = json["refresh_token"] as? String
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        let user = json["user"] as? [String: Any] ?? [:]
        let profile = Self.profile(from: user, providerHint: providerHint)
        let provider = ((user["app_metadata"] as? [String: Any])?["provider"] as? String) ?? providerHint
        return NoviHostedSession(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: Date().addingTimeInterval(max(60, expiresIn)),
            email: profile.email,
            name: profile.name,
            provider: provider,
            userID: user["id"] as? String
        )
    }

    private func request(
        config: NoviHostedAuthConfiguration,
        path: String,
        method: String,
        json: Any?,
        accessToken: String?
    ) async throws -> [String: Any] {
        guard let url = URL(string: path, relativeTo: config.baseURL) else { throw NoviHostedAuthError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(config.publicKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken ?? config.publicKey)", forHTTPHeaderField: "Authorization")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            throw Self.mappedError(status: status, json: parsed)
        }
        return parsed
    }

    private func restRows(
        config: NoviHostedAuthConfiguration,
        path: String,
        method: String,
        json: Any?,
        accessToken: String,
        prefer: String?
    ) async throws -> [[String: Any]] {
        guard let url = URL(string: path, relativeTo: config.baseURL) else { throw NoviHostedAuthError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(config.publicKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            throw Self.mappedError(status: status, json: parsed)
        }
        if data.isEmpty { return [] }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]) ?? []
    }

    private static func mappedError(status: Int, json: [String: Any]) -> Error {
        let errorCode = (json["error_code"] as? String) ?? (json["code"] as? String) ?? ""
        let raw = (json["msg"] as? String)
            ?? (json["message"] as? String)
            ?? (json["error_description"] as? String)
            ?? (json["error"] as? String)
            ?? ""
        let haystack = "\(errorCode) \(raw)".lowercased()

        if status == 429 || haystack.contains("rate_limit") || haystack.contains("rate limit") {
            return NoviHostedAuthError.rateLimited
        }
        if haystack.contains("otp_expired") || haystack.contains("token has expired") || haystack.contains("invalid otp") {
            return NoviHostedAuthError.codeExpired
        }
        if haystack.contains("user_not_found") || haystack.contains("signups not allowed for otp") || haystack.contains("should_create_user") {
            return NoviHostedAuthError.emailNotFound
        }
        if haystack.contains("provider is not enabled") || haystack.contains("unsupported provider") {
            return NoviHostedAuthError.providerUnavailable
        }
        if status == 401 || status == 403 {
            return NoviHostedAuthError.server("We couldn't verify that sign-in. Please try again.")
        }
        return NoviHostedAuthError.server("We couldn't complete sign in. Please try again.")
    }

    private static func profile(from user: [String: Any], providerHint: String) -> NoviHostedAuthProfile {
        let email = (user["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let metadata = user["user_metadata"] as? [String: Any] ?? [:]
        let name = ["display_name", "full_name", "name"]
            .compactMap { metadata[$0] as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Novi member"
        let preferred = UserDefaults.standard.string(forKey: "novi.profile.name." + email)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return NoviHostedAuthProfile(name: preferred.isEmpty ? (name.isEmpty ? "Novi member" : name) : preferred, email: email, provider: providerHint)
    }

    private static func callbackValues(_ url: URL) -> [String: String] {
        var result: [String: String] = [:]
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems?.forEach { if let value = $0.value { result[$0.name] = value } }
        }
        if let fragment = url.fragment,
           let components = URLComponents(string: "https://novi.invalid/?\(fragment)") {
            components.queryItems?.forEach { if let value = $0.value { result[$0.name] = value } }
        }
        return result
    }

    private static func pkceVerifier() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 64)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return Data(bytes).base64URLEncodedString()
    }

    private static func pkceChallenge(_ verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
    }

    private static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

@MainActor
final class NoviAuthBridge {
    static let shared = NoviAuthBridge()
    private init() {}

    func authenticate(provider: String, scopes: [String] = [], creatingAccount: Bool? = nil) async throws -> NoviHostedAuthProfile {
        switch provider {
        case "google", "apple":
            return try await NoviHostedAuthClient.shared.signInWithOAuth(provider: provider, scopes: scopes, creatingAccount: creatingAccount)
        default:
            throw NoviHostedAuthError.unavailable
        }
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
