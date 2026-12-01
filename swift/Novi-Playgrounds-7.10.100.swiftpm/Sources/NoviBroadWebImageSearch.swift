import Foundation

/// Key-free broad-web image discovery used by Visual Studio.
///
/// These providers intentionally search the general web rather than a curated media
/// repository. They are kept behind one provider boundary so Novi can later swap in
/// an official commercial search API without touching ranking, UI, or Smart Visuals.
enum NoviBroadWebImageSearch {
    private static let desktopUserAgent = "Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    static func duckDuckGoResults(for query: String, limit: Int = 60) async throws -> [NoviInternetVisual] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        var searchParts = URLComponents(string: "https://duckduckgo.com/")!
        searchParts.queryItems = [
            .init(name: "q", value: clean),
            .init(name: "iax", value: "images"),
            .init(name: "ia", value: "images"),
            .init(name: "kl", value: "us-en")
        ]
        guard let searchURL = searchParts.url else { return [] }

        var searchRequest = browserRequest(searchURL)
        searchRequest.timeoutInterval = 12

        let firstAttempt = try? await URLSession.shared.data(for: searchRequest)
        var vqd: String?
        if let (htmlData, response) = firstAttempt,
           (response as? HTTPURLResponse)?.statusCode == 200,
           let html = String(data: htmlData, encoding: .utf8) {
            vqd = extractVQD(from: html)
        }

        // DDG periodically changes bot-protection around the JS homepage. Its no-JS
        // endpoint is an independent fallback for obtaining the same query token.
        if vqd == nil {
            var htmlParts = URLComponents(string: "https://html.duckduckgo.com/html/")!
            htmlParts.queryItems = [.init(name: "q", value: clean)]
            if let htmlURL = htmlParts.url {
                var fallbackRequest = browserRequest(htmlURL)
                fallbackRequest.timeoutInterval = 12
                fallbackRequest.setValue("https://html.duckduckgo.com/", forHTTPHeaderField: "Referer")
                if let (fallbackData, fallbackResponse) = try? await URLSession.shared.data(for: fallbackRequest),
                   (fallbackResponse as? HTTPURLResponse)?.statusCode == 200,
                   let fallbackHTML = String(data: fallbackData, encoding: .utf8) {
                    vqd = extractVQD(from: fallbackHTML)
                }
            }
        }
        guard let vqd else { return [] }

        var parts = URLComponents(string: "https://duckduckgo.com/i.js")!
        parts.queryItems = [
            .init(name: "l", value: "us-en"),
            .init(name: "o", value: "json"),
            .init(name: "q", value: clean),
            .init(name: "vqd", value: vqd),
            .init(name: "f", value: ",,,,,"),
            .init(name: "p", value: "1")
        ]
        guard let url = parts.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(searchURL.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("application/json,text/plain,*/*", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else { return [] }

        var output: [NoviInternetVisual] = []
        output.reserveCapacity(min(limit, results.count))

        for item in results {
            guard output.count < limit else { break }
            let title = ((item["title"] as? String) ?? "Web visual")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard let imageString = item["image"] as? String,
                  let imageURL = secureURL(imageString),
                  let previewString = (item["thumbnail"] as? String) ?? (item["image"] as? String),
                  let previewURL = secureURL(previewString),
                  let sourceString = item["url"] as? String,
                  let sourceURL = URL(string: sourceString),
                  sourceURL.scheme?.lowercased().hasPrefix("http") == true else { continue }

            let width = intValue(item["width"])
            let height = intValue(item["height"])
            if width > 0 && height > 0 && (width < 420 || height < 250) { continue }

            output.append(
                NoviInternetVisual(
                    title: title.isEmpty ? "Web visual" : title,
                    previewURL: previewURL,
                    imageURL: imageURL,
                    sourceURL: sourceURL,
                    provider: "DuckDuckGo Web",
                    width: max(width, 900),
                    height: max(height, 600),
                    creator: item["source"] as? String,
                    license: nil,
                    relevanceScore: 0
                )
            )
        }

        return output
    }

    static func bingResults(for query: String, limit: Int = 60) async throws -> [NoviInternetVisual] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        var parts = URLComponents(string: "https://www.bing.com/images/search")!
        parts.queryItems = [
            .init(name: "q", value: clean),
            .init(name: "form", value: "HDRSC3"),
            .init(name: "first", value: "1"),
            .init(name: "count", value: "100"),
            .init(name: "setlang", value: "en-US"),
            .init(name: "qft", value: "+filterui:imagesize-large"),
            .init(name: "adlt", value: "moderate")
        ]
        guard let url = parts.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { return [] }

        let pattern = #"\bm\s*=\s*\"([^\"]+)\""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = regex.matches(in: html, options: [], range: range)

        var output: [NoviInternetVisual] = []
        output.reserveCapacity(min(limit, matches.count))
        var seenImages = Set<String>()

        for match in matches {
            guard output.count < limit,
                  match.numberOfRanges > 1,
                  let r = Range(match.range(at: 1), in: html) else { continue }

            let decoded = decodeHTMLEntities(String(html[r]))
            guard let jsonData = decoded.data(using: .utf8),
                  let item = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let imageString = item["murl"] as? String,
                  let imageURL = secureURL(imageString),
                  seenImages.insert(imageURL.absoluteString.lowercased()).inserted,
                  let pageString = item["purl"] as? String,
                  let sourceURL = URL(string: pageString),
                  sourceURL.scheme?.lowercased().hasPrefix("http") == true else { continue }

            let previewURL = ((item["turl"] as? String).flatMap(secureURL)) ?? imageURL
            let title = ((item["t"] as? String) ?? (item["desc"] as? String) ?? "Web visual")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let width = intValue(item["w"])
            let height = intValue(item["h"])
            if width > 0 && height > 0 && (width < 420 || height < 250) { continue }

            output.append(
                NoviInternetVisual(
                    title: title.isEmpty ? "Web visual" : title,
                    previewURL: previewURL,
                    imageURL: imageURL,
                    sourceURL: sourceURL,
                    provider: "Bing Web",
                    width: max(width, 900),
                    height: max(height, 600),
                    creator: sourceURL.host,
                    license: nil,
                    relevanceScore: 0
                )
            )
        }

        return output
    }

