import Foundation
@preconcurrency import AVFoundation

/// Reads public media and caption references. Does not execute page scripts,
/// impersonate authenticated clients, or bypass protected media.
enum NoviLectureLinkResolver {
    struct Cue: Codable { let start: Double; let end: Double; let text: String }
    enum Result {
        case media(URL, String)
        case captions([Cue], String)
    }
    static func failure(_ message: String) -> NSError {
        NSError(domain: "NoviLectureLink", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    static func normalize(_ pasted: String) throws -> URL {
        var text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("www.") { text = "https://" + text }
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let url = matches.first?.url,
              url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil else { throw failure("Paste one HTTPS lecture link. A title or message around the link is fine.") }
        return url
    }
    static func resolve(_ url: URL, depth: Int = 0) async throws -> Result {
        guard depth < 3, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else {
            throw failure("Use a public HTTPS lecture link.")
        }
        if depth == 0, NoviYouTubeTranscript.isYouTube(url), NoviYouTubeTranscript.isConfigured {
            return try await NoviYouTubeTranscript.resolve(url)
        }
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.setValue("text/html,video/*,audio/*,text/vtt,application/json;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        let (file, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let finalURL = response.url, finalURL.scheme == "https" else {
            throw failure("This lecture could not be accessed. It may require a sign-in or permission from its owner.")
        }
        let mime = response.mimeType?.lowercased() ?? ""
        let title = finalURL.deletingPathExtension().lastPathComponent
        if mime.hasPrefix("audio/") || mime.hasPrefix("video/") || mime == "application/octet-stream" {
            let playable = try await prepareMedia(file, response: response)
            return .media(playable, title.isEmpty ? "Linked lecture" : title)
        }
        let size = (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
        guard size <= 8_000_000 else { throw failure("This page is too large to read as lecture captions.") }
        let data = try Data(contentsOf: file)
        if mime.contains("vtt") || finalURL.pathExtension.lowercased() == "vtt" || finalURL.pathExtension.lowercased() == "srt" {
            let cues = parseVTT(String(decoding: data, as: UTF8.self))
            guard !cues.isEmpty else { throw failure("This caption file contains no readable speech.") }
            return .captions(cues, title)
        }
        guard mime.contains("html") else { throw failure("This link does not expose supported lecture audio or captions.") }
        let html = String(decoding: data, as: UTF8.self)
        let pageTitle = match("<title[^>]*>(.*?)</title>", in: html).map(clean) ?? title
        let host = finalURL.host?.lowercased() ?? ""
        if host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com") {
            guard let object = playerResponse(html),
                  let captions = object["captions"] as? [String: Any],
                  let renderer = captions["playerCaptionsTracklistRenderer"] as? [String: Any],
                  let tracks = renderer["captionTracks"] as? [[String: Any]], !tracks.isEmpty else {
                throw failure("YouTube did not make captions available for this video. Novi cannot analyze this link directly.")
            }
            let preferred = Locale.preferredLanguages.first?.prefix(2) ?? "en"
            let ordered = tracks.sorted { a, b in
                func rank(_ t: [String: Any]) -> Int {
                    ((t["languageCode"] as? String)?.hasPrefix(preferred) == true ? 2 : 0)
                    + (t["kind"] as? String == "asr" ? 0 : 1)
                }
                return rank(a) > rank(b)
            }
            for track in ordered.prefix(3) {
                guard let raw = track["baseUrl"] as? String, var components = URLComponents(string: raw),
                      components.scheme == "https", let captionHost = components.host,
                      captionHost == "youtube.com" || captionHost.hasSuffix(".youtube.com") else { continue }
                var query = (components.queryItems ?? []).filter { $0.name != "fmt" }
                query.append(URLQueryItem(name: "fmt", value: "json3")); components.queryItems = query
                guard let captionURL = components.url else { continue }
                if let cues = try? await fetchCaptions(captionURL), !cues.isEmpty {
                    let details = object["videoDetails"] as? [String: Any]
                    return .captions(cues, details?["title"] as? String ?? pageTitle)
                }
            }
            throw failure("YouTube restricted or returned no caption text for this video. The link was not transcribed.")
        }
        // Try real media before caption tracks; a transcript is not a prerequisite.
        var candidates: [URL] = []
        for tag in matches("<(?:audio|video|source|a|meta)\\b[^>]*>", in: html) {
            var raw = attribute("src", in: tag)
            if tag.lowercased().hasPrefix("<a ") {
                if let href = attribute("href", in: tag), let u = URL(string: decode(href), relativeTo: finalURL),
                   ["mp3", "m4a", "mp4", "mov", "wav", "aac", "aiff"].contains(u.pathExtension.lowercased()) { raw = href }
            }
            if tag.lowercased().hasPrefix("<meta") {
                let property = attribute("property", in: tag) ?? attribute("name", in: tag) ?? ""
                if ["og:audio", "og:audio:url", "og:audio:secure_url", "og:video", "og:video:url", "og:video:secure_url"].contains(property.lowercased()) {
                    raw = attribute("content", in: tag)
                }
            }
            if let raw, let target = URL(string: decode(raw), relativeTo: finalURL)?.absoluteURL,
               target.scheme == "https", target != finalURL, !candidates.contains(target) { candidates.append(target) }
        }
        // Public VideoObject/AudioObject metadata used by university and lecture sites.
        for script in matches("<script\\b[^>]*>.*?</script>", in: html) {
            guard attribute("type", in: script)?.lowercased() == "application/ld+json",
                  let first = script.firstIndex(of: ">"), let closing = script.range(of: "</script", options: .backwards),
                  first < closing.lowerBound else { continue }
            let json = String(script[script.index(after: first)..<closing.lowerBound])
            guard let value = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { continue }
            func collect(_ value: Any, depth: Int) {
                guard depth < 8 else { return }
                if let values = value as? [Any] { for value in values.prefix(30) { collect(value, depth: depth + 1) } }
                if let dict = value as? [String: Any] {
                    let type = dict["@type"] as? String ?? ""
                    if ["VideoObject", "AudioObject"].contains(type), let raw = dict["contentUrl"] as? String,
                       let target = URL(string: decode(raw), relativeTo: finalURL)?.absoluteURL,
                       target.scheme == "https", !candidates.contains(target) { candidates.append(target) }
                    for key in ["@graph", "video", "audio", "mainEntity"] {
                        if let child = dict[key] { collect(child, depth: depth + 1) }
                    }
                }
            }
            collect(value, depth: 0)
        }
        var lastMediaError: Error?
        for target in candidates.prefix(6) {
            do {
                switch try await resolve(target, depth: depth + 1) {
                case .media(let file, _): return .media(file, pageTitle)
                case .captions(let cues, _): return .captions(cues, pageTitle)
                }
            } catch { lastMediaError = error }
        }
        for tag in matches("<track\\b[^>]*>", in: html) {
            guard let raw = attribute("src", in: tag), let target = URL(string: decode(raw), relativeTo: finalURL)?.absoluteURL,
                  target.scheme == "https" else { continue }
            if let cues = try? await fetchCaptions(target), !cues.isEmpty { return .captions(cues, pageTitle) }
        }
        if let lastMediaError { throw failure("The page was accessible, but its audio could not be opened. " + lastMediaError.localizedDescription) }
        throw failure("This platform does not expose readable captions or downloadable lecture media at this link.")
    }
    // Keep a real extension and reject HTML/error downloads before calling them audio.
    private static func prepareMedia(_ downloaded: URL, response: URLResponse) async throws -> URL {
        let mime = response.mimeType?.lowercased() ?? ""
        let known = ["mp3", "m4a", "mp4", "mov", "wav", "aac", "aiff", "caf", "flac"]
        let suggested = (response.suggestedFilename as NSString?)?.pathExtension.lowercased() ?? ""
        let remote = response.url?.pathExtension.lowercased() ?? ""
        let byMIME = ["audio/mpeg": "mp3", "audio/mp4": "m4a", "video/mp4": "mp4", "video/quicktime": "mov", "audio/wav": "wav", "audio/x-wav": "wav", "audio/aac": "aac"]
        let ext = known.contains(suggested) ? suggested : (known.contains(remote) ? remote : (byMIME[mime] ?? "media"))
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("novi-link-\(UUID().uuidString).\(ext)")
        try FileManager.default.moveItem(at: downloaded, to: destination)
        do {
            let asset = AVURLAsset(url: destination)
            let protected = try await asset.load(.hasProtectedContent)
            guard !protected else { throw failure("The source is protected.") }
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard !tracks.isEmpty else { throw failure("The downloaded file has no readable audio track.") }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw failure("The source did not provide playable audio. It may be an unsupported format or an error page. (\((error as NSError).domain) \((error as NSError).code))")
        }
    }
    static func fetchCaptions(_ url: URL) async throws -> [Cue] {
        let (file, response) = try await URLSession.shared.download(for: URLRequest(url: url, timeoutInterval: 30))
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              ((try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0) <= 8_000_000 else { return [] }
        let data = try Data(contentsOf: file)
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let events = root["events"] as? [[String: Any]] {
            return events.compactMap { event in
                guard let segments = event["segs"] as? [[String: Any]], let start = event["tStartMs"] as? Double else { return nil }
                let text = clean(segments.compactMap { $0["utf8"] as? String }.joined())
                guard !text.isEmpty else { return nil }
                return Cue(start: start / 1000, end: (start + (event["dDurationMs"] as? Double ?? 0)) / 1000, text: text)
            }
        }
        let source = String(decoding: data, as: UTF8.self)
        let vtt = parseVTT(source)
        if !vtt.isEmpty { return vtt }
        return matches("<text\\b[^>]*>.*?</text>", in: source).compactMap { tag in
            guard let rawStart = attribute("start", in: tag), let start = Double(rawStart) else { return nil }
            let duration = Double(attribute("dur", in: tag) ?? "0") ?? 0
            let text = clean(tag)
            return text.isEmpty ? nil : Cue(start: start, end: start + duration, text: text)
        }
    }
    static func parseVTT(_ source: String) -> [Cue] {
        let lines = source.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        var result: [Cue] = []; var i = 0
        while i < lines.count {
            let parts = lines[i].components(separatedBy: "-->")
            guard parts.count == 2, let start = time(parts[0]), let end = time(parts[1]) else { i += 1; continue }
            i += 1; var body: [String] = []
            while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { body.append(lines[i]); i += 1 }
            let text = clean(body.joined(separator: " "))
            if !text.isEmpty { result.append(Cue(start: start, end: end, text: text)) }
        }
        return result
    }
    private static func time(_ raw: String) -> Double? {
        guard let value = raw.trimmingCharacters(in: .whitespaces).split(separator: " ").first else { return nil }
        let parts = value.replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
        guard (2...3).contains(parts.count) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
    private static func attribute(_ name: String, in tag: String) -> String? {
        match("\\b" + name + "\\s*=\\s*[\"']([^\"']*)[\"']", in: tag)
    }
    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }
    private static func match(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(found.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
    private static func decode(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: " ")
    }
    private static func clean(_ text: String) -> String {
        decode(text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func playerResponse(_ html: String) -> [String: Any]? {
        guard let marker = html.range(of: "ytInitialPlayerResponse"), let start = html[marker.upperBound...].firstIndex(of: "{") else { return nil }
        var depth = 0; var quoted = false; var escaped = false
        for index in html[start...].indices {
            let c = html[index]
            if quoted {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
            } else if c == "\"" { quoted = true } else if c == "{" { depth += 1 } else if c == "}" {
                depth -= 1
                if depth == 0 { return (try? JSONSerialization.jsonObject(with: Data(html[start...index].utf8))) as? [String: Any] }
            }
        }
        return nil
    }
}
