import Foundation
import CryptoKit

/// Provider credentials live on the server. These values are for a private prototype gateway only.
/// Before public release use per-user server-validated authentication instead of a shared token.
enum NoviYouTubeTranscript {
    static let gatewayURL = "" // HTTPS origin, e.g. https://your-transcript-service.example
    static let prototypeToken = "" // Private gateway token, NEVER the provider API key.
    static var isConfigured: Bool { !gatewayURL.isEmpty && !prototypeToken.isEmpty }
    static func isYouTube(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }
    private struct Reply: Decodable {
        let status: String
        let title: String?
        let cues: [NoviLectureLinkResolver.Cue]?
        let message: String?
    }
    private struct Payload: Encodable { let url: String; let requestID: String }
    static func resolve(_ source: URL) async throws -> NoviLectureLinkResolver.Result {
        guard let origin = URL(string: gatewayURL), origin.scheme == "https", origin.host != nil,
              origin.user == nil, origin.password == nil else {
            throw NoviLectureLinkResolver.failure("The YouTube service address needs configuration.")
        }
        // Stable persisted request ID permits polling/retry after app suspension without starting a second job.
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NoviYouTubeRequests", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoded = SHA256.hash(data: Data(source.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        let checkpoint = folder.appendingPathComponent(encoded + ".txt")
        let id: String
        if let old = try? String(contentsOf: checkpoint, encoding: .utf8), UUID(uuidString: old) != nil { id = old }
        else { id = UUID().uuidString; try id.write(to: checkpoint, atomically: true, encoding: .utf8) }
        var request = URLRequest(url: origin.appendingPathComponent("v1/youtube"), timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("Bearer " + prototypeToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Payload(url: source.absoluteString, requestID: id))
        for attempt in 0..<180 {
            try Task.checkCancellation()
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, data.count <= 8_000_000 else {
                throw NoviLectureLinkResolver.failure("Invalid YouTube service response.")
            }
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard (200..<300).contains(http.statusCode) else {
                throw NoviLectureLinkResolver.failure(reply.message ?? "The YouTube service could not process this video. Retry later or paste its transcript.")
            }
            if reply.status == "completed", let cues = reply.cues, !cues.isEmpty {
                guard cues.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end >= $0.start && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    throw NoviLectureLinkResolver.failure("The YouTube service returned invalid transcript timing.")
                }
                return .captions(cues, reply.title ?? "YouTube lecture")
            }
            guard reply.status == "processing" else {
                throw NoviLectureLinkResolver.failure(reply.message ?? "No transcript was returned. Paste the transcript or import the recording.")
            }
            if attempt == 179 { break }
            try await Task.sleep(for: .seconds(5))
        }
        throw NoviLectureLinkResolver.failure("The video is still processing. Retry to reconnect to the saved job.")
    }
}
