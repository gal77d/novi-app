import Foundation
import FoundationModels
import CryptoKit

/// `small` is Apple-first and falls back to Luna. `complex` uses Luna.
/// `deep` is reserved for unusually large inputs and difficult synthesis, and uses Sol.
enum NoviAITask: String { case small, complex, deep }
struct NoviHybridResult<T> { let content: T }
struct NoviCloudFailure: LocalizedError {
    let message: String
    var retryable: Bool = false
    var errorDescription: String? { message }
}

/// One request contract for both providers. No OpenAI secret is present in the app.
@MainActor
struct NoviHybridSession {
    let task: NoviAITask
    let instructions: String
    func respond(to prompt: String) async throws -> NoviHybridResult<String> {
        try Task.checkCancellation()
        if task == .small && SystemLanguageModel.default.isAvailable && (prompt.count + instructions.count) <= 6_000 {
            do {
                let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
                let response = try await session.respond(to: prompt)
                let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return NoviHybridResult(content: text) }
            } catch {
                try Task.checkCancellation()
                // Foundation Models can refuse benign notebook material. Treat that as
                // local-model unavailability and route the same bounded request to Luna.
            }
        }
        return NoviHybridResult(content: try await NoviCloudAI.request(task: resolvedCloudTask(for: prompt), instructions: instructions, prompt: prompt, schemaName: nil))
    }
    func respond<T: Generable>(to prompt: String, generating type: T.Type) async throws -> NoviHybridResult<T> {
        try Task.checkCancellation()
        if task == .small && SystemLanguageModel.default.isAvailable && (prompt.count + instructions.count) <= 6_000 {
            do {
                let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
                let response = try await session.respond(to: prompt, generating: type)
                return NoviHybridResult(content: response.content)
            } catch {
                try Task.checkCancellation()
                // Structured local generation may also refuse benign study material;
                // use the configured cloud fallback instead of surfacing a raw safety banner.
            }
        }
        let json = try await NoviCloudAI.request(task: resolvedCloudTask(for: prompt), instructions: instructions, prompt: prompt, schemaName: String(describing: type))
        do {
            // Do not keep serving a cached structured response that cannot be decoded.
            _ = try JSONSerialization.jsonObject(with: Data(json.utf8))
            let content = try GeneratedContent(json: json)
            guard content.isComplete else { throw NoviCloudFailure(message: "Incomplete response.") }
            return NoviHybridResult(content: try T(content))
        } catch {
            try Task.checkCancellation()
            NoviCloudAI.discardCachedResponses()
            throw NoviCloudFailure(message: "Novi received an incomplete study response. Your answers are saved.", retryable: true)
        }
    }

    private func resolvedCloudTask(for prompt: String) -> NoviAITask {
        // One large request can use Sol; ordinary work never escalates just because
        // Apple Intelligence is unavailable. This keeps fallback predictable and cheap.
        if task == .deep || (task == .complex && prompt.count + instructions.count >= 24_000) { return .deep }
        return task
    }
}

@MainActor
enum NoviCloudAI {
    static let endpoint = URL(string: "https://novi-ai.inbarethan.workers.dev/v1/generate")!
    static var isConfigured: Bool { true }
    private struct Reply: Decodable { let text: String?; let error: String? }
    private static var refreshTask: Task<Void, Never>?
    private static var cache: [String: String] = [:]
    private static var cacheUser = ""
    static func discardCachedResponses() { cache.removeAll() }

    static func request(task: NoviAITask, instructions: String, prompt: String, schemaName: String?, imageJPEG: Data? = nil) async throws -> String {
        try Task.checkCancellation()
        if NoviHostedSessionStore.load()?.isUsable != true {
            if refreshTask == nil {
                refreshTask = Task { _ = await NoviHostedAuthClient.shared.restoreSessionProfile() }
            }
            await refreshTask?.value
            refreshTask = nil
        }
        guard let session = NoviHostedSessionStore.load(), session.isUsable else {
            throw NoviCloudFailure(message: "Sign in to Novi to use cloud AI. Your saved material is unchanged.")
        }
        let user = session.userID ?? session.email
        if cacheUser != user { cache.removeAll(); cacheUser = user }
        var body: [String: Any] = ["task": task.rawValue, "instructions": instructions,
                                   "prompt": prompt, "schema": schemaName ?? "text"]
        if let imageJPEG {
            guard imageJPEG.count <= 900_000 else { throw NoviCloudFailure(message: "Select a smaller image area.") }
            body["image"] = "data:image/jpeg;base64," + imageJPEG.base64EncodedString()
        }
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        guard data.count <= (imageJPEG == nil ? 180_000 : 1_400_000) else { throw NoviCloudFailure(message: "This request is too large. Use a smaller selection of material; nothing has been deleted.") }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let cached = cache[digest] { return cached }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 100
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = data
        do {
            var (bytes, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 401 {
                _ = await NoviHostedAuthClient.shared.restoreSessionProfile(forceRefresh: true)
                try Task.checkCancellation()
                guard let renewed = NoviHostedSessionStore.load(), renewed.isUsable,
                      (renewed.userID ?? renewed.email) == user else {
                    throw NoviCloudFailure(message: "Your account could not reconnect. Retry when connected or sign in again.")
                }
                request.setValue("Bearer \(renewed.accessToken)", forHTTPHeaderField: "Authorization")
                (bytes, response) = try await URLSession.shared.data(for: request)
            }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw NoviCloudFailure(message: "Novi could not reach cloud AI. Your work is saved.") }
            let reply = try? JSONDecoder().decode(Reply.self, from: bytes)
            guard http.statusCode == 200, let text = reply?.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NoviCloudFailure(message: reply?.error ?? "Cloud AI is not available yet (HTTP \(http.statusCode)). Your work is saved.", retryable: [408, 500, 502, 503, 504].contains(http.statusCode))
            }
            if cache.count >= 100 { cache.removeAll() }
            cache[digest] = text
            return text
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw NoviCloudFailure(message: "Cloud AI could not finish because the connection was unavailable or timed out. Your work is saved; reconnect and try again.", retryable: true)
        }
    }
}