    /// Broad fallback that discovers ordinary web pages first, then extracts the
    /// strongest page images. This is intentionally independent of any single image
    /// endpoint so anti-bot changes at one search provider do not collapse Visual Search.
    static func webPageImageResults(for query: String, limit: Int = 48) async throws -> [NoviInternetVisual] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? clean
        let searchURLs = [
            URL(string: "https://www.bing.com/search?q=\(encoded)&count=30&setlang=en-US"),
            URL(string: "https://html.duckduckgo.com/html/?q=\(encoded)")
        ].compactMap { $0 }

        let searchHTML = await withTaskGroup(of: String?.self, returning: [String].self) { group in
            for url in searchURLs {
                group.addTask {
                    var request = browserRequest(url)
                    request.timeoutInterval = 10
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                    return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
                }
            }
            var pages: [String] = []
            for await html in group { if let html { pages.append(html) } }
            return pages
        }

        var pageURLs: [URL] = []
        var seenPages = Set<String>()
        let hrefPattern = #"<a\b[^>]*href\s*=\s*[\"']([^\"']+)[\"']"#
        let hrefRegex = try? NSRegularExpression(pattern: hrefPattern, options: [.caseInsensitive])

        for html in searchHTML {
            guard let hrefRegex else { continue }
            let ns = html as NSString
            for match in hrefRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
                var raw = decodeHTMLEntities(ns.substring(with: match.range(at: 1)))
                if raw.hasPrefix("//") { raw = "https:" + raw }
                if raw.hasPrefix("/l/?") || raw.contains("uddg=") {
                    if let comps = URLComponents(string: raw.hasPrefix("http") ? raw : "https://duckduckgo.com\(raw)"),
                       let target = comps.queryItems?.first(where: { $0.name == "uddg" })?.value {
                        raw = target
                    }
                }
                guard let url = secureURL(raw),
                      let host = url.host?.lowercased(),
                      !host.contains("bing.com"),
                      !host.contains("duckduckgo.com"),
                      !host.contains("google.com"),
                      !host.contains("yahoo.com") else { continue }
                let key = url.absoluteString.lowercased()
                if seenPages.insert(key).inserted {
                    pageURLs.append(url)
                    if pageURLs.count >= 18 { break }
                }
            }
            if pageURLs.count >= 18 { break }
        }

        let pageResults = await withTaskGroup(of: [NoviInternetVisual].self, returning: [NoviInternetVisual].self) { group in
            for pageURL in pageURLs.prefix(18) {
                group.addTask {
                    await extractImages(from: pageURL, query: clean)
                }
            }
            var combined: [NoviInternetVisual] = []
            for await batch in group { combined.append(contentsOf: batch) }
            return combined
        }

        var seen = Set<String>()
        return pageResults.filter { item in
            let key = item.imageURL.absoluteString.lowercased()
            return seen.insert(key).inserted
        }.prefix(limit).map { $0 }
    }

    private static func extractImages(from pageURL: URL, query: String) async -> [NoviInternetVisual] {
        var request = browserRequest(pageURL)
        request.timeoutInterval = 9
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<400).contains(http.statusCode),
              data.count <= 3_500_000,
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return [] }

        let pageTitle: String = {
            let pattern = #"<title[^>]*>(.*?)</title>"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
                  let r = Range(match.range(at: 1), in: html) else { return query }
            return decodeHTMLEntities(String(html[r]))
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }()

        var rawCandidates: [(String, String)] = []
        let metaPatterns = [
            #"<meta[^>]+(?:property|name)\s*=\s*[\"'](?:og:image|twitter:image|twitter:image:src)[\"'][^>]+content\s*=\s*[\"']([^\"']+)[\"']"#,
            #"<meta[^>]+content\s*=\s*[\"']([^\"']+)[\"'][^>]+(?:property|name)\s*=\s*[\"'](?:og:image|twitter:image|twitter:image:src)[\"']"#
        ]
        for pattern in metaPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = html as NSString
            for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).prefix(4) where match.numberOfRanges > 1 {
                rawCandidates.append((ns.substring(with: match.range(at: 1)), pageTitle))
            }
        }

        let imgPattern = #"<img\b([^>]*?)>"#
        if let imgRegex = try? NSRegularExpression(pattern: imgPattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = html as NSString
            for match in imgRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)).prefix(80) where match.numberOfRanges > 1 {
                let tag = ns.substring(with: match.range(at: 1))
                func attribute(_ name: String) -> String? {
                    let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*[\"']([^\"']+)[\"']"#
                    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                          let m = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..<tag.endIndex, in: tag)),
                          let r = Range(m.range(at: 1), in: tag) else { return nil }
                    return String(tag[r])
                }
                guard let src = attribute("src") ?? attribute("data-src") ?? attribute("data-lazy-src") else { continue }
                let alt = attribute("alt")?.trimmingCharacters(in: .whitespacesAndNewlines)
                rawCandidates.append((src, (alt?.isEmpty == false ? alt! : pageTitle)))
            }
        }

        var output: [NoviInternetVisual] = []
        var seen = Set<String>()
        for (raw, label) in rawCandidates {
            let decoded = decodeHTMLEntities(raw)
            let resolved: URL?
            if let absolute = secureURL(decoded) {
                resolved = absolute
            } else if let relative = URL(string: decoded, relativeTo: pageURL)?.absoluteURL,
                      relative.scheme?.lowercased() == "https" {
                resolved = relative
            } else {
                resolved = nil
            }
            guard let imageURL = resolved else { continue }
            let lowerURL = imageURL.absoluteString.lowercased()
            if ["logo", "favicon", "sprite", "avatar", "icon", "tracking", "pixel", "badge"].contains(where: { lowerURL.contains($0) }) { continue }
            guard seen.insert(lowerURL).inserted else { continue }
            output.append(
                NoviInternetVisual(
                    title: label.isEmpty ? pageTitle : label,
                    previewURL: imageURL,
                    imageURL: imageURL,
                    sourceURL: pageURL,
                    provider: "Broad Web Page",
                    width: 1400,
                    height: 900,
                    creator: pageURL.host,
                    license: nil,
                    relevanceScore: 0
                )
            )
            if output.count >= 8 { break }
        }
        return output
    }

    private static func browserRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("document", forHTTPHeaderField: "Sec-Fetch-Dest")
        request.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("none", forHTTPHeaderField: "Sec-Fetch-Site")
        request.setValue("?1", forHTTPHeaderField: "Sec-Fetch-User")
        return request
    }

    private static func extractVQD(from html: String) -> String? {
        let patterns = [
            #"vqd=['\"]([^'\"]+)['\"]"#,
            #"[?&]vqd=([0-9-]+)"#,
            #"\"vqd\"\s*:\s*\"([^\"]+)\""#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            guard let match = regex.firstMatch(in: html, options: [], range: range),
                  match.numberOfRanges > 1,
                  let tokenRange = Range(match.range(at: 1), in: html) else { continue }
            let token = String(html[tokenRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty { return token }
        }
        return nil
    }

    private static func secureURL(_ raw: String) -> URL? {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: clean) else { return nil }
        if components.scheme?.lowercased() == "http" {
            components.scheme = "https"
        }
        guard components.scheme?.lowercased() == "https" else { return nil }
        return components.url
    }

    private static func intValue(_ value: Any?) -> Int {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) ?? 0 }
        return 0
    }

    private static func decodeHTMLEntities(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#34;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
