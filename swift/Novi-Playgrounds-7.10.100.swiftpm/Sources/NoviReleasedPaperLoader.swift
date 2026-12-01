import Foundation
@preconcurrency import PDFKit

/// Optional, bounded retrieval. Failed/unmatched sources never block notebook questions.
/// Only public exam-board hosts, no credentials, no paid search/model call.
enum NoviReleasedPaperLoader {
    private struct Document: Sendable {
        let url: URL
        let identity: String
        let role: String
        let passages: [NoviExamPassage]
    }
    private actor Cache {
        var entries: [String: (Date, [NoviExamSource])] = [:]
        func get(_ key: String) -> [NoviExamSource]? {
            guard let item = entries[key], Date().timeIntervalSince(item.0) < 3600 else { return nil }
            return item.1
        }
        func put(_ value: [NoviExamSource], key: String) {
            if entries.count >= 8 { entries.removeAll() }
            entries[key] = (Date(), value)
        }
    }
    private static let cache = Cache()
    private static func allowed(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return ["collegeboard.org", "ocr.org.uk", "aqa.org.uk", "qualifications.pearson.com"].contains {
            host == $0 || host.hasSuffix("." + $0)
        }
    }
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.map { NoviReleasedPaperLoader.allowed($0) } == true ? request : nil)
        }
    }
    static func load(links: [NoviExamPaperLink]) async -> [NoviExamSource] {
        let key = links.map { $0.url.absoluteString }.sorted().joined(separator: "\n")
        guard !key.isEmpty else { return [] }
        if let saved = await cache.get(key) { return saved }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        let session = URLSession(configuration: config, delegate: RedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let deadline = Date().addingTimeInterval(18)
        var queue = links.map(\.url).filter(allowed)
        var seen = Set<URL>()
        var documents: [Document] = []
        var requests = 0
        while !queue.isEmpty && requests < 8 && Date() < deadline && !Task.isCancelled {
            let url = queue.removeFirst()
            guard seen.insert(url).inserted else { continue }
            requests += 1
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = min(4, max(0.1, deadline.timeIntervalSinceNow))
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let final = http.url, allowed(final) else { continue }
                let pdf = http.mimeType == "application/pdf" || final.pathExtension.lowercased() == "pdf"
                let maximum = pdf ? 6_000_000 : 450_000
                if response.expectedContentLength > Int64(maximum) { continue }
                var data = Data()
                for try await byte in bytes {
                    if data.count >= maximum || Date() >= deadline || Task.isCancelled { throw CancellationError() }
                    data.append(byte)
                }
                if pdf {
                    let payload = data
                    if let document = await Task.detached(priority: .utility, operation: { parse(payload, url: final) }).value {
                        documents.append(document)
                        // AP published pairs have a common year/subject slug. Derive only the peer URL;
                        // it still has to download, parse and match before it can be used.
                        let path = final.absoluteString
                        let peer = path.contains("-frq-") ? path.replacingOccurrences(of: "-frq-", with: "-sg-")
                            : path.replacingOccurrences(of: "-sg-", with: "-frq-")
                        if let peerURL = URL(string: peer), peerURL != final, allowed(peerURL) { queue.insert(peerURL, at: 0) }
                    }
                } else if let html = String(data: data, encoding: .utf8) {
                    let regex = try NSRegularExpression(pattern: "href=[\"']([^\"']+\\.pdf(?:\\?[^\"']*)?)[\"']", options: .caseInsensitive)
                    let ns = html as NSString
                    let found = regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).compactMap { match -> URL? in
                        let value = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&")
                        return URL(string: value, relativeTo: final)?.absoluteURL
                    }.filter(allowed)
                    queue.insert(contentsOf: found.prefix(6), at: 0)
                }
                if pair(documents).count >= 2 { break }
            } catch { if Task.isCancelled { return [] } }
        }
        let result = pair(documents)
        if !Task.isCancelled { await cache.put(result, key: key) }
        return result
    }
    private static func parse(_ data: Data, url: URL) -> Document? {
        guard let pdf = PDFDocument(data: data), pdf.pageCount > 0 else { return nil }
        let pages = (0..<min(30, pdf.pageCount)).compactMap { pdf.page(at: $0)?.string }
        let text = pages.joined(separator: "\n")
        guard text.count > 150 else { return nil }
        let first = String(text.prefix(6000)).lowercased()
        let path = url.lastPathComponent.lowercased()
        var identity: String?
        var role: String?
        if let match = captures("^ap([0-9]{2,4})-(frq|sg)-(.+)\\.pdf$", in: path), match.count == 3 {
            identity = "AP|\(match[0])|\(match[2])"
            role = match[1] == "frq" ? "paper" : "guide"
        } else if let code = captures("\\b([a-z][0-9]{3})[ /]([0-9]{2})\\b", in: first),
                  let date = captures("\\b(june|november|january)\\s+(20[0-9]{2})\\b", in: first) {
            identity = "\(url.host ?? "")|\(code.joined(separator: "/"))|\(date.joined(separator: " "))"
            if first.contains("mark scheme") { role = "guide" }
            else if first.contains("instructions") && first.contains("answer") { role = "paper" }
        }
        guard let identity, let role else { return nil }
        let questions = questionPassages(text)
        guard !questions.isEmpty else { return nil }
        return Document(url: url, identity: identity, role: role, passages: questions)
    }
    private static func captures(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let ns = text as NSString
        return (1..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : ns.substring(with: range)
        }
    }
    private static func questionPassages(_ text: String) -> [NoviExamPassage] {
        var chunks: [Int: String] = [:]
        var current: Int?
        for line in text.components(separatedBy: .newlines) {
            let clean = line.trimmingCharacters(in: .whitespaces)
            if let number = captures("^(?:question\\s+([0-9]{1,2})\\b|([0-9]{1,2})\\.\\s)", in: clean) {
                if let value = number.compactMap({ Int($0) }).first, value > 0 && value <= 40 { current = value }
            }
            if let current, (chunks[current]?.count ?? 0) < 6000 { chunks[current, default: ""] += line + "\n" }
        }
        return chunks.keys.sorted().prefix(12).compactMap { number in
            guard let text = chunks[number], text.count > 80 else { return nil }
            return NoviExamPassage(label: "Question \(number)", text: String(text.prefix(6000)))
        }
    }
    private static func pair(_ documents: [Document]) -> [NoviExamSource] {
        for paper in documents where paper.role == "paper" {
            guard let guide = documents.first(where: { $0.role == "guide" && $0.identity == paper.identity }) else { continue }
            let labels = Set(paper.passages.map(\.label)).intersection(guide.passages.map(\.label))
            guard !labels.isEmpty else { continue }
            var marking = NoviExamSource(title: guide.url.lastPathComponent, passages: guide.passages.filter { labels.contains($0.label) })
            marking.referenceRole = "guide"; marking.automaticallyDiscovered = true
            marking.referenceOriginURL = guide.url.absoluteString
            var questions = NoviExamSource(title: paper.url.lastPathComponent, passages: paper.passages.filter { labels.contains($0.label) })
            questions.referenceRole = "paper"; questions.automaticallyDiscovered = true
            questions.referenceOriginURL = paper.url.absoluteString; questions.markingGuideID = marking.id
            return [questions, marking]
        }
        return []
    }
}
