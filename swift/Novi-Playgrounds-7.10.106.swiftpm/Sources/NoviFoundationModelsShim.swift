import Foundation

// Swift Playgrounds on iPad cannot build Apple's FoundationModels macros
// (@Generable / @Guide), so the build failed with no error shown.
// This file replaces the few FoundationModels types Novi uses.
// On-device Apple Intelligence is reported as unavailable, so every AI
// request goes to Novi cloud AI (the same path Novi already used as fallback).

protocol Generable: Codable {}

extension Generable {
    /// Decodes the cloud JSON reply (keys = property names, enums = case names).
    init(_ content: GeneratedContent) throws {
        self = try JSONDecoder().decode(Self.self, from: Data(content.json.utf8))
    }
}

struct GeneratedContent {
    let json: String
    var isComplete: Bool { true }
    init(json: String) throws { self.json = json }
}

struct SystemLanguageModel {
    enum UnavailableReason { case notSupportedInSwiftPlaygrounds }
    enum Availability {
        case available
        case unavailable(UnavailableReason)
    }
    static let `default` = SystemLanguageModel()
    var isAvailable: Bool { false }
    var availability: Availability { .unavailable(.notSupportedInSwiftPlaygrounds) }
}

/// Same calls as Apple's session, answered by Novi cloud AI.
final class LanguageModelSession {
    struct Response<Content> { let content: Content }
    enum GenerationError: Error {
        case exceededContextWindowSize
        case unsupportedLanguageOrLocale
    }

    let instructions: String

    init(model: SystemLanguageModel = .default, instructions: String = "") {
        self.instructions = instructions
    }

    func prewarm() {}

    @MainActor
    func respond(to prompt: String) async throws -> Response<String> {
        let text = try await NoviCloudAI.request(task: .small, instructions: instructions,
                                                 prompt: prompt, schemaName: nil)
        return Response(content: text)
    }

    @MainActor
    func respond<T: Generable>(to prompt: String, generating type: T.Type) async throws -> Response<T> {
        let result = try await NoviHybridSession(task: .small, instructions: instructions)
            .respond(to: prompt, generating: type)
        return Response(content: result.content)
    }
}
