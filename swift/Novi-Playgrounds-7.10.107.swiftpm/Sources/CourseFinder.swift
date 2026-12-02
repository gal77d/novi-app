import SwiftUI
import Foundation
import SafariServices
import UIKit

// MARK: - Course Finder models

enum CourseSubject: String, CaseIterable, Codable, Identifiable, Sendable {
    case medicine = "Medicine", biology = "Biology", biotechnology = "Biotechnology", geneEditing = "Gene Editing"
    case computerScience = "Computer Science", artificialIntelligence = "Artificial Intelligence", machineLearning = "Machine Learning"
    case mathematics = "Mathematics", physics = "Physics", chemistry = "Chemistry", astronomy = "Astronomy", engineering = "Engineering"
    case psychology = "Psychology", business = "Business", law = "Law", humanities = "Humanities", other = "Other"
    var id: String { rawValue }
}

enum CourseLevel: String, CaseIterable, Codable, Identifiable, Sendable {
    case beginner = "Beginner", advancedHighSchool = "Advanced high school", undergraduate = "Undergraduate"
    case advancedUndergraduate = "Advanced undergraduate", graduate = "Graduate", any = "Any level"
    var id: String { rawValue }
}

enum CoursePriceFilter: String, CaseIterable, Codable, Identifiable, Sendable {
    case upTo100 = "Up to $100", upTo300 = "Up to $300", upTo500 = "Up to $500", any = "Any price"
    var id: String { rawValue }
    var ceiling: Double? {
        switch self {
        case .upTo100: return 100
        case .upTo300: return 300
        case .upTo500: return 500
        case .any: return nil
        }
    }
}

enum CourseTimeFilter: String, CaseIterable, Codable, Identifiable, Sendable {
    case twoToTen = "2–10 hours", tenToThirty = "10–30 hours", fortyToSeventy = "40–70 hours", semester = "Semester course"
    var id: String { rawValue }
}

enum CourseCertificateFilter: String, CaseIterable, Codable, Identifiable, Sendable {
    case required = "Certificate required", available = "Certificate available", notRequired = "Certificate not required"
    var id: String { rawValue }
}

enum CourseFormatFilter: String, CaseIterable, Codable, Identifiable, Sendable {
    case selfPaced = "Self-paced", flexible = "Flexible deadlines", scheduled = "Scheduled classes", any = "Any format"
    var id: String { rawValue }
}

enum CourseCertificateStatus: String, Codable, Sendable {
    case included = "Included", optional = "Optional", paidSeparately = "Paid separately", unavailable = "Unavailable", unknown = "Check provider"
}

enum CourseProgressStatus: String, CaseIterable, Codable, Identifiable, Sendable {
    case interested = "Interested", applied = "Applied", inProgress = "In Progress", completed = "Completed", notForMe = "Not for Me"
    var id: String { rawValue }
}

struct VerifiedCourseValue: Codable, Hashable, Sendable {
    var text: String
    var verified: Bool
    static let unknown = VerifiedCourseValue(text: "Check provider", verified: false)
}

struct CourseRecord: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var providerID: String
    var provider: String
    var title: String
    var institution: VerifiedCourseValue
    var subject: VerifiedCourseValue
    var level: VerifiedCourseValue
    var duration: VerifiedCourseValue
    var price: VerifiedCourseValue
    var numericPriceUSD: Double?
    var certificate: CourseCertificateStatus
    var certificateVerified: Bool
    var format: VerifiedCourseValue
    var prerequisites: VerifiedCourseValue
    var language: VerifiedCourseValue
    var rating: Double?
    var ratingCount: Int?
    var ratingVerified: Bool
    // Short verified page/context summary used only for relevance/advising.
    // Optional keeps previously saved courses backwards compatible.
    var overview: String? = nil
    var canonicalURL: URL
    var retrievedAt: Date
    var verifiedFields: Set<String>

    var lastCheckedText: String { retrievedAt.formatted(date: .abbreviated, time: .omitted) }
}

struct CourseFinderFilters: Codable, Sendable {
    var subject: CourseSubject?
    var level: CourseLevel = .any
    var price: CoursePriceFilter = .any
    var time: CourseTimeFilter?
    var certificate: CourseCertificateFilter = .notRequired
    var format: CourseFormatFilter = .any
    var includedProviders: Set<String> = [
        "coursera", "edx", "futurelearn", "openlearn", "harvard", "stanford", "mitocw", "yale",
        "johnshopkins", "rice", "colorado", "imperial", "cambridge", "oxford", "berkeley", "ecornell",
        "michigan", "gatech", "columbia", "penn", "duke", "utaustin", "udacity", "udemy",
        "codecademy", "datacamp", "saylor", "aws", "microsoftlearn", "googlecloudskills",
        "ibmskillsbuild", "nvidia"
    ]
}

private struct CourseFinderSessionSnapshot: Codable, Sendable {
    var query: String
    var filters: CourseFinderFilters
    var results: [CourseRecord]
    var errorMessage: String?
    var coverageText: String?
    var hasSearched: Bool
    var compareIDs: [String]
    var adviceByCourseID: [String: String]
}

private enum CourseFinderSessionCache {
    private static let fileName = "novi-course-finder-session.json"

    private static var url: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(fileName)
    }

    static func load() async -> CourseFinderSessionSnapshot? {
        let fileURL = url
        return await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            return try? JSONDecoder().decode(CourseFinderSessionSnapshot.self, from: data)
        }.value
    }

    static func save(_ snapshot: CourseFinderSessionSnapshot) async {
        let fileURL = url
        await Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }.value
    }

    static func clear() async {
        let fileURL = url
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: fileURL)
        }.value
    }
}

struct SavedCourse: Identifiable, Codable, Hashable, Sendable {
    var id: String { course.id }
    var course: CourseRecord
    var note: String = ""
    var status: CourseProgressStatus = .interested
    var savedAt: Date = .now
}

struct CourseFinderSnapshot: Codable, Sendable {
    var saved: [SavedCourse] = []
    var recentSearches: [String] = []
}

// MARK: - Provider adapter layer

enum CourseSearchDepth: Sendable {
    case fast
    case deep
}

protocol CourseProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    func search(
        query: String,
        variants: [String],
        depth: CourseSearchDepth
    ) async throws -> [CourseRecord]
}

enum CourseProviderError: LocalizedError {
    case unavailable(String)
    case invalidResponse
    var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        case .invalidResponse: return "The course provider returned data Novi could not safely read."
        }
    }
}

private struct ProviderSearchBatch: Sendable {
    let providerID: String
    let providerName: String
    let courses: [CourseRecord]
    let error: String?
}

private enum CourseSearchEvent: Sendable {
    case provider(ProviderSearchBatch)
    case deadline
}

private enum CourseDetailEvent: Sendable {
    case course(CourseRecord?)
    case deadline
}

// Course Finder alone owns these budgets. Cancellation also stops nested page fetches.
private enum CourseSearchBudget {
    static func run<Value: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw CourseProviderError.unavailable("This course source took too long to respond.")
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }
}

private struct CourseResearchPlan: Sendable {
    let primary: [String]
    let secondary: [String]

    var all: [String] {
        var seen = Set<String>()
        return (primary + secondary).filter {
            let key = CourseHTML.normalizedText($0)
            guard !key.isEmpty, seen.insert(key).inserted else { return false }
            return true
        }
    }
}

private struct ProviderHTMLPage: Sendable {
    let url: URL
    let html: String
}

private struct HTMLCourseCandidate {
    let title: String
    let url: URL
    let context: String
}

private enum CourseHTML {
    static func fetch(_ url: URL, providerName: String) async throws -> String {
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.cachePolicy = .reloadRevalidatingCacheData
        request.setValue(
            "Mozilla/5.0 (iPad; CPU OS 26_0 like Mac OS X) AppleWebKit/605.1.15 Version/26.0 Mobile/15E148 Safari/604.1 NoviCourseFinder/1.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw CourseProviderError.unavailable("\(providerName) did not return a web response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CourseProviderError.unavailable("\(providerName) returned HTTP \(http.statusCode).")
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw CourseProviderError.invalidResponse
        }
        return html
    }

    static func isLikelyCoursePageURL(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        let blockedExtensions = [
            ".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg", ".ico",
            ".css", ".js", ".json", ".xml", ".pdf", ".zip", ".mp4", ".webm"
        ]
        if blockedExtensions.contains(where: { path.hasSuffix($0) }) { return false }
        let blockedFragments = ["/image/", "/images/", "/img/", "/assets/", "/static/", "/media/"]
        if blockedFragments.contains(where: { path.contains($0) }) { return false }
        return true
    }

    static func candidates(
        in html: String,
        baseURL: URL,
        allowedHosts: [String],
        pathHints: [String]
    ) -> [HTMLCourseCandidate] {
        let pattern = #"<a\b[^>]*href\s*=\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var output: [HTMLCourseCandidate] = []

        for match in matches {
            guard match.numberOfRanges >= 3 else { continue }
            let href = ns.substring(with: match.range(at: 1))
            let rawTitle = ns.substring(with: match.range(at: 2))
            guard let title = humanTitle(rawTitle) else { continue }

            let url: URL?
            if href.hasPrefix("http://") || href.hasPrefix("https://") {
                url = URL(string: href)
            } else {
                url = URL(string: href, relativeTo: baseURL)?.absoluteURL
            }
            guard let url, let host = url.host?.lowercased() else { continue }
            guard allowedHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { continue }
            guard isLikelyCoursePageURL(url) else { continue }

            let lowerPath = url.path.lowercased()
            guard pathHints.isEmpty || pathHints.contains(where: { lowerPath.contains($0.lowercased()) }) else { continue }

            let key = url.absoluteString
            guard seen.insert(key).inserted else { continue }

            let contextRadius = 420
            let location = match.range.location
            let start = max(0, location - contextRadius)
            let end = min(ns.length, location + match.range.length + contextRadius)
            let context = clean(ns.substring(with: NSRange(location: start, length: end - start)))
            output.append(HTMLCourseCandidate(title: title, url: url, context: context))
        }
        return output
    }

    // Modern course catalogues often render visible cards with JavaScript, so the
    // course URLs can exist in embedded page data even when there is no literal
    // <a> element in the server HTML. Read those provider-owned URLs too. This is
    // still provider-page discovery; Novi never scrapes a search-engine results page.
    static func embeddedCandidates(
        in html: String,
        baseURL: URL,
        allowedHosts: [String],
        pathHints: [String]
    ) -> [HTMLCourseCandidate] {
        guard !pathHints.isEmpty else { return [] }
        let normalized = html
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\u002F", with: "/", options: .caseInsensitive)
            .replacingOccurrences(of: "&amp;", with: "&")
        let ns = normalized as NSString
        var seen = Set<String>()
        var output: [HTMLCourseCandidate] = []

        for hint in pathHints {
            let escapedHint = NSRegularExpression.escapedPattern(for: hint)
            let pattern = #"(?:https?://[^\"'<>\s]+)?"# + escapedHint + #"[^\"'<>\s?#]*"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: normalized, range: NSRange(location: 0, length: ns.length)) {
                var raw = ns.substring(with: match.range)
                raw = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ,]})"))
                let url: URL?
                if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
                    url = URL(string: raw)
                } else {
                    url = URL(string: raw, relativeTo: baseURL)?.absoluteURL
                }
                guard let url, let host = url.host?.lowercased(),
                      allowedHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { continue }
                guard isLikelyCoursePageURL(url) else { continue }
                let lowerPath = url.path.lowercased()
                guard pathHints.contains(where: { lowerPath.contains($0.lowercased()) }) else { continue }
                guard seen.insert(url.absoluteString).inserted else { continue }

                let pieces = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
                let slug = pieces.last ?? url.lastPathComponent
                let inferred = slug
                    .removingPercentEncoding?
                    .replacingOccurrences(of: "-", with: " ")
                    .replacingOccurrences(of: "_", with: " ") ?? slug
                let title = inferred.split(whereSeparator: { $0.isWhitespace }).map { token in
                    let t = String(token)
                    return t.count <= 3 ? t.uppercased() : t.prefix(1).uppercased() + t.dropFirst()
                }.joined(separator: " ")
                guard isPlausibleCourseTitle(title) else { continue }

                let radius = 520
                let start = max(0, match.range.location - radius)
                let end = min(ns.length, match.range.location + match.range.length + radius)
                let context = clean(ns.substring(with: NSRange(location: start, length: end - start)))
                output.append(HTMLCourseCandidate(title: title, url: url, context: context))
            }
        }
        return output
    }

    static func mergedCandidates(
        in html: String,
        baseURL: URL,
        allowedHosts: [String],
        pathHints: [String]
    ) -> [HTMLCourseCandidate] {
        var seen = Set<String>()
        return (candidates(in: html, baseURL: baseURL, allowedHosts: allowedHosts, pathHints: pathHints) +
                embeddedCandidates(in: html, baseURL: baseURL, allowedHosts: allowedHosts, pathHints: pathHints))
            .filter { seen.insert($0.url.absoluteString).inserted }
    }

    static func paginationURLs(
        in html: String,
        baseURL: URL,
        allowedHosts: [String]
    ) -> [URL] {
        let pattern = #"<a\b[^>]*href\s*=\s*[\"']([^\"']+)[\"'][^>]*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }

        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var output: [URL] = []

        for match in matches where match.numberOfRanges > 1 {
            let href = ns.substring(with: match.range(at: 1))
            let resolved: URL?
            if href.hasPrefix("http://") || href.hasPrefix("https://") {
                resolved = URL(string: href)
            } else {
                resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL
            }

            guard let url = resolved,
                  let host = url.host?.lowercased(),
                  allowedHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
                continue
            }

            let value = url.absoluteString.lowercased()
            let looksPaged =
                value.contains("page=") ||
                value.contains("page/") ||
                value.contains("p=") ||
                value.contains("offset=") ||
                value.contains("start=") ||
                value.contains("from=")

            guard looksPaged, seen.insert(url.absoluteString).inserted else { continue }
            output.append(url)
            if output.count >= 8 { break }
        }

        return output
    }

    static func clean(_ value: String) -> String {
        var result = value
            .replacingOccurrences(of: #"<script\b[^>]*>.*?</script>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<style\b[^>]*>.*?</style>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\u0026", with: "&", options: .caseInsensitive)
            .replacingOccurrences(of: "\\u003C", with: "<", options: .caseInsensitive)
            .replacingOccurrences(of: "\\u003E", with: ">", options: .caseInsensitive)
            .replacingOccurrences(of: "\\/", with: "/")

        // Provider pages frequently double-encode entities (for example &amp;quot;).
        // Decode several passes so internal HTML state can never leak into a title.
        let entities: [(String, String)] = [
            ("&amp;", "&"), ("&quot;", "\""), ("&#034;", "\""),
            ("&#039;", "'"), ("&#39;", "'"), ("&apos;", "'"),
            ("&nbsp;", " "), ("&ndash;", "–"), ("&mdash;", "—"),
            ("&lt;", "<"), ("&gt;", ">")
        ]
        for _ in 0..<4 {
            let before = result
            for pair in entities { result = result.replacingOccurrences(of: pair.0, with: pair.1, options: .caseInsensitive) }
            if result == before { break }
        }
        result = result.replacingOccurrences(of: #"&#x[0-9A-Fa-f]+;"#, with: " ", options: .regularExpression)
        result = result.replacingOccurrences(of: #"&#\d+;"#, with: " ", options: .regularExpression)
        return result.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Provider pages often place JSON-LD immediately after a visible label. That data is
    /// useful to the parser but must never appear in a student-facing course card.
    static func safeHumanText(_ raw: String, maximumLength: Int = 240) -> String? {
        var value = clean(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let lower = value.lowercased()
        let machineMarkers = [
            "\"@type\"", "reviewbody", "datepublished", "ratingvalue",
            "reviewcount", "@context", "schema.org", "\":{", "\":["
        ]
        guard !machineMarkers.contains(where: { lower.contains($0) }) else { return nil }
        let structureCount = value.filter { "{}[]".contains($0) }.count
        guard structureCount < 4,
              !(structureCount >= 2 && value.contains("\":")),
              value.filter({ $0 == "\"" }).count < 4 else { return nil }

        value = value.replacingOccurrences(
            of: #"^(prerequisites?|recommended background|prior knowledge)\s*[:\-]?\s*"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 2 else { return nil }
        if value.count > maximumLength {
            value = String(value.prefix(maximumLength)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return value
    }

    static func isPlausibleCourseTitle(_ raw: String) -> Bool {
        let title = clean(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.count >= 4, title.count <= 180, title.rangeOfCharacter(from: .letters) != nil else { return false }
        let lower = title.lowercased()
        let blocked = [
            "indexname", "indexposition", "listindex", "namespace", "objectid", "queryid",
            "schematype", "frontend", "consumerproducts", "searchcard", "heavyranker",
            "algolia", "clickanalytics", "eventname", "tracking", "analytics", "__next_data__",
            "application/ld+json", "&quot;", "\"action\"", "\"query\""
        ]
        if blocked.contains(where: { lower.contains($0) }) { return false }
        if [".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg", ".ico"].contains(where: { lower.contains($0) }) { return false }
        if title.filter({ $0 == "{" || $0 == "}" || $0 == "[" || $0 == "]" }).count >= 2 { return false }
        if title.filter({ $0 == ":" || $0 == ";" }).count > 6 { return false }
        let words = title.split(whereSeparator: { $0.isWhitespace })
        if words.count > 28 { return false }
        return true
    }

    static func humanTitle(_ raw: String) -> String? {
        let value = clean(raw)
            .replacingOccurrences(of: #"\s+[|–—-]\s+(Coursera|edX|Harvard University|Harvard Online|MIT OpenCourseWare|Open Yale Courses|Stanford Online)$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return isPlausibleCourseTitle(value) ? value : nil
    }

    static func jsonLDTitle(from html: String) -> String? {
        let pattern = #"<script\b[^>]*type\s*=\s*[\"']application/ld\+json[\"'][^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))

        func findCourseName(_ value: Any) -> String? {
            if let dict = value as? [String: Any] {
                let typeValue = dict["@type"]
                let types: [String]
                if let one = typeValue as? String { types = [one] }
                else if let many = typeValue as? [String] { types = many }
                else { types = [] }
                if types.contains(where: { $0.localizedCaseInsensitiveContains("course") }),
                   let name = (dict["name"] as? String) ?? (dict["headline"] as? String),
                   let cleanName = humanTitle(name) { return cleanName }
                for child in dict.values {
                    if let found = findCourseName(child) { return found }
                }
            } else if let array = value as? [Any] {
                for child in array {
                    if let found = findCourseName(child) { return found }
                }
            }
            return nil
        }

        for match in matches where match.numberOfRanges > 1 {
            let raw = ns.substring(with: match.range(at: 1))
            guard let data = raw.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            if let title = findCourseName(json) { return title }
        }
        return nil
    }

    static func firstMatch(_ pattern: String, in html: String, group: Int = 1, options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > group else { return nil }
        let range = match.range(at: group)
        guard range.location != NSNotFound else { return nil }
        return ns.substring(with: range)
    }

    static func pageTitle(from html: String, fallback: String, url: URL) -> String {
        if let structured = jsonLDTitle(from: html) { return structured }

        let metaPatterns = [
            #"<meta[^>]+property\s*=\s*[\"']og:title[\"'][^>]+content\s*=\s*[\"']([^\"']+)[\"']"#,
            #"<meta[^>]+content\s*=\s*[\"']([^\"']+)[\"'][^>]+property\s*=\s*[\"']og:title[\"']"#,
            #"<meta[^>]+name\s*=\s*[\"']twitter:title[\"'][^>]+content\s*=\s*[\"']([^\"']+)[\"']"#,
            #"<meta[^>]+content\s*=\s*[\"']([^\"']+)[\"'][^>]+name\s*=\s*[\"']twitter:title[\"']"#,
            #"<h1[^>]*>(.*?)</h1>"#,
            #"<title[^>]*>(.*?)</title>"#
        ]
        for pattern in metaPatterns {
            if let raw = firstMatch(pattern, in: html), let value = humanTitle(raw) { return value }
        }
        if let value = humanTitle(fallback) { return value }

        let slug = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? url.deletingPathExtension().lastPathComponent
        let inferred = slug.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").capitalized
        return humanTitle(inferred) ?? "Course"
    }

    static func metadataText(from html: String) -> String {
        var pieces: [String] = []
        if let metaRegex = try? NSRegularExpression(pattern: #"<meta\b[^>]*content\s*=\s*[\"']([^\"']+)[\"'][^>]*>"#, options: [.caseInsensitive]) {
            let ns = html as NSString
            for match in metaRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
                pieces.append(ns.substring(with: match.range(at: 1)))
            }
        }
        if let jsonRegex = try? NSRegularExpression(pattern: #"<script\b[^>]*type\s*=\s*[\"']application/ld\+json[\"'][^>]*>(.*?)</script>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = html as NSString
            for match in jsonRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges > 1 {
                pieces.append(ns.substring(with: match.range(at: 1)))
            }
        }
        return clean(pieces.joined(separator: " ").replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "\\u0026", with: "&"))
    }

    static func institution(from html: String) -> VerifiedCourseValue? {
        let patterns = [
            #"\"(?:provider|sourceOrganization|author)\"\s*:\s*\{[^{}]{0,500}?\"name\"\s*:\s*\"([^\"]{2,120})\""#,
            #"(?:Offered by|Institution|University)\s*[:\-]?\s*([A-Z][A-Za-z0-9&.,'’ -]{2,100})"#
        ]
        for pattern in patterns {
            if let raw = firstMatch(pattern, in: html), !raw.isEmpty {
                return .init(text: clean(raw), verified: true)
            }
        }
        return nil
    }

    static func richerPrice(from html: String, context: String) -> (VerifiedCourseValue, Double?) {
        let metadata = metadataText(from: html)
        let combined = metadata + " " + context
        let lower = combined.lowercased()
        if lower.contains("enroll for free") || lower.contains("free enrollment") || lower.contains("free course") || lower.contains("free to audit") || lower.contains("audit for free") {
            return (.init(text: "Free access available", verified: true), 0)
        }
        let jsonPatterns = [
            #"\"priceCurrency\"\s*:\s*\"USD\"[^{}]{0,160}?\"price\"\s*:\s*\"?([0-9]+(?:\.[0-9]{1,2})?)"#,
            #"\"price\"\s*:\s*\"?([0-9]+(?:\.[0-9]{1,2})?)\"?[^{}]{0,160}?\"priceCurrency\"\s*:\s*\"USD\""#
        ]
        for pattern in jsonPatterns {
            if let raw = firstMatch(pattern, in: html), let n = Double(raw) {
                return (.init(text: n == 0 ? "Free" : "$\(raw)", verified: true), n)
            }
        }
        return price(from: combined)
    }

    static func richerRating(from html: String, context: String) -> (Double?, Int?, Bool) {
        let patterns = [
            #"\"ratingValue\"\s*:\s*\"?([0-5](?:\.[0-9]+)?)\"?[^{}]{0,180}?\"(?:ratingCount|reviewCount)\"\s*:\s*\"?([0-9][0-9,]*)"#,
            #"\"(?:ratingCount|reviewCount)\"\s*:\s*\"?([0-9][0-9,]*)\"?[^{}]{0,180}?\"ratingValue\"\s*:\s*\"?([0-5](?:\.[0-9]+)?)"#
        ]
        for (i, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) else { continue }
            let a = Range(m.range(at: 1), in: html).map { String(html[$0]) }
            let b = Range(m.range(at: 2), in: html).map { String(html[$0]) }
            let ratingString = i == 0 ? a : b
            let countString = i == 0 ? b : a
            if let ratingString, let countString, let r = Double(ratingString), let c = Int(countString.replacingOccurrences(of: ",", with: "")) {
                return (r, c, true)
            }
        }
        return rating(from: metadataText(from: html) + " " + context)
    }

    static func normalizedTokens(_ query: String) -> [String] {
        let stop: Set<String> = ["a", "an", "the", "for", "of", "to", "in", "on", "with", "and", "course", "courses", "intro", "introductory"]
        return query.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stop.contains($0) }
    }

    static func normalizedText(_ value: String) -> String {
        value.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func containsTerm(_ term: String, in text: String) -> Bool {
        let termTokens = normalizedText(term).split(separator: " ").map(String.init)
        guard !termTokens.isEmpty else { return false }
        let textTokens = normalizedText(text).split(separator: " ").map(String.init)
        if termTokens.count == 1 { return Set(textTokens).contains(termTokens[0]) }
        return normalizedText(text).contains(termTokens.joined(separator: " "))
    }

    // Each group is one concept the user's query requires. A multi-concept query
    // such as "machine learning for medicine" must match BOTH concepts, not merely
    // one loose word somewhere in the title.
    static func conceptGroups(for query: String) -> [[String]] {
        let q = " " + normalizedText(query) + " "
        var groups: [[String]] = []
        func add(_ values: [String]) { groups.append(values) }

        if q.contains(" gene editing ") || q.contains(" genome editing ") || q.contains(" crispr ") || q.contains(" genetic engineering ") {
            add(["gene editing", "genome editing", "crispr", "crispr cas", "genetic engineering", "gene engineering"])
        } else if q.contains(" gene therapy ") {
            add(["gene therapy", "genetic medicine", "genomic medicine"])
        }
        if q.contains(" neuroscience ") || q.contains(" neurobiology ") || q.contains(" cognitive neuroscience ") {
            add(["neuroscience", "neurobiology", "cognitive neuroscience", "neural science", "neurosciences"])
        }
        if q.contains(" machine learning ") || q.contains(" artificial intelligence ") || q.contains(" ai ") || q.contains(" deep learning ") {
            add(["machine learning", "artificial intelligence", "ai", "deep learning", "neural networks"])
        }
        if q.contains(" medicine ") || q.contains(" medical ") || q.contains(" clinical ") {
            add(["medicine", "medical", "clinical", "biomedical", "healthcare"])
        }
        if q.contains(" python ") {
            add(["python"])
        } else if q.contains(" computer science ") || q.contains(" programming ") || q.contains(" computational thinking ") {
            add(["computer science", "programming", "algorithms", "algorithm", "software engineering", "computational thinking", "data structures", "operating systems", "computer architecture", "databases", "database", "web development", "software development", "python", "java", "javascript", "theory of computation", "computer networks"])
        }
        if q.contains(" biotechnology ") || q.contains(" biotech ") {
            add(["biotechnology", "bioengineering", "biotech"])
        }
        if q.contains(" astronomy ") || q.contains(" astrophysics ") || q.contains(" cosmology ") {
            add(["astronomy", "astrophysics", "cosmology"])
        }
        if q.contains(" chemistry ") {
            add(["chemistry", "chemical science"])
        }
        if q.contains(" physics ") {
            add(["physics", "physical science"])
        }
        return groups
    }

    static func expandedTerms(for query: String) -> [[String]] {
        let groups = conceptGroups(for: query)
        return groups.isEmpty ? normalizedTokens(query).map { [$0] } : groups
    }

    static func titleMatches(title: String, query: String) -> Bool {
        guard isPlausibleCourseTitle(title) else { return false }
        let cleanQuery = normalizedText(query)
        let normalizedTitle = normalizedText(title)
        if !cleanQuery.isEmpty && normalizedTitle.contains(cleanQuery) { return true }

        let concepts = conceptGroups(for: query)
        if !concepts.isEmpty {
            // Every concept explicitly present in the query must be represented.
            return concepts.allSatisfy { group in group.contains(where: { containsTerm($0, in: title) }) }
        }

        let tokens = normalizedTokens(query)
        guard !tokens.isEmpty else { return false }
        let matched = tokens.filter { containsTerm($0, in: title) }.count
        if tokens.count == 1 { return matched == 1 }
        let required = max(2, Int(ceil(Double(tokens.count) * 0.67)))
        return matched >= required
    }

    static func contentMatches(title: String, context: String, query: String) -> Bool {
        guard isPlausibleCourseTitle(title) else { return false }

        let cleanQuery = normalizedText(query)
        let normalizedTitle = normalizedText(title)
        let normalizedContext = normalizedText(context)
        if !cleanQuery.isEmpty && (normalizedTitle.contains(cleanQuery) || normalizedContext.contains(cleanQuery)) {
            return true
        }

        let concepts = conceptGroups(for: query)
        if !concepts.isEmpty {
            return concepts.allSatisfy { group in
                group.contains { term in
                    containsTerm(term, in: title) || containsTerm(term, in: context)
                }
            }
        }

        let tokens = normalizedTokens(query)
        guard !tokens.isEmpty else { return false }
        let matched = tokens.filter { token in
            containsTerm(token, in: title) || containsTerm(token, in: context)
        }.count
        if tokens.count == 1 { return matched == 1 }
        let required = max(2, Int(ceil(Double(tokens.count) * 0.55)))
        return matched >= required
    }

    static func relevanceScore(title: String, context: String, query: String) -> Int {
        guard isPlausibleCourseTitle(title) else { return -100 }
        let cleanQuery = normalizedText(query)
        let normalizedTitle = normalizedText(title)
        let normalizedContext = normalizedText(context)

        var score = 0
        if !cleanQuery.isEmpty && normalizedTitle.contains(cleanQuery) {
            score += 95
        } else if !cleanQuery.isEmpty && normalizedContext.contains(cleanQuery) {
            score += 55
        }

        let concepts = conceptGroups(for: query)
        if !concepts.isEmpty {
            var supportedConcepts = 0
            for group in concepts {
                let titleHit = group.contains { containsTerm($0, in: title) }
                let contextHit = group.contains { containsTerm($0, in: context) }
                if titleHit {
                    score += 40
                    supportedConcepts += 1
                } else if contextHit {
                    score += 24
                    supportedConcepts += 1
                }
            }
            if supportedConcepts == concepts.count {
                score += 22
            } else {
                score -= 35
            }
        }

        let rawTokens = normalizedTokens(query)
        if !rawTokens.isEmpty {
            let titleHits = rawTokens.filter { containsTerm($0, in: title) }.count
            let contextHits = rawTokens.filter { containsTerm($0, in: context) }.count
            score += Int((Double(titleHits) / Double(rawTokens.count)) * 38.0)
            score += Int((Double(contextHits) / Double(rawTokens.count)) * 18.0)
        }
        return score
    }

    // Final eligibility uses the original goal, never the discovery aliases or site navigation.
    static func confirmedTopicMatch(title: String, overview: String, query: String) -> Bool {
        guard isPlausibleCourseTitle(title) else { return false }
        let summary = String(overview.prefix(850))
        let goal = normalizedText(query)
        if containsTerm("computer science", in: goal) {
            let computingTitles = conceptGroups(for: "computer science").flatMap { $0 }
            guard computingTitles.contains(where: { containsTerm($0, in: title) }) else { return false }
        }
        return contentMatches(title: title, context: summary, query: query)
    }

    static func researchContentMatches(
        title: String,
        context: String,
        originalQuery: String,
        variants: [String]
    ) -> Bool {
        if contentMatches(title: title, context: context, query: originalQuery) {
            return true
        }

        var semanticHits = 0
        var seen = Set<String>()

        for variant in variants.prefix(14) {
            let key = normalizedText(variant)
            guard !key.isEmpty,
                  key != normalizedText(originalQuery),
                  seen.insert(key).inserted else {
                continue
            }

            if contentMatches(title: title, context: context, query: variant) {
                semanticHits += 1

                // Two independently useful academic phrasings are enough evidence
                // that a differently named course still belongs to the user's topic.
                if semanticHits >= 2 {
                    return true
                }

                // A direct title phrase is stronger than a single contextual mention.
                if normalizedText(title).contains(key), key.count >= 6 {
                    return true
                }
            }
        }

        return false
    }

    static func researchRelevanceScore(
        title: String,
        context: String,
        originalQuery: String,
        variants: [String]
    ) -> Int {
        var best = relevanceScore(
            title: title,
            context: context,
            query: originalQuery
        )

        var alternateScores: [Int] = []
        var seen = Set<String>()

        for variant in variants.prefix(14) {
            let key = normalizedText(variant)
            guard !key.isEmpty,
                  key != normalizedText(originalQuery),
                  seen.insert(key).inserted else {
                continue
            }

            let score = relevanceScore(
                title: title,
                context: context,
                query: variant
            )
            if score > 0 {
                alternateScores.append(score)
            }
        }

        alternateScores.sort(by: >)

        if let first = alternateScores.first {
            // Related terminology can rescue a differently named course, but it
            // receives a small discount relative to an exact original-query match.
            best = max(best, first - 10)
        }

        if alternateScores.count >= 2 {
            let combined = (alternateScores[0] + alternateScores[1]) / 2
            best = max(best, combined - 6)
        }

        return best
    }

    // Read the matching Course object, rather than offers/ratings for unrelated page items.
    static func structuredCourse(in html: String, title: String) -> [String: Any]? {
        let pattern = #"<script\b[^>]*type\s*=\s*[\"']application/ld\+json[\"'][^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
        let ns = html as NSString
        var courses: [[String: Any]] = []
        func visit(_ object: Any) {
            if let dict = object as? [String: Any] {
                let types = (dict["@type"] as? [String]) ?? [dict["@type"] as? String ?? ""]
                if types.contains(where: { $0 == "Course" || $0.hasSuffix("/Course") }) { courses.append(dict) }
                for value in dict.values { visit(value) }
            } else if let array = object as? [Any] {
                for value in array { visit(value) }
            }
        }
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard let data = ns.substring(with: match.range(at: 1)).data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            visit(json)
        }
        let key = normalizedText(title)
        return courses.first { normalizedText($0["name"] as? String ?? "") == key }
    }

    static func structuredText(_ value: Any?) -> String? {
        if let text = value as? String { return safeHumanText(text) }
        if let dict = value as? [String: Any] { return structuredText(dict["name"] ?? dict["text"] ?? dict["targetName"]) }
        if let array = value as? [Any] {
            let values = array.compactMap { structuredText($0) }
            return values.isEmpty ? nil : values.joined(separator: ", ")
        }
        return nil
    }

    static func structuredDuration(_ value: Any?) -> VerifiedCourseValue? {
        guard let raw = value as? String else { return nil }
        if !raw.hasPrefix("P") {
            let parsed = duration(from: raw)
            return parsed.verified ? parsed : nil
        }
        let pattern = #"^P(?:(\d+(?:\.\d+)?)Y)?(?:(\d+(?:\.\d+)?)M)?(?:(\d+(?:\.\d+)?)W)?(?:(\d+(?:\.\d+)?)D)?(?:T(?:(\d+(?:\.\d+)?)H)?(?:(\d+(?:\.\d+)?)M)?)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) else { return nil }
        let units = ["years", "months", "weeks", "days", "hours", "minutes"]
        var parts: [String] = []
        for index in 1...6 {
            if let range = Range(match.range(at: index), in: raw) { parts.append("\(raw[range]) \(units[index - 1])") }
        }
        return parts.isEmpty ? nil : .init(text: parts.joined(separator: " "), verified: true)
    }

    static func researchDetails(for original: CourseRecord, query: String) async -> CourseRecord? {
        guard !Task.isCancelled else { return nil }
        guard let html = try? await fetch(original.canonicalURL, providerName: original.provider) else {
            // Retain facts verified during discovery if the same page cannot be refreshed.
            return Task.isCancelled ? nil : original
        }
        let structured = structuredCourse(in: html, title: original.title)
        let mainHTML = firstMatch(#"<main\b[^>]*>(.*?)</main>"#, in: html) ?? html
        let visible = clean(mainHTML)
        let description = structuredText(structured?["description"])
            ?? safeHumanText(firstMatch(#"<meta[^>]+name\s*=\s*[\"']description[\"'][^>]+content\s*=\s*[\"']([^\"']+)[\"']"#, in: html) ?? "", maximumLength: 850)
        guard researchContentMatches(title: original.title, context: description ?? visible, originalQuery: query, variants: searchVariants(for: query)) else { return nil }
        var course = original
        if let description { course.overview = String(description.prefix(850)) }
        let context = (description ?? "") + " " + visible
        let courseLevel = structuredText(structured?["educationalLevel"])
        if let courseLevel {
            let normalized = level(from: courseLevel)
            course.level = normalized.verified ? normalized : .init(text: courseLevel, verified: true)
        }
        else { let parsed = level(from: context); if parsed.verified { course.level = parsed } }
        if let required = structuredDuration(structured?["timeRequired"]) { course.duration = required }
        else { let parsed = duration(from: context); if parsed.verified { course.duration = parsed } }
        if let prerequisite = structuredText(structured?["coursePrerequisites"]) { course.prerequisites = .init(text: prerequisite, verified: true) }
        else { let parsed = prerequisites(from: context); if parsed.verified { course.prerequisites = parsed } }
        if let language = structuredText(structured?["inLanguage"]) {
            course.language = .init(text: Locale.current.localizedString(forLanguageCode: language) ?? language, verified: true)
        } else { let parsed = self.language(from: context); if parsed.verified { course.language = parsed } }
        let instances: [[String: Any]] = (structured?["hasCourseInstance"] as? [[String: Any]])
            ?? (structured?["hasCourseInstance"] as? [String: Any]).map { [$0] } ?? []
        let modes = instances.compactMap { structuredText($0["courseMode"]) }
        if !modes.isEmpty { course.format = .init(text: Array(Set(modes)).sorted().joined(separator: ", "), verified: true) }
        else { let parsed = format(from: context); if parsed.verified { course.format = parsed } }
        if let provider = structuredText(structured?["provider"]) { course.institution = .init(text: provider, verified: true) }
        var offers: [[String: Any]] = []
        for value in [structured?["offers"]] + instances.map({ $0["offers"] }) {
            if let offer = value as? [String: Any] { offers.append(offer) }
            if let array = value as? [[String: Any]] { offers.append(contentsOf: array) }
        }
        let priced = offers.compactMap { offer -> (Double, String)? in
            let amount = (offer["price"] as? NSNumber)?.doubleValue ?? Double(offer["price"] as? String ?? "")
            guard let amount, amount >= 0, let currency = offer["priceCurrency"] as? String else { return nil }
            return (amount, currency.uppercased())
        }
        if let price = priced.first, priced.allSatisfy({ $0.1 == price.1 }), let lowest = priced.min(by: { $0.0 < $1.0 }) {
            let prefix = priced.count > 1 ? "From " : ""
            course.price = .init(text: lowest.0 == 0 ? "Free course access" : String(format: "%@%@ %.2f", prefix, lowest.1, lowest.0), verified: true)
            course.numericPriceUSD = lowest.1 == "USD" ? lowest.0 : nil
        } else {
            // Do not interpret 'enrol for free' as proof that the full course is free.
            let labelledPrice = firstMatch(#"(?:Tuition|Course fee|Price|Cost)\s*[:\-]?\s*((?:\$|£|€)\s*[0-9][0-9,]*(?:\.[0-9]{1,2})?)"#, in: visible)
            let priceContext = (description ?? "") + " " + (labelledPrice ?? "")
            let parsed = price(from: priceContext)
            course.price = parsed.0
            course.numericPriceUSD = parsed.1
            if !course.price.verified { course.verifiedFields.remove("price") }
        }
        let cert = certificate(from: context)
        if cert.1 { course.certificate = cert.0; course.certificateVerified = true }
        if let aggregate = structured?["aggregateRating"] as? [String: Any] {
            let rating = (aggregate["ratingValue"] as? NSNumber)?.doubleValue ?? Double(aggregate["ratingValue"] as? String ?? "")
            let count = (aggregate["ratingCount"] as? NSNumber)?.intValue ?? Int(aggregate["ratingCount"] as? String ?? "")
            let best = (aggregate["bestRating"] as? NSNumber)?.doubleValue ?? Double(aggregate["bestRating"] as? String ?? "") ?? 5
            if let rating, let count, count > 0, best == 5, rating >= 0, rating <= 5 {
                course.rating = rating; course.ratingCount = count; course.ratingVerified = true
            }
        }
        for (key, value) in [("institution", course.institution), ("level", course.level), ("duration", course.duration), ("price", course.price), ("format", course.format), ("prerequisites", course.prerequisites), ("language", course.language)] where value.verified {
            course.verifiedFields.insert(key)
        }
        if course.certificateVerified { course.verifiedFields.insert("certificate") }
        if course.ratingVerified { course.verifiedFields.insert("rating") }
        course.retrievedAt = Date()
        return course
    }

    static func price(from context: String) -> (VerifiedCourseValue, Double?) {
        let lower = context.lowercased()
        if lower.contains("free course") || lower.contains("free online") || lower.contains("free digital") || lower.contains("free to audit") {
            return (.init(text: "Free option available", verified: true), 0)
        }
        let patterns = [
            #"\$\s?([0-9][0-9,]*(?:\.[0-9]{1,2})?)"#,
            #"£\s?([0-9][0-9,]*(?:\.[0-9]{1,2})?)"#,
            #"€\s?([0-9][0-9,]*(?:\.[0-9]{1,2})?)"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: context, range: NSRange(context.startIndex..., in: context)),
                  let range = Range(match.range(at: 0), in: context) else { continue }
            let text = String(context[range])
            let digits = text.filter { $0.isNumber || $0 == "." }
            let numericUSD = text.contains("$") ? Double(digits) : nil
            return (.init(text: text, verified: true), numericUSD)
        }
        return (.unknown, nil)
    }

    static func duration(from context: String) -> VerifiedCourseValue {
        let patterns = [
            #"\b\d{1,3}\s*(?:–|-|to)\s*\d{1,3}\s*(?:hours?|hrs?|weeks?|months?)\b"#,
            #"\b\d{1,3}\s*(?:hours?|hrs?|weeks?|months?)\b(?:\s+\d{1,2}\s*(?:hours?|hrs?)\s+per\s+week)?"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: context, range: NSRange(context.startIndex..., in: context)),
                  let range = Range(match.range(at: 0), in: context) else { continue }
            return .init(text: String(context[range]), verified: true)
        }
        return .unknown
    }

    static func rating(from context: String) -> (Double?, Int?, Bool) {
        let pattern = #"\b([0-5](?:\.[0-9])?)\s*\(([0-9][0-9,]*)\s+(?:reviews?|ratings?)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: context, range: NSRange(context.startIndex..., in: context)),
              let ratingRange = Range(match.range(at: 1), in: context),
              let countRange = Range(match.range(at: 2), in: context) else {
            return (nil, nil, false)
        }
        let rating = Double(context[ratingRange])
        let count = Int(context[countRange].replacingOccurrences(of: ",", with: ""))
        return (rating, count, rating != nil && count != nil)
    }

    static func certificate(from context: String) -> (CourseCertificateStatus, Bool) {
        let lower = context.lowercased()
        if lower.contains("certificate included") || lower.contains("certificate of completion included") {
            return (.included, true)
        }
        if lower.contains("paid certificate") || lower.contains("certificate upgrade") || lower.contains("certificate available for purchase") {
            return (.paidSeparately, true)
        }
        if lower.contains("certificate available") || lower.contains("digital certificate") || lower.contains("certificate of completion") {
            return (.optional, true)
        }
        if lower.contains("no certificate") {
            return (.unavailable, true)
        }
        return (.unknown, false)
    }

    static func level(from context: String) -> VerifiedCourseValue {
        let lower = context.lowercased()
        if lower.contains("advanced undergraduate") { return .init(text: CourseLevel.advancedUndergraduate.rawValue, verified: true) }
        if lower.contains("undergraduate") { return .init(text: CourseLevel.undergraduate.rawValue, verified: true) }
        if lower.contains("graduate") || lower.contains("postgraduate") { return .init(text: CourseLevel.graduate.rawValue, verified: true) }
        if lower.contains("advanced") { return .init(text: "Advanced", verified: true) }
        if lower.contains("intermediate") { return .init(text: "Intermediate", verified: true) }
        if lower.contains("beginner") || lower.contains("introductory") { return .init(text: CourseLevel.beginner.rawValue, verified: true) }
        return .unknown
    }

    static func format(from context: String) -> VerifiedCourseValue {
        let lower = context.lowercased()
        if lower.contains("self-paced") || lower.contains("self paced") { return .init(text: CourseFormatFilter.selfPaced.rawValue, verified: true) }
        if lower.contains("flexible deadline") || lower.contains("flexible learning") { return .init(text: CourseFormatFilter.flexible.rawValue, verified: true) }
        if lower.contains("online live") || lower.contains("live online") || lower.contains("scheduled") { return .init(text: CourseFormatFilter.scheduled.rawValue, verified: true) }
        if lower.contains("online") { return .init(text: "Online", verified: true) }
        return .unknown
    }


    static func language(from context: String) -> VerifiedCourseValue {
        let lower = context.lowercased()
        if lower.contains("language: english") || lower.contains("taught in english") || lower.contains("course language english") || lower.contains("english language") {
            return .init(text: "English", verified: true)
        }
        if lower.contains("language: spanish") || lower.contains("taught in spanish") { return .init(text: "Spanish", verified: true) }
        if lower.contains("language: french") || lower.contains("taught in french") { return .init(text: "French", verified: true) }
        return .unknown
    }

    static func prerequisites(from context: String) -> VerifiedCourseValue {
        let lower = context.lowercased()
        let noPrereq = ["no prerequisites", "no prerequisite", "no prior experience required", "no previous experience required", "no prior knowledge required"]
        if noPrereq.contains(where: { lower.contains($0) }) {
            return .init(text: "None stated", verified: true)
        }
        let markers = ["prerequisites", "prerequisite", "prior knowledge", "recommended background", "you should know"]
        for marker in markers {
            guard let range = lower.range(of: marker) else { continue }
            let start = range.lowerBound
            let tail = context[start...]
            let snippet = String(tail.prefix(220))
                .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
                .first.map(String.init) ?? String(tail.prefix(220))
            if let cleaned = safeHumanText(snippet), cleaned.count >= 2 {
                return .init(text: cleaned, verified: true)
            }
        }
        return .unknown
    }


    // Public robots.txt + sitemap discovery lets Novi discover provider-owned
    // course pages without writing a custom HTML parser for every institution.
    // It never touches search-engine result pages.
    static func sitemapCandidates(
        baseURL: URL,
        allowedHosts: [String],
        pathHints: [String],
        query: String,
        searchQueries: [String] = [],
        providerName: String
    ) async -> [HTMLCourseCandidate] {
        let hosts = Array(Set(([baseURL.host].compactMap { $0 } + allowedHosts))).prefix(4)
        var sitemapURLs: [URL] = []

        await withTaskGroup(of: [URL].self) { group in
            for host in hosts {
                group.addTask {
                    var found: [URL] = []
                    if let robotsURL = URL(string: "https://\(host)/robots.txt"),
                       let robots = try? await fetch(robotsURL, providerName: providerName) {
                        for line in robots.components(separatedBy: .newlines) {
                            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.lowercased().hasPrefix("sitemap:"),
                               let rawPart = trimmed.split(separator: ":", maxSplits: 1).last,
                               let url = URL(string: String(rawPart).trimmingCharacters(in: .whitespacesAndNewlines)) {
                                found.append(url)
                            }
                        }
                    }
                    if let u = URL(string: "https://\(host)/sitemap.xml") { found.append(u) }
                    if let u = URL(string: "https://\(host)/sitemap_index.xml") { found.append(u) }
                    return found
                }
            }
            for await urls in group { sitemapURLs.append(contentsOf: urls) }
        }

        var seenSitemaps = Set<String>()
        sitemapURLs = sitemapURLs.filter { seenSitemaps.insert($0.absoluteString).inserted }
        var xmlPages: [String] = []

        await withTaskGroup(of: String?.self) { group in
            for url in sitemapURLs.prefix(12) {
                group.addTask { try? await fetch(url, providerName: providerName) }
            }
            for await page in group { if let page { xmlPages.append(page) } }
        }

        var childMaps: [URL] = []
        for xml in xmlPages {
            let locs = sitemapLocations(in: xml)
            let xmlLocs = locs.filter { $0.path.lowercased().hasSuffix(".xml") || $0.absoluteString.lowercased().contains("sitemap") }
            let preferred = xmlLocs.filter {
                let v = $0.absoluteString.lowercased()
                return v.contains("course") || v.contains("learn") || v.contains("training") || v.contains("catalog") || v.contains("education")
            }
            childMaps.append(contentsOf: preferred.isEmpty ? Array(xmlLocs.prefix(4)) : Array(preferred.prefix(10)))
        }
        var childSeen = Set<String>()
        childMaps = childMaps.filter { childSeen.insert($0.absoluteString).inserted }
        if !childMaps.isEmpty {
            await withTaskGroup(of: String?.self) { group in
                for url in childMaps.prefix(16) { group.addTask { try? await fetch(url, providerName: providerName) } }
                for await page in group { if let page { xmlPages.append(page) } }
            }
        }

        let allQueries = [query] + searchQueries
        let groups = allQueries.flatMap { expandedTerms(for: $0) }
        let tokens = Array(Set(allQueries.flatMap { normalizedTokens($0) }))
        var seenURLs = Set<String>()
        var output: [HTMLCourseCandidate] = []
        for xml in xmlPages {
            for url in sitemapLocations(in: xml) {
                guard let candidateHost = url.host?.lowercased(),
                      allowedHosts.contains(where: { candidateHost == $0 || candidateHost.hasSuffix("." + $0) }),
                      isLikelyCoursePageURL(url) else { continue }
                let lowerPath = url.path.lowercased()
                if !pathHints.isEmpty && !pathHints.contains(where: { lowerPath.contains($0.lowercased()) }) { continue }
                let decoded = (url.absoluteString.removingPercentEncoding ?? url.absoluteString).lowercased()
                let semanticHit = groups.contains { group in group.contains(where: { decoded.contains($0) }) }
                let tokenHit = tokens.contains(where: { decoded.contains($0) })
                guard semanticHit || tokenHit else { continue }
                guard seenURLs.insert(url.absoluteString).inserted else { continue }

                let slug = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? url.deletingPathExtension().lastPathComponent
                let title = slug.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").capitalized
                if isPlausibleCourseTitle(title) {
                    output.append(HTMLCourseCandidate(title: title, url: url, context: url.absoluteString))
                }
                if output.count >= 120 { return output }
            }
        }
        return output
    }

    static func sitemapLocations(in xml: String) -> [URL] {
        let pattern = #"<loc>\s*([^<]+?)\s*</loc>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = xml as NSString
        return regex.matches(in: xml, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            let raw = ns.substring(with: match.range(at: 1))
                .replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return URL(string: raw)
        }
    }

    static func searchVariants(for query: String) -> [String] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = normalizedText(clean)
        var variants: [String] = [clean]

        let broad = normalizedTokens(clean).joined(separator: " ")
        if !broad.isEmpty { variants.append(broad) }

        let intentWords: Set<String> = [
            "intro", "introduction", "introductory", "beginner", "beginners",
            "fundamentals", "fundamental", "advanced", "intermediate",
            "course", "courses", "class", "classes", "learn", "learning",
            "online", "certificate", "certification"
        ]
        let intentFree = clean.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !intentWords.contains($0) }
            .joined(separator: " ")
        if !intentFree.isEmpty { variants.append(intentFree) }

        // Generic phrase decomposition helps on topics that Novi has never seen before.
        let tokens = normalizedTokens(clean)
        if tokens.count >= 2 {
            variants.append(tokens.prefix(2).joined(separator: " "))
            variants.append(tokens.suffix(2).joined(separator: " "))
        }
        if tokens.count >= 3 {
            variants.append(tokens.prefix(3).joined(separator: " "))
        }

        // Broad academic alias groups. These are discovery terms only: the final
        // relevance gate still scores every returned course against the ORIGINAL query.
        let aliasGroups: [([String], [String])] = [
            (["gene editing", "genome editing", "crispr", "genetic engineering"],
             ["CRISPR", "genome engineering", "genetic engineering", "genome editing", "molecular genetics", "genomics"]),
            (["computer science", "programming", "coding"],
             ["computer science", "programming", "algorithms", "software engineering", "computational thinking", "data structures", "operating systems"]),
            (["artificial intelligence", "machine learning", " ai ", "deep learning"],
             ["artificial intelligence", "machine learning", "deep learning", "neural networks", "data science"]),
            (["cybersecurity", "cyber security", "information security"],
             ["cybersecurity", "information security", "network security", "ethical hacking", "security engineering"]),
            (["data science", "statistics", "analytics"],
             ["data science", "statistics", "data analytics", "statistical learning", "data analysis"]),
            (["investing", "investment", "stocks", "portfolio"],
             ["investing", "investment management", "portfolio management", "equities", "financial markets", "valuation"]),
            (["finance", "financial"],
             ["finance", "corporate finance", "financial markets", "valuation", "accounting"]),
            (["economics", "economic"],
             ["economics", "microeconomics", "macroeconomics", "econometrics", "economic policy"]),
            (["business", "management"],
             ["business", "management", "strategy", "operations", "leadership"]),
            (["marketing"],
             ["marketing", "digital marketing", "consumer behavior", "brand strategy"]),
            (["entrepreneurship", "startup"],
             ["entrepreneurship", "startups", "venture creation", "innovation", "business models"]),
            (["law", "legal"],
             ["law", "legal studies", "jurisprudence", "public law", "international law"]),
            (["politics", "political science", "government"],
             ["political science", "government", "public policy", "comparative politics", "political theory"]),
            (["international relations", "foreign policy"],
             ["international relations", "foreign policy", "global affairs", "international politics"]),
            (["history", "historical"],
             ["history", "historical studies", "world history", "social history"]),
            (["philosophy", "ethics"],
             ["philosophy", "ethics", "moral philosophy", "political philosophy"]),
            (["literature", "writing", "creative writing"],
             ["literature", "creative writing", "academic writing", "fiction", "poetry"]),
            (["art history", "art", "visual arts"],
             ["art history", "visual arts", "fine art", "museum studies"]),
            (["design", "graphic design", "ux", "ui"],
             ["design", "graphic design", "user experience", "interaction design", "design thinking"]),
            (["psychology", "psychological"],
             ["psychology", "cognitive psychology", "social psychology", "behavioral science"]),
            (["sociology", "social science"],
             ["sociology", "social science", "social research", "society"]),
            (["education", "teaching", "pedagogy"],
             ["education", "teaching", "pedagogy", "learning science", "instructional design"]),
            (["medicine", "medical", "clinical"],
             ["medicine", "medical science", "clinical science", "health sciences", "biomedical"]),
            (["public health"],
             ["public health", "epidemiology", "global health", "population health"]),
            (["nursing"],
             ["nursing", "clinical nursing", "healthcare", "patient care"]),
            (["biology", "biological"],
             ["biology", "life sciences", "cell biology", "molecular biology"]),
            (["genetics", "genomics"],
             ["genetics", "genomics", "molecular genetics", "human genetics"]),
            (["biotechnology", "biotech"],
             ["biotechnology", "bioengineering", "bioprocessing", "molecular biology"]),
            (["neuroscience", "neurobiology", "brain"],
             ["neuroscience", "neurobiology", "cognitive neuroscience", "neural science"]),
            (["chemistry", "chemical"],
             ["chemistry", "organic chemistry", "inorganic chemistry", "physical chemistry", "chemical science"]),
            (["physics", "physical science"],
             ["physics", "mechanics", "electromagnetism", "quantum physics", "thermodynamics"]),
            (["astronomy", "astrophysics", "space"],
             ["astronomy", "astrophysics", "cosmology", "space science"]),
            (["mathematics", "math", "maths"],
             ["mathematics", "calculus", "linear algebra", "discrete mathematics", "mathematical methods"]),
            (["engineering"],
             ["engineering", "engineering design", "systems engineering"]),
            (["mechanical engineering"],
             ["mechanical engineering", "mechanics", "thermodynamics", "manufacturing"]),
            (["electrical engineering", "electronics"],
             ["electrical engineering", "electronics", "circuits", "signal processing"]),
            (["civil engineering"],
             ["civil engineering", "structures", "construction engineering", "transportation"]),
            (["environment", "environmental", "climate", "sustainability"],
             ["environmental science", "climate science", "sustainability", "climate change"]),
            (["architecture"],
             ["architecture", "architectural design", "built environment", "urban design"]),
            (["language", "linguistics"],
             ["linguistics", "language studies", "applied linguistics"]),
            (["music"],
             ["music", "music theory", "composition", "music production"]),
            (["sql", "database"],
             ["SQL", "databases", "database systems", "data management"]),
            (["cloud", "cloud computing"],
             ["cloud computing", "AWS", "Azure", "Google Cloud", "distributed systems"]),
            (["web development", "web programming"],
             ["web development", "frontend development", "backend development", "full stack"]),
            (["mobile development", "ios", "android"],
             ["mobile development", "iOS development", "Android development", "app development"])
        ]

        for group in aliasGroups {
            let triggers = group.0
            if triggers.contains(where: { trigger in
                let normalizedTrigger = normalizedText(trigger)
                return !normalizedTrigger.isEmpty && lower.contains(normalizedTrigger)
            }) {
                variants.append(contentsOf: group.1)
            }
        }

        var seen = Set<String>()
        return variants.filter {
            let key = normalizedText($0)
            guard !key.isEmpty, seen.insert(key).inserted else { return false }
            return true
        }
    }

    static func subject(in text: String) -> CourseSubject? {
        let t = text.lowercased()
        let map: [(CourseSubject, [String])] = [
            (.geneEditing, ["gene edit", "crispr", "genome editing"]), (.machineLearning, ["machine learning", "deep learning", "neural network"]),
            (.artificialIntelligence, ["artificial intelligence", "generative ai", " ai "]), (.computerScience, ["computer science", "programming", "python", "software", "coding"]),
            (.medicine, ["medicine", "medical", "clinical", "healthcare", "health"]), (.biotechnology, ["biotech", "biotechnology"]), (.biology, ["biology", "cell", "genetic", "dna", "genomic"]),
            (.astronomy, ["astronomy", "astrophysics", "cosmology", "universe"]), (.physics, ["physics", "quantum", "mechanics"]),
            (.chemistry, ["chemistry", "chemical", "organic chemistry"]), (.mathematics, ["mathematics", "maths", "calculus", "algebra"]),
            (.engineering, ["engineering"]), (.psychology, ["psychology", "cognition", "mental health"]), (.business, ["business", "finance", "management"]),
            (.law, ["law", "legal"]), (.humanities, ["history", "literature", "philosophy", "arts"])
        ]
        return map.first(where: { $0.1.contains(where: t.contains) })?.0
    }
}

private struct WebCatalogueProvider: CourseProvider {
    let id: String
    let displayName: String
    let institution: String?
    let baseURL: URL
    let allowedHosts: [String]
    let pathHints: [String]
    let searchURL: @Sendable (String) -> URL?

    func search(
        query: String,
        variants: [String],
        depth: CourseSearchDepth
    ) async throws -> [CourseRecord] {
        var plannedQueries: [String] = []
        var querySeen = Set<String>()

        for value in [query] + variants {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = CourseHTML.normalizedText(clean)
            guard !key.isEmpty, querySeen.insert(key).inserted else { continue }
            plannedQueries.append(clean)
            let queryLimit = depth == .fast ? 4 : 7
            if plannedQueries.count >= queryLimit { break }
        }

        if plannedQueries.isEmpty {
            plannedQueries = [query]
        }

        var pages: [ProviderHTMLPage] = []
        var pageURLSeen = Set<String>()

        func fetchSearchPages(_ terms: ArraySlice<String>) async -> [ProviderHTMLPage] {
            var urls: [URL] = []
            var seen = Set<String>()

            for term in terms {
                if let url = searchURL(term),
                   seen.insert(url.absoluteString).inserted,
                   pageURLSeen.insert(url.absoluteString).inserted {
                    urls.append(url)
                }
            }

            return await withTaskGroup(
                of: ProviderHTMLPage?.self,
                returning: [ProviderHTMLPage].self
            ) { group in
                for url in urls {
                    group.addTask {
                        do {
                            let html = try await CourseHTML.fetch(url, providerName: displayName)
                            return ProviderHTMLPage(url: url, html: html)
                        } catch {
                            return nil
                        }
                    }
                }

                var output: [ProviderHTMLPage] = []
                for await page in group {
                    if let page { output.append(page) }
                }
                return output
            }
        }

        let primaryLimit = depth == .fast ? 3 : 4
        let primaryEnd = min(primaryLimit, plannedQueries.count)
        pages.append(contentsOf: await fetchSearchPages(plannedQueries[0..<primaryEnd]))
        try Task.checkCancellation()

        func buildCandidates(from sourcePages: [ProviderHTMLPage]) -> [HTMLCourseCandidate] {
            var seen = Set<String>()
            var output: [HTMLCourseCandidate] = []

            for page in sourcePages {
                let found = CourseHTML.mergedCandidates(
                    in: page.html,
                    baseURL: page.url,
                    allowedHosts: allowedHosts,
                    pathHints: pathHints
                )
                for candidate in found where seen.insert(candidate.url.absoluteString).inserted {
                    output.append(candidate)
                }
            }

            return output
        }

        var candidates = buildCandidates(from: pages)

        // A second query wave runs only when the first few search phrases did not
        // expose enough of the catalogue. This keeps ordinary searches responsive
        // while allowing obscure topics to expand much more deeply.
        if depth == .deep,
           candidates.count < 24,
           plannedQueries.count > primaryEnd {
            let secondaryEnd = min(primaryEnd + 3, plannedQueries.count)
            pages.append(
                contentsOf: await fetchSearchPages(plannedQueries[primaryEnd..<secondaryEnd])
            )
            candidates = buildCandidates(from: pages)
        }

        try Task.checkCancellation()

        // Follow provider pagination when the search HTML exposes real next/result pages.
        var paginationURLs: [URL] = []
        if depth == .deep {
            var paginationSeen = Set<String>()
            for page in pages {
                for url in CourseHTML.paginationURLs(
                    in: page.html,
                    baseURL: page.url,
                    allowedHosts: allowedHosts
                ) where paginationSeen.insert(url.absoluteString).inserted {
                    paginationURLs.append(url)
                    if paginationURLs.count >= 5 { break }
                }
                if paginationURLs.count >= 5 { break }
            }
        }

        if !paginationURLs.isEmpty {
            let extraPages = await withTaskGroup(
                of: ProviderHTMLPage?.self,
                returning: [ProviderHTMLPage].self
            ) { group in
                for url in paginationURLs {
                    group.addTask {
                        do {
                            let html = try await CourseHTML.fetch(url, providerName: displayName)
                            return ProviderHTMLPage(url: url, html: html)
                        } catch {
                            return nil
                        }
                    }
                }

                var output: [ProviderHTMLPage] = []
                for await page in group {
                    if let page { output.append(page) }
                }
                return output
            }

            pages.append(contentsOf: extraPages)
            candidates = buildCandidates(from: pages)
        }

        // Sparse/JS-heavy providers get public sitemap catalogue discovery too.
        if depth == .deep && candidates.count < 28 {
            let sitemap = await CourseHTML.sitemapCandidates(
                baseURL: baseURL,
                allowedHosts: allowedHosts,
                pathHints: pathHints,
                query: query,
                searchQueries: Array(plannedQueries.prefix(7)),
                providerName: displayName
            )

            var seen = Set(candidates.map { $0.url.absoluteString })
            for candidate in sitemap where seen.insert(candidate.url.absoluteString).inserted {
                candidates.append(candidate)
            }
        }

        guard !pages.isEmpty || !candidates.isEmpty else {
            throw CourseProviderError.unavailable("\(displayName) could not be reached for this search.")
        }

        // Discovery is deliberately permissive. Verification below is stricter.
        let ranked = candidates
            .filter {
                CourseHTML.researchContentMatches(
                    title: $0.title,
                    context: $0.context,
                    originalQuery: query,
                    variants: plannedQueries
                )
            }
            .map {
                (
                    $0,
                    CourseHTML.researchRelevanceScore(
                        title: $0.title,
                        context: $0.context,
                        originalQuery: query,
                        variants: plannedQueries
                    )
                )
            }
            .filter { $0.1 >= 34 }
            .sorted { lhs, rhs in
                if lhs.1 == rhs.1 {
                    return lhs.0.title.localizedCaseInsensitiveCompare(rhs.0.title) == .orderedAscending
                }
                return lhs.1 > rhs.1
            }

        let verificationLimit = depth == .fast ? 6 : 12
        let top = Array(ranked.prefix(verificationLimit))
        let now = Date()

        // Verify canonical pages in bounded groups. Fast discovery verifies only
        // the strongest candidates; deep mode expands that pool selectively.
        var enrichedRows: [(Int, HTMLCourseCandidate, String, String?)] = []
        let detailBatchSize = depth == .fast ? 12 : 12
        var detailStart = 0

        while detailStart < top.count {
            try Task.checkCancellation()
            let detailEnd = min(detailStart + detailBatchSize, top.count)
            let batch = Array(top[detailStart..<detailEnd])

            let rows = await withTaskGroup(
                of: (Int, HTMLCourseCandidate, String, String?).self,
                returning: [(Int, HTMLCourseCandidate, String, String?)].self
            ) { group in
                for (offset, pair) in batch.enumerated() {
                    let index = detailStart + offset
                    let candidate = pair.0

                    group.addTask {
                        do {
                            let detailHTML = try await CourseHTML.fetch(
                                candidate.url,
                                providerName: displayName
                            )
                            try Task.checkCancellation()
                            let detailText = CourseHTML.clean(detailHTML)
                            let metadata = CourseHTML.metadataText(from: detailHTML)
                            return (
                                index,
                                candidate,
                                candidate.context + " " + detailText + " " + metadata,
                                detailHTML
                            )
                        } catch {
                            return (index, candidate, candidate.context, nil)
                        }
                    }
                }

                var output: [(Int, HTMLCourseCandidate, String, String?)] = []
                for await row in group {
                    output.append(row)
                }
                return output
            }

            enrichedRows.append(contentsOf: rows)
            detailStart = detailEnd
        }

        enrichedRows.sort { $0.0 < $1.0 }

        return enrichedRows.compactMap { _, candidate, context, detailHTML in
            guard detailHTML != nil,
                  CourseHTML.isLikelyCoursePageURL(candidate.url) else { return nil }

            let resolvedTitle: String?
            if let detailHTML {
                resolvedTitle = CourseHTML.pageTitle(
                    from: detailHTML,
                    fallback: candidate.title,
                    url: candidate.url
                )
            } else {
                resolvedTitle = CourseHTML.humanTitle(candidate.title)
            }

            guard let resolvedTitle,
                  resolvedTitle != "Course",
                  CourseHTML.isPlausibleCourseTitle(resolvedTitle) else {
                return nil
            }

            let relevanceContext: String
            if let detailHTML {
                relevanceContext =
                    CourseHTML.clean(detailHTML) + " " +
                    CourseHTML.metadataText(from: detailHTML)
            } else {
                relevanceContext = candidate.context
            }

            guard CourseHTML.researchContentMatches(
                title: resolvedTitle,
                context: relevanceContext,
                originalQuery: query,
                variants: plannedQueries
            ) else {
                return nil
            }

            let finalRelevance = CourseHTML.researchRelevanceScore(
                title: resolvedTitle,
                context: relevanceContext,
                originalQuery: query,
                variants: plannedQueries
            )
            guard finalRelevance >= 42 else { return nil }

            let price = detailHTML.map {
                CourseHTML.richerPrice(from: $0, context: context)
            } ?? CourseHTML.price(from: context)

            let rating = detailHTML.map {
                CourseHTML.richerRating(from: $0, context: context)
            } ?? CourseHTML.rating(from: context)

            let certificate = CourseHTML.certificate(from: context)
            let detectedSubject =
                CourseHTML.subject(in: resolvedTitle) ??
                CourseHTML.subject(in: context)
            let detectedLevel = CourseHTML.level(from: context)
            let detectedFormat = CourseHTML.format(from: context)
            let duration = CourseHTML.duration(from: context)
            let prerequisites = CourseHTML.prerequisites(from: context)
            let language = CourseHTML.language(from: context)
            let overview: String? = {
                let source = detailHTML.map { CourseHTML.metadataText(from: $0) } ?? candidate.context
                let clean = source.trimmingCharacters(in: .whitespacesAndNewlines)
                return clean.isEmpty ? nil : String(clean.prefix(850))
            }()

            var verified: Set<String> = ["provider", "title", "canonicalURL"]

            let resolvedInstitution =
                institution.map {
                    VerifiedCourseValue(text: $0, verified: true)
                } ??
                detailHTML.flatMap {
                    CourseHTML.institution(from: $0)
                } ??
                .unknown

            if resolvedInstitution.verified { verified.insert("institution") }
            if detectedSubject != nil { verified.insert("subject") }
            if price.0.verified { verified.insert("price") }
            if duration.verified { verified.insert("duration") }
            if detectedLevel.verified { verified.insert("level") }
            if detectedFormat.verified { verified.insert("format") }
            if certificate.1 { verified.insert("certificate") }
            if prerequisites.verified { verified.insert("prerequisites") }
            if language.verified { verified.insert("language") }
            if rating.2 { verified.insert("rating") }

            return CourseRecord(
                id: "\(id):\(candidate.url.absoluteString)",
                providerID: id,
                provider: displayName,
                title: resolvedTitle,
                institution: resolvedInstitution,
                subject: detectedSubject.map {
                    .init(text: $0.rawValue, verified: true)
                } ?? .unknown,
                level: detectedLevel,
                duration: duration,
                price: price.0,
                numericPriceUSD: price.1,
                certificate: certificate.0,
                certificateVerified: certificate.1,
                format: detectedFormat,
                prerequisites: prerequisites,
                language: language,
                rating: rating.0,
                ratingCount: rating.1,
                ratingVerified: rating.2,
                overview: overview,
                canonicalURL: candidate.url,
                retrievedAt: now,
                verifiedFields: verified
            )
        }
    }
}


private struct StanfordExploreCoursesProvider: CourseProvider {
    let id = "stanford"
    let displayName = "Stanford"

    private struct StanfordCandidate: Sendable {
        let code: String
        let title: String
        let context: String
    }

    func search(
        query: String,
        variants: [String],
        depth: CourseSearchDepth
    ) async throws -> [CourseRecord] {
        var planned: [String] = []
        var seenQueries = Set<String>()

        for value in [query] + variants {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = CourseHTML.normalizedText(clean)
            guard !key.isEmpty, seenQueries.insert(key).inserted else { continue }
            planned.append(clean)
            let queryLimit = depth == .fast ? 3 : 6
            if planned.count >= queryLimit { break }
        }

        if planned.isEmpty {
            planned = [query]
        }

        var candidates: [StanfordCandidate] = []
        var remainingPageBudget = depth == .fast ? 2 : 6

        // ExploreCourses gets a strict global page budget so Stanford remains deep
        // without dominating the entire Course Finder runtime.
        for variant in planned {
            if remainingPageBudget <= 0 { break }
            try Task.checkCancellation()
            let encoded =
                variant.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ??
                variant

            var consecutiveEmptyPages = 0
            let pageLimit = min(depth == .fast ? 3 : 6, remainingPageBudget)

            for page in 0..<pageLimit {
                if remainingPageBudget <= 0 { break }
                remainingPageBudget -= 1
                guard let url = URL(
                    string:
                        "https://explorecourses.stanford.edu/m_search?q=\(encoded)" +
                        "&filter-coursestatus-Active=on&page=\(page)"
                ) else {
                    continue
                }

                guard let html = try? await CourseHTML.fetch(
                    url,
                    providerName: displayName
                ) else {
                    if page == 0 { break }
                    consecutiveEmptyPages += 1
                    if consecutiveEmptyPages >= 2 { break }
                    continue
                }

                let pageCourses = parseCourses(in: html)
                if pageCourses.isEmpty {
                    consecutiveEmptyPages += 1
                } else {
                    consecutiveEmptyPages = 0
                    candidates.append(contentsOf: pageCourses)
                }

                if page == 0 {
                    let estimated = estimatedPageCount(in: html)
                    if estimated <= 1 && pageCourses.count < 8 {
                        break
                    }
                }

                if consecutiveEmptyPages >= 2 {
                    break
                }
            }
        }

        guard !candidates.isEmpty else {
            throw CourseProviderError.unavailable(
                "Stanford ExploreCourses could not be reached for this search."
            )
        }

        var seen = Set<String>()
        let unique = candidates.filter { candidate in
            let key =
                candidate.code.lowercased() + "|" +
                CourseHTML.normalizedText(candidate.title)
            return seen.insert(key).inserted
        }

        let relevant = unique
            .filter {
                CourseHTML.researchContentMatches(
                    title: $0.title,
                    context: $0.context,
                    originalQuery: query,
                    variants: planned
                )
            }
            .map {
                (
                    $0,
                    CourseHTML.researchRelevanceScore(
                        title: $0.title,
                        context: $0.context,
                        originalQuery: query,
                        variants: planned
                    )
                )
            }
            .filter { $0.1 >= 34 }
            .sorted { lhs, rhs in
                if lhs.1 == rhs.1 {
                    return lhs.0.title.localizedCaseInsensitiveCompare(rhs.0.title) == .orderedAscending
                }
                return lhs.1 > rhs.1
            }

        let now = Date()

        // Keep many distinct Stanford classes. The course code is part of the ID,
        // so similar course titles do not collapse into one result.
        let resultLimit = depth == .fast ? 30 : 60
        return relevant.prefix(resultLimit).compactMap { pair in
            let candidate = pair.0
            let exactQuery =
                candidate.code.addingPercentEncoding(
                    withAllowedCharacters: .urlQueryAllowed
                ) ?? candidate.code

            guard let url = URL(
                string:
                    "https://explorecourses.stanford.edu/m_search?q=\(exactQuery)" +
                    "&filter-coursestatus-Active=on"
            ) else {
                return nil
            }

            let detectedSubject =
                CourseHTML.subject(in: candidate.title) ??
                CourseHTML.subject(in: candidate.context)
            let detectedLevel = CourseHTML.level(from: candidate.context)
            let duration = CourseHTML.duration(from: candidate.context)
            let prerequisites = CourseHTML.prerequisites(from: candidate.context)
            let language = CourseHTML.language(from: candidate.context)

            var verified: Set<String> = [
                "provider", "title", "institution", "canonicalURL"
            ]
            if detectedSubject != nil { verified.insert("subject") }
            if detectedLevel.verified { verified.insert("level") }
            if duration.verified { verified.insert("duration") }
            if prerequisites.verified { verified.insert("prerequisites") }
            if language.verified { verified.insert("language") }

            return CourseRecord(
                id:
                    "stanford:\(candidate.code):" +
                    CourseHTML.normalizedText(candidate.title),
                providerID: id,
                provider: displayName,
                title: candidate.title,
                institution: .init(
                    text: "Stanford University",
                    verified: true
                ),
                subject: detectedSubject.map {
                    .init(text: $0.rawValue, verified: true)
                } ?? .unknown,
                level: detectedLevel,
                duration: duration,
                price: .unknown,
                numericPriceUSD: nil,
                certificate: .unknown,
                certificateVerified: false,
                format: .init(
                    text: "Scheduled classes",
                    verified: true
                ),
                prerequisites: prerequisites,
                language: language,
                rating: nil,
                ratingCount: nil,
                ratingVerified: false,
                overview: String(candidate.context.prefix(850)),
                canonicalURL: url,
                retrievedAt: now,
                verifiedFields: verified
            )
        }
    }

    private func estimatedPageCount(in html: String) -> Int {
        let text = CourseHTML.clean(html)
        let pattern = #"(?:of|/)[ ]*([0-9]{1,4})[ ]+results"#
        if let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive]
        ),
           let match = regex.firstMatch(
                in: text,
                range: NSRange(text.startIndex..., in: text)
           ),
           match.numberOfRanges > 1,
           let range = Range(match.range(at: 1), in: text),
           let total = Int(text[range]) {
            return Int(ceil(Double(total) / 10.0))
        }
        return 1
    }

    private func parseCourses(in html: String) -> [StanfordCandidate] {
        let headingPattern = #"<h2[^>]*>(.*?)</h2>"#
        guard let regex = try? NSRegularExpression(
            pattern: headingPattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return []
        }

        let ns = html as NSString
        let matches = regex.matches(
            in: html,
            range: NSRange(location: 0, length: ns.length)
        )
        var output: [StanfordCandidate] = []

        for (index, match) in matches.enumerated()
        where match.numberOfRanges > 1 {
            let headingRaw = ns.substring(with: match.range(at: 1))
            let heading = CourseHTML.clean(headingRaw)
            guard let parsed = parseHeading(heading) else { continue }

            let start = match.range.location
            let nextStart =
                index + 1 < matches.count
                ? matches[index + 1].range.location
                : min(ns.length, start + 5_600)
            let length = min(max(0, nextStart - start), 5_600)
            let block =
                length > 0
                ? CourseHTML.clean(
                    ns.substring(
                        with: NSRange(location: start, length: length)
                    )
                )
                : heading

            output.append(
                StanfordCandidate(
                    code: parsed.code,
                    title: parsed.fullTitle,
                    context: block
                )
            )
        }

        return output
    }

    private func parseHeading(
        _ heading: String
    ) -> (code: String, fullTitle: String)? {
        let pattern =
            #"^([A-Z]{2,8}[ ]*[0-9]{1,4}[A-Z]?)\s*:\s*(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                in: heading,
                range: NSRange(heading.startIndex..., in: heading)
              ),
              match.numberOfRanges > 2,
              let codeRange = Range(match.range(at: 1), in: heading),
              let titleRange = Range(match.range(at: 2), in: heading) else {
            return nil
        }

        let code = String(heading[codeRange])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = String(heading[titleRange])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard CourseHTML.isPlausibleCourseTitle(name) else { return nil }
        return (code, code + ": " + name)
    }
}


private enum CourseProviders {
    static func encoded(_ query: String) -> String {
        query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
    }

    private static func source(
        _ id: String,
        _ name: String,
        institution: String? = nil,
        base: String,
        hosts: [String],
        hints: [String],
        search: @escaping @Sendable (String) -> URL?
    ) -> any CourseProvider {
        WebCatalogueProvider(
            id: id,
            displayName: name,
            institution: institution,
            baseURL: URL(string: base)!,
            allowedHosts: hosts,
            pathHints: hints,
            searchURL: search
        )
    }

    // One generic adapter, broad source registry. New courses on these sites are
    // discovered from provider search/catalog pages and public sitemaps; Novi does
    // not need a bespoke parser per university.
    static let all: [any CourseProvider] = [
        source("coursera", "Coursera", base: "https://www.coursera.org", hosts: ["coursera.org"], hints: ["/learn/", "/specializations/", "/professional-certificates/", "/degrees/"]) {
            URL(string: "https://www.coursera.org/search?query=\(encoded($0))")
        },
        source("edx", "edX", base: "https://www.edx.org", hosts: ["edx.org"], hints: ["/learn/", "/certificates/", "/executive-education/"]) {
            URL(string: "https://www.edx.org/search?q=\(encoded($0))")
        },
        source("futurelearn", "FutureLearn", base: "https://www.futurelearn.com", hosts: ["futurelearn.com"], hints: ["/courses/"]) {
            URL(string: "https://www.futurelearn.com/search?q=\(encoded($0))")
        },
        source("openlearn", "OpenLearn", institution: "The Open University", base: "https://www.open.edu", hosts: ["open.edu"], hints: ["/openlearn/"]) { _ in
            URL(string: "https://www.open.edu/openlearn/free-courses/full-catalogue")
        },
        source("harvard", "Harvard", institution: "Harvard University", base: "https://pll.harvard.edu", hosts: ["pll.harvard.edu"], hints: ["/course/"]) {
            URL(string: "https://pll.harvard.edu/catalog?keywords=\(encoded($0))")
        },
        StanfordExploreCoursesProvider(),
        source("mitocw", "MIT OpenCourseWare", institution: "Massachusetts Institute of Technology", base: "https://ocw.mit.edu", hosts: ["ocw.mit.edu"], hints: ["/courses/", "/course-lists/", "/collections/"]) {
            URL(string: "https://ocw.mit.edu/search/?q=\(encoded($0))")
        },
        source("yale", "Open Yale Courses", institution: "Yale University", base: "https://oyc.yale.edu", hosts: ["oyc.yale.edu"], hints: []) { _ in
            URL(string: "https://oyc.yale.edu/courses")
        },
        source("johnshopkins", "Johns Hopkins", institution: "Johns Hopkins University", base: "https://ep.jhu.edu", hosts: ["ep.jhu.edu", "publichealth.jhu.edu", "coursera.org"], hints: ["/courses/", "/degree-certificates-courses/", "/learn/", "/specializations/"]) {
            URL(string: "https://ep.jhu.edu/courses/?search=\(encoded($0))")
        },
        source("rice", "Rice Online", institution: "Rice University", base: "https://online.rice.edu", hosts: ["online.rice.edu", "coursera.org", "edx.org"], hints: ["/courses", "/learn/", "/specializations/"]) {
            URL(string: "https://online.rice.edu/courses?search=\(encoded($0))")
        },
        source("colorado", "CU Boulder Online", institution: "University of Colorado Boulder", base: "https://www.colorado.edu", hosts: ["colorado.edu", "catalog.colorado.edu", "coursera.org"], hints: ["/online/", "/courses-a-z/", "/learn/", "/specializations/"]) {
            URL(string: "https://www.colorado.edu/search?search=\(encoded($0))")
        },
        source("imperial", "Imperial", institution: "Imperial College London", base: "https://www.imperial.ac.uk", hosts: ["imperial.ac.uk"], hints: ["/lifelong-learning/", "/study/courses/", "/business-school/"]) {
            URL(string: "https://www.imperial.ac.uk/search/?query=\(encoded($0))")
        },
        source("cambridge", "Cambridge Online", institution: "University of Cambridge", base: "https://www.ice.cam.ac.uk", hosts: ["ice.cam.ac.uk"], hints: ["/course/", "/courses/"]) {
            URL(string: "https://www.ice.cam.ac.uk/courses/search?search_api_views_fulltext=\(encoded($0))")
        },
        source("oxford", "Oxford Lifelong Learning", institution: "University of Oxford", base: "https://lifelong-learning.ox.ac.uk", hosts: ["lifelong-learning.ox.ac.uk"], hints: ["/courses/", "/course/"]) { _ in
            URL(string: "https://lifelong-learning.ox.ac.uk/about/online-courses/about/online-courses")
        },
        source("berkeley", "UC Berkeley Extension", institution: "University of California, Berkeley", base: "https://extension.berkeley.edu", hosts: ["extension.berkeley.edu"], hints: ["/courses/", "/search/"]) { _ in
            URL(string: "https://extension.berkeley.edu/courses/")
        },
        source("ecornell", "eCornell", institution: "Cornell University", base: "https://ecornell.cornell.edu", hosts: ["ecornell.cornell.edu"], hints: ["/courses/", "/certificates/"]) { _ in
            URL(string: "https://ecornell.cornell.edu/courses/")
        },
        source("michigan", "Michigan Online", institution: "University of Michigan", base: "https://online.umich.edu", hosts: ["online.umich.edu"], hints: ["/courses/", "/collections/"]) {
            URL(string: "https://online.umich.edu/courses/?q=\(encoded($0))")
        },
        source("gatech", "Georgia Tech Professional Education", institution: "Georgia Institute of Technology", base: "https://pe.gatech.edu", hosts: ["pe.gatech.edu"], hints: ["/courses/", "/course/"]) {
            URL(string: "https://pe.gatech.edu/courses?search=\(encoded($0))&location=online")
        },
        source("columbia", "Columbia Online", institution: "Columbia University", base: "https://online.columbia.edu", hosts: ["online.columbia.edu"], hints: ["/courses/", "/course/"]) { _ in
            URL(string: "https://online.columbia.edu/online-courses/")
        },
        source("penn", "Penn Online Learning", institution: "University of Pennsylvania", base: "https://onlinelearning.upenn.edu", hosts: ["onlinelearning.upenn.edu"], hints: ["/courses/", "/course/"]) { _ in
            URL(string: "https://onlinelearning.upenn.edu/courses/")
        },
        source("duke", "Duke Online", institution: "Duke University", base: "https://online.duke.edu", hosts: ["online.duke.edu"], hints: ["/courses/", "/course/"]) { _ in
            URL(string: "https://online.duke.edu/courses/")
        },
        source("utaustin", "UT Austin Online", institution: "The University of Texas at Austin", base: "https://online.utexas.edu", hosts: ["online.utexas.edu"], hints: ["/courses/", "/course/"]) { _ in
            URL(string: "https://online.utexas.edu/courses")
        },
        source("udacity", "Udacity", base: "https://www.udacity.com", hosts: ["udacity.com"], hints: ["/course/"]) {
            URL(string: "https://www.udacity.com/catalog?searchValue=\(encoded($0))")
        },
        source("udemy", "Udemy", base: "https://www.udemy.com", hosts: ["udemy.com"], hints: ["/course/"]) {
            URL(string: "https://www.udemy.com/courses/search/?q=\(encoded($0))")
        },
        source("codecademy", "Codecademy", base: "https://www.codecademy.com", hosts: ["codecademy.com"], hints: ["/learn/", "/courses/"]) {
            URL(string: "https://www.codecademy.com/search?query=\(encoded($0))")
        },
        source("datacamp", "DataCamp", base: "https://www.datacamp.com", hosts: ["datacamp.com"], hints: ["/courses/", "/tracks/"]) {
            URL(string: "https://www.datacamp.com/search?q=\(encoded($0))")
        },
        source("saylor", "Saylor Academy", institution: "Saylor Academy", base: "https://learn.saylor.org", hosts: ["learn.saylor.org"], hints: ["/course/"]) { _ in
            URL(string: "https://learn.saylor.org/course/index.php")
        },
        source("aws", "AWS Skill Builder", institution: "Amazon Web Services", base: "https://skillbuilder.aws", hosts: ["skillbuilder.aws"], hints: ["/learn/", "/course/"]) {
            URL(string: "https://skillbuilder.aws/search?searchText=\(encoded($0))")
        },
        source("microsoftlearn", "Microsoft Learn", institution: "Microsoft", base: "https://learn.microsoft.com", hosts: ["learn.microsoft.com"], hints: ["/training/", "/learn/"]) {
            URL(string: "https://learn.microsoft.com/en-us/search/?terms=\(encoded($0))")
        },
        source("googlecloudskills", "Google Cloud Skills Boost", institution: "Google Cloud", base: "https://www.cloudskillsboost.google", hosts: ["cloudskillsboost.google"], hints: ["/course_templates/", "/paths/"]) {
            URL(string: "https://www.cloudskillsboost.google/catalog?keywords=\(encoded($0))")
        },
        source("ibmskillsbuild", "IBM SkillsBuild", institution: "IBM", base: "https://skillsbuild.org", hosts: ["skillsbuild.org"], hints: ["/college-students/course-catalog/", "/students/course-catalog/"]) { _ in
            URL(string: "https://skillsbuild.org/students/course-catalog")
        },
        source("nvidia", "NVIDIA Deep Learning Institute", institution: "NVIDIA", base: "https://www.nvidia.com", hosts: ["nvidia.com"], hints: ["/training/", "/courses/"]) { _ in
            URL(string: "https://www.nvidia.com/en-us/training/")
        }
    ]
}

// MARK: - Persistence

@MainActor
final class CourseFinderStore: ObservableObject {
    @Published private(set) var saved: [SavedCourse] = []
    @Published private(set) var recentSearches: [String] = []
    @Published private(set) var hasLoaded = false
    private let fileName = "novi-course-finder.json"
    private var pendingSave: Task<Void, Never>?

    init() {
        Task { await loadAsync() }
    }

    func isSaved(_ course: CourseRecord) -> Bool { saved.contains { $0.course.id == course.id } }
    func savedCourse(_ id: String) -> SavedCourse? { saved.first { $0.course.id == id } }

    /// Save is deliberately idempotent: pressing Save again refreshes the saved
    /// course instead of silently removing it. Removal lives only in Saved Courses.
    func save(_ course: CourseRecord) {
        if let index = saved.firstIndex(where: { $0.course.id == course.id }) {
            let existing = saved[index]
            saved[index].course = course
            saved[index].note = existing.note
            saved[index].status = existing.status
            saved[index].savedAt = .now
            if index != 0 {
                let refreshed = saved.remove(at: index)
                saved.insert(refreshed, at: 0)
            }
        } else {
            saved.insert(SavedCourse(course: course), at: 0)
        }
        scheduleSave()
    }

    func removeSaved(id: String) {
        guard saved.contains(where: { $0.id == id }) else { return }
        saved.removeAll { $0.id == id }
        scheduleSave()
    }

    func updateSaved(id: String, note: String, status: CourseProgressStatus) {
        guard let index = saved.firstIndex(where: { $0.course.id == id }) else { return }
        saved[index].note = note
        saved[index].status = status
        scheduleSave()
    }

    func recordSearch(_ query: String) {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        recentSearches.insert(clean, at: 0)
        recentSearches = Array(recentSearches.prefix(8))
        scheduleSave()
    }

    private var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(fileName)
    }

    private func loadAsync() async {
        let fileURL = url
        let snapshot = await Task.detached(priority: .userInitiated) { () -> CourseFinderSnapshot? in
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            return try? JSONDecoder().decode(CourseFinderSnapshot.self, from: data)
        }.value
        if let snapshot {
            saved = snapshot.saved
            recentSearches = snapshot.recentSearches
        }
        hasLoaded = true
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let snapshot = CourseFinderSnapshot(saved: saved, recentSearches: recentSearches)
        let fileURL = url
        pendingSave = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(snapshot) else { return }
                try? data.write(to: fileURL, options: .atomic)
            }.value
        }
    }
}


private struct CourseFinderLoadingView: View {
    let status: String
    @State private var floating = false

    private var focusedMascot: UIImage? {
        let names = [
            "noviCourseFinderFocusedLarge",
            "noviCourseFinderFocused"
        ]

        for name in names {
            if let image = UIImage(named: name) {
                return image
            }
            if let url = Bundle.main.url(forResource: name, withExtension: "png"),
               let image = UIImage(contentsOfFile: url.path) {
                return image
            }
        }

        return nil
    }

    var body: some View {
        VStack(spacing: 9) {
            Group {
                if let focusedMascot {
                    Image(uiImage: focusedMascot)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                } else {
                    Image(systemName: "pencil.and.scribble")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.secondary)
                        .padding(60)
                }
            }
            .frame(maxWidth: 700)
            .frame(height: 340)
            .offset(y: floating ? -5 : 4)
            .scaleEffect(floating ? 1.018 : 0.988)
            .shadow(color: .black.opacity(0.045), radius: 8, y: 4)

            Text(status.isEmpty ? "Searching course catalogues…" : status)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)

            Text("This may take a moment.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            ProgressView()
                .controlSize(.small)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .onAppear {
            floating = true
        }
        .animation(
            .easeInOut(duration: 1.15).repeatForever(autoreverses: true),
            value: floating
        )
    }
}

// MARK: - Scoring

struct NoviCourseScore: Sendable {
    var total: Int
    var reasons: [(String, Int, String)]
}

func noviScore(for course: CourseRecord, query: String, filters: CourseFinderFilters) -> NoviCourseScore {
    var rows: [(String, Int, String)] = []
    func add(_ name: String, _ points: Int, _ explanation: String) { rows.append((name, points, explanation)) }

    let academicProviderIDs: Set<String> = [
        "harvard", "stanford", "mitocw", "yale", "johnshopkins", "rice", "colorado", "imperial", "cambridge",
        "oxford", "berkeley", "ecornell", "michigan", "gatech", "columbia", "penn", "duke", "utaustin", "openlearn"
    ]
    let topDestinationProviderIDs: Set<String> = [
        "harvard", "stanford", "mitocw", "yale", "johnshopkins", "imperial", "cambridge",
        "oxford", "berkeley", "columbia", "penn", "duke"
    ]

    let topDestination = topDestinationProviderIDs.contains(course.providerID)

    add(
        "Academic credibility",
        course.institution.verified ? 17 : 8,
        course.institution.verified ? "Institution is verified in the live provider data." : "Institution could not be fully verified."
    )
    add(
        "Provider quality",
        topDestination ? 16 : (academicProviderIDs.contains(course.providerID) ? 14 : 13),
        topDestination ? "Highly regarded academic destination." : "Verified course provider or academic institution."
    )

    let curriculumMatch = CourseHTML.relevanceScore(
        title: course.title, context: course.overview ?? "", query: query
    )
    let subjectPoints = curriculumMatch >= 100 ? 24 : (curriculumMatch >= 60 ? 21 : (curriculumMatch >= 35 ? 14 : 6))
    add(
        "Subject match",
        subjectPoints,
        curriculumMatch >= 60
            ? "The title and course overview support your learning goal, including related academic terminology."
            : "The available title and overview give limited evidence of a direct topic match."
    )

    if let subject = filters.subject {
        add(
            "Selected subject",
            course.subject.text == subject.rawValue ? 10 : 2,
            course.subject.text == subject.rawValue ? "Matches the selected subject." : "The provider page does not confirm the selected subject."
        )
    } else {
        add("Selected subject", 7, "No subject restriction selected.")
    }

    add(
        "Level fit",
        filters.level == .any ? 7 : (course.level.verified && course.level.text == filters.level.rawValue ? 7 : 3),
        course.level.verified ? "Level data is available." : "The provider page does not state a clear level."
    )

    let pricePoints: Int
    if let price = course.numericPriceUSD, let ceiling = filters.price.ceiling {
        pricePoints = price <= ceiling ? 7 : 0
    } else if course.numericPriceUSD != nil || filters.price.ceiling == nil {
        pricePoints = 7
    } else {
        pricePoints = 4
    }
    add(
        "Price fit",
        pricePoints,
        course.price.verified ? "Price/access cost is verified." : "Current price is not fully verified."
    )

    add(
        "Certificate",
        course.certificateVerified ? 6 : (filters.certificate == .notRequired ? 4 : 1),
        course.certificateVerified ? "Certificate status is verified." : "Certificate status is not fully verified."
    )
    add(
        "Prerequisites",
        course.prerequisites.verified ? 5 : 3,
        course.prerequisites.verified ? "Prerequisites are clearly stated." : "Prerequisites are not fully stated."
    )
    add("Recency", 4, "Live provider data was checked \(course.lastCheckedText).")
    add(
        "Learner feedback",
        course.ratingVerified ? 3 : 0,
        course.ratingVerified ? "Verified learner feedback is available." : "No verified rating data is used."
    )
    if topDestination && subjectPoints >= 20 {
        add("Destination fit", 4, "Excellent query match from a highly regarded academic destination.")
    }

    let rawTotal = rows.reduce(0) { $0 + $1.1 }
    let total = min(97, rawTotal)
    return NoviCourseScore(total: total, reasons: rows)
}

// MARK: - Main view

struct CourseFinderView: View {
    private static let cachedProviders: [any CourseProvider] = CourseProviders.all
    @EnvironmentObject private var noviStore: NoviStore
    @StateObject private var store = CourseFinderStore()
    @State private var query = ""
    @State private var filters = CourseFinderFilters()
    @State private var results: [CourseRecord] = []
    @State private var searchTask: Task<Void, Never>?
    @State private var isLoading = false
    @State private var isRefining = false
    @State private var errorMessage: String?
    @State private var coverageText: String?
    @State private var searchStage = "Preparing course search…"
    @State private var hasSearched = false
    @State private var showFilters = false
    @State private var showSaved = false
    @State private var showCompare = false
    @State private var compareIDs: [String] = []
    @State private var adviceByCourseID: [String: String] = [:]
    @State private var scoreByCourseID: [String: NoviCourseScore] = [:]
    @State private var safariItem: SafariURL?
    @State private var scoreCourse: CourseRecord?
    @State private var restoringSession = false
    private var providers: [any CourseProvider] { Self.cachedProviders }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    searchPanel
                    if !store.recentSearches.isEmpty { recentPanel }
                    stateContent
                }
                .padding(24)
                .frame(maxWidth: 1050, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("Course Finder")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if hasSearched || !query.isEmpty || !results.isEmpty {
                        Button(role: .destructive) { clearSession() } label: {
                            Label("Clear", systemImage: "xmark.circle")
                        }
                    }
                    Button { showSaved = true } label: { Label("Saved", systemImage: "bookmark") }
                    Button { showFilters = true } label: { Label("Filters", systemImage: "slider.horizontal.3") }
                    if compareIDs.count >= 2 {
                        Button { showCompare = true } label: { Label("Compare", systemImage: "rectangle.split.3x1") }
                    }
                }
            }
            .sheet(isPresented: $showFilters) { CourseFilterSheet(filters: $filters, providers: providers.map { ($0.id, $0.displayName) }) }
            .sheet(isPresented: $showSaved) { SavedCoursesView(store: store) }
            .sheet(isPresented: $showCompare) { CourseCompareView(courses: results.filter { compareIDs.contains($0.id) }, query: query, filters: filters) }
            .sheet(item: $safariItem) { item in SafariContainer(url: item.url) }
            .sheet(item: $scoreCourse) { course in
                ScoreDetailView(
                    score: noviScore(
                        for: course,
                        query: query,
                        filters: filters
                    )
                )
            }
            .onAppear { restoreSessionAsync() }
            .onDisappear {
                persistSessionAsync()
                searchTask?.cancel()
            }
        }
    }

    private func persistSessionAsync() {
        let snapshot = CourseFinderSessionSnapshot(
            query: query,
            filters: filters,
            results: results,
            errorMessage: errorMessage,
            coverageText: coverageText,
            hasSearched: hasSearched,
            compareIDs: compareIDs,
            adviceByCourseID: adviceByCourseID
        )
        Task(priority: .utility) {
            await CourseFinderSessionCache.save(snapshot)
        }
    }

    private func restoreSessionAsync() {
        guard !restoringSession, query.isEmpty, results.isEmpty, !hasSearched else { return }
        restoringSession = true
        Task { @MainActor in
            let snapshot = await CourseFinderSessionCache.load()
            defer { restoringSession = false }
            guard query.isEmpty, results.isEmpty, !hasSearched, let snapshot else { return }

            // Score the restored rows away from SwiftUI's render pass. This is important:
            // opening Saved or changing a bookmark must never re-score hundreds of results.
            let restoredScores = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: snapshot.results.map { course in
                    (course.id, noviScore(for: course, query: snapshot.query, filters: snapshot.filters))
                })
            }.value

            query = snapshot.query
            filters = snapshot.filters
            results = snapshot.results
            scoreByCourseID = restoredScores
            errorMessage = snapshot.errorMessage
            coverageText = snapshot.coverageText
            hasSearched = snapshot.hasSearched
            compareIDs = snapshot.compareIDs.filter { id in snapshot.results.contains(where: { $0.id == id }) }
            adviceByCourseID = snapshot.adviceByCourseID
            isLoading = false
            searchStage = ""
        }
    }

    private func clearSession() {
        searchTask?.cancel()
        searchTask = nil
        query = ""
        filters = CourseFinderFilters()
        results = []
        isLoading = false
        isRefining = false
        errorMessage = nil
        coverageText = nil
        searchStage = "Preparing course search…"
        hasSearched = false
        compareIDs = []
        adviceByCourseID = [:]
        scoreByCourseID = [:]
        Task(priority: .utility) { await CourseFinderSessionCache.clear() }
    }

    private var header: some View {
        VStack(spacing: 9) {
            Text("Find your next course")
                .font(.system(size: 42, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                .multilineTextAlignment(.center)
            Label("Uses Novi AI to find and recommend the best courses for you.", systemImage: "sparkles")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
        .padding(.bottom, 12)
    }

    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    TextField("What do you want to learn?", text: $query)
                        .font(.title3)
                        .submitLabel(.search)
                        .onSubmit(search)
                        .accessibilityLabel("What do you want to learn?")
                }
                .padding(.horizontal, 18)
                .frame(minHeight: 58)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 1))

                Button(action: search) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2.weight(.semibold))
                        .frame(width: 58, height: 58)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
                .accessibilityLabel("Search courses")
            }

            Divider().padding(.vertical, 2)

            HStack {
                Text("Quick filters")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("More filters") { showFilters = true }
                    .font(.subheadline.weight(.semibold))
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 10)], alignment: .leading, spacing: 10) {
                Menu {
                    Button("Any subject") { filters.subject = nil }
                    Divider()
                    ForEach(CourseSubject.allCases) { subject in
                        Button(subject.rawValue) { filters.subject = subject }
                    }
                } label: {
                    Label(filters.subject?.rawValue ?? "Subject", systemImage: "graduationcap")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)

                Menu {
                    ForEach(CourseLevel.allCases) { level in
                        Button(level.rawValue) { filters.level = level }
                    }
                } label: {
                    Label(filters.level == .any ? "Level" : filters.level.rawValue, systemImage: "chart.bar")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)

                Menu {
                    ForEach(CoursePriceFilter.allCases) { price in
                        Button(price.rawValue) { filters.price = price }
                    }
                } label: {
                    Label(filters.price == .any ? "Price" : filters.price.rawValue, systemImage: "tag")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)

                Menu {
                    Button("Any time") { filters.time = nil }
                    Divider()
                    ForEach(CourseTimeFilter.allCases) { time in
                        Button(time.rawValue) { filters.time = time }
                    }
                } label: {
                    Label(filters.time?.rawValue ?? "Time", systemImage: "clock")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)

                Menu {
                    ForEach(CourseCertificateFilter.allCases) { certificate in
                        Button(certificate.rawValue) { filters.certificate = certificate }
                    }
                } label: {
                    Label(filters.certificate == .notRequired ? "Certificate" : filters.certificate.rawValue, systemImage: "doc.badge.checkmark")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)

            }
        }
        .frame(maxWidth: .infinity)
    }

    private var recentPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recently viewed searches").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack { ForEach(store.recentSearches, id: \.self) { item in Button(item) { query = item; search() }.buttonStyle(.bordered) } }
            }
        }
    }

    @ViewBuilder private var stateContent: some View {
        if isLoading {
            CourseFinderLoadingView(status: searchStage)
                .padding(.vertical, 18)
        } else if let errorMessage {
            ContentUnavailableView("Current course information could not be loaded", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
        } else if hasSearched && results.isEmpty {
            ContentUnavailableView("No courses found", systemImage: "magnifyingglass", description: Text("Novi finished checking every enabled course source, but none returned a matching course."))
        } else if !results.isEmpty {
            LazyVStack(alignment: .leading, spacing: 16) {
                if isLoading || isRefining {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(searchStage).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let coverageText {
                    Label(coverageText, systemImage: "checkmark.circle")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                ForEach(results) { course in
                    CourseCard(
                        course: course,
                        query: query,
                        filters: filters,
                        score: scoreByCourseID[course.id] ?? NoviCourseScore(total: 0, reasons: []),
                        saved: store.isSaved(course),
                        compared: compareIDs.contains(course.id),
                        personalizedAdvice: adviceByCourseID[course.id],
                        onScore: { scoreCourse = course },
                        onSave: { store.save(course) },
                        onCompare: { toggleCompare(course) },
                        onOpen: { safariItem = SafariURL(url: course.canonicalURL) }
                    )
                }
            }
        }
    }

    @MainActor
    private func makeResearchPlan(for query: String) -> CourseResearchPlan {
        // Start catalogue requests immediately using academic aliases and intent cleanup.
        // Personalised AI advice follows live results instead of blocking discovery.
        let variants = CourseHTML.searchVariants(for: query)
        return CourseResearchPlan(
            primary: Array(variants.prefix(6)),
            secondary: Array(variants.dropFirst(6).prefix(6))
        )
    }

    @MainActor
    private func academicAdvisorRanking(
        courses: [CourseRecord],
        query: String,
        filtersSnapshot: CourseFinderFilters
    ) -> (courses: [CourseRecord], advice: [String: String]) {
        // Course Finder is a web-search feature. Its published-source results are
        // ranked locally so discovery never starts a paid language-model request.
        let ranked = courses.sorted { left, right in
            let leftScore = noviScore(for: left, query: query, filters: filtersSnapshot).total
            let rightScore = noviScore(for: right, query: query, filters: filtersSnapshot).total
            return leftScore == rightScore ? left.title < right.title : leftScore > rightScore
        }
        return (ranked, [:])
    }

    @MainActor
    private func publishMatches(_ batches: [ProviderSearchBatch], query: String, filters: CourseFinderFilters) {
        var seenURLs = Set<String>()
        let unique = batches.flatMap(\.courses).filter {
            seenURLs.insert($0.canonicalURL.absoluteString.lowercased()).inserted
        }
        let filtered = unique.filter { course in
            guard CourseHTML.confirmedTopicMatch(title: course.title, overview: course.overview ?? "", query: query) else { return false }
            if let subject = filters.subject, course.subject.verified, course.subject.text != subject.rawValue { return false }
            if filters.level != .any, course.level.verified, course.level.text != filters.level.rawValue { return false }
            if let ceiling = filters.price.ceiling, let price = course.numericPriceUSD, price > ceiling { return false }
            if filters.certificate == .required && course.certificateVerified && course.certificate == .unavailable { return false }
            if filters.format != .any, course.format.verified, !course.format.text.localizedCaseInsensitiveContains(filters.format.rawValue) { return false }
            return true
        }
        let scored = filtered.map { ($0, noviScore(for: $0, query: query, filters: filters)) }
            .sorted { lhs, rhs in
                let leftTopic = CourseHTML.relevanceScore(title: lhs.0.title, context: lhs.0.overview ?? "", query: query)
                let rightTopic = CourseHTML.relevanceScore(title: rhs.0.title, context: rhs.0.overview ?? "", query: query)
                if leftTopic != rightTopic { return leftTopic > rightTopic }
                if lhs.1.total == rhs.1.total {
                    return lhs.0.title.localizedCaseInsensitiveCompare(rhs.0.title) == .orderedAscending
                }
                return lhs.1.total > rhs.1.total
            }
        // Keep the first screen useful across providers, rather than dominated by one catalogue.
        var lead: [CourseRecord] = []
        var overflow: [CourseRecord] = []
        var counts: [String: Int] = [:]
        for (course, _) in scored {
            if lead.count < 24 && (counts[course.providerID] ?? 0) < 5 {
                lead.append(course)
                counts[course.providerID, default: 0] += 1
            } else {
                overflow.append(course)
            }
        }
        results = lead + overflow
        scoreByCourseID = Dictionary(uniqueKeysWithValues: scored.map { ($0.0.id, $0.1) })
    }

    private func search() {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        searchTask?.cancel()
        isLoading = true
        isRefining = false
        results = []
        scoreByCourseID = [:]
        errorMessage = nil
        coverageText = nil
        adviceByCourseID = [:]
        searchStage = "Understanding your goal…"
        hasSearched = true
        store.recordSearch(clean)
        let filtersSnapshot = filters
        let selected = providers.filter { filtersSnapshot.includedProviders.contains($0.id) }
        let plan = makeResearchPlan(for: clean)

        searchTask = Task {
            let researchStartedAt = Date()
            let researchDeadline = researchStartedAt.addingTimeInterval(60)
            guard !selected.isEmpty else {
                isLoading = false
                errorMessage = "No course providers are currently included in Filters."
                return
            }

            // Rolling concurrency starts the next source as soon as any source finishes.
            // A slow provider cannot hold up an entire batch of otherwise finished sources.
            func searchProviders(
                _ sources: [any CourseProvider], variants: [String], depth: CourseSearchDepth,
                seconds: Double, previous: [ProviderSearchBatch]
            ) async -> [ProviderSearchBatch] {
                await withTaskGroup(of: CourseSearchEvent.self, returning: [ProviderSearchBatch].self) { group in
                    var nextIndex = 0
                    var collected: [ProviderSearchBatch] = []
                    let parallelism = depth == .fast ? 6 : 3
                    func enqueue(_ provider: any CourseProvider, into group: inout TaskGroup<CourseSearchEvent>) {
                        group.addTask(priority: .utility) {
                            do {
                                let courses = try await CourseSearchBudget.run(seconds: depth == .fast ? 12 : 10) {
                                    try await provider.search(query: clean, variants: variants, depth: depth)
                                }
                                return .provider(ProviderSearchBatch(providerID: provider.id, providerName: provider.displayName, courses: courses, error: nil))
                            } catch {
                                return .provider(ProviderSearchBatch(providerID: provider.id, providerName: provider.displayName, courses: [], error: error.localizedDescription))
                            }
                        }
                    }
                    for _ in 0..<min(parallelism, sources.count) {
                        enqueue(sources[nextIndex], into: &group)
                        nextIndex += 1
                    }
                    group.addTask {
                        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                        return .deadline
                    }
                    for await event in group {
                        if Task.isCancelled { group.cancelAll(); break }
                        switch event {
                        case .deadline:
                            group.cancelAll()
                            return collected
                        case .provider(let batch):
                            collected.append(batch)
                            let availableBatches = previous + collected
                            let completedCount = collected.count
                            await MainActor.run {
                                publishMatches(availableBatches, query: clean, filters: filtersSnapshot)
                                searchStage = depth == .fast
                                    ? "Checking course sources: \(completedCount) / \(sources.count)…"
                                    : "Checking additional matches: \(completedCount) / \(sources.count)…"
                            }
                            if nextIndex < sources.count {
                                enqueue(sources[nextIndex], into: &group)
                                nextIndex += 1
                            } else if collected.count == sources.count {
                                group.cancelAll()
                                return collected
                            }
                        }
                    }
                    return collected
                }
            }

            searchStage = "Searching course catalogues…"
            let firstPass = await searchProviders(selected, variants: Array(plan.primary.prefix(3)), depth: .fast, seconds: 25, previous: [])
            guard !Task.isCancelled else { return }
            var allBatches = firstPass

            // Broaden evidence using responsive catalogues while reserving time for detail checks.
            // Avoid retrying blocked sources.
            if Date() < researchDeadline.addingTimeInterval(-25) {
                let successful = Set(firstPass.filter { $0.error == nil }.map(\.providerID))
                let withMatches = Set(firstPass.filter { !$0.courses.isEmpty }.map(\.providerID))
                let publicCatalogues: Set<String> = ["mitocw", "openlearn", "harvard", "stanford", "yale", "saylor"]
                func priority(_ provider: any CourseProvider) -> Int {
                    (withMatches.contains(provider.id) ? 100 : 0) + (publicCatalogues.contains(provider.id) ? 10 : 0)
                }
                let deepSources = selected.filter { successful.contains($0.id) }
                    .sorted {
                        let left = priority($0), right = priority($1)
                        return left == right ? $0.displayName < $1.displayName : left > right
                    }
                if !deepSources.isEmpty {
                    let variants = plan.secondary.isEmpty ? plan.primary : plan.secondary
                    let deepPass = await searchProviders(Array(deepSources.prefix(3)), variants: Array(variants.prefix(3)), depth: .deep, seconds: 10, previous: firstPass)
                    allBatches.append(contentsOf: deepPass)
                }
            }
            guard !Task.isCancelled else { return }
            publishMatches(allBatches, query: clean, filters: filtersSnapshot)
            let checkedCount = Set(firstPass.map(\.providerID)).count
            let respondedCount = Set(allBatches.filter { $0.error == nil }.map(\.providerID)).count
            searchStage = "Checking course details and requirements…"
            let shortlist = Array(results.prefix(16))
            let detailBudget = max(1, min(12, researchDeadline.timeIntervalSinceNow - 10))
            let researched: [CourseRecord] = shortlist.isEmpty ? [] : await withTaskGroup(of: CourseDetailEvent.self, returning: [CourseRecord].self) { group in
                var next = 0
                var completed = 0
                var output: [CourseRecord] = []
                for _ in 0..<min(6, shortlist.count) {
                    let course = shortlist[next]; next += 1
                    group.addTask { .course(await CourseHTML.researchDetails(for: course, query: clean)) }
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(detailBudget * 1_000_000_000))
                    return .deadline
                }
                for await event in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    switch event {
                    case .deadline:
                        group.cancelAll()
                        return output
                    case .course(let course):
                        completed += 1
                        if let course { output.append(course) }
                        if next < shortlist.count {
                            let candidate = shortlist[next]; next += 1
                            group.addTask { .course(await CourseHTML.researchDetails(for: candidate, query: clean)) }
                        } else if completed == shortlist.count {
                            group.cancelAll()
                            return output
                        }
                    }
                }
                return output
            }
            guard !Task.isCancelled else { return }
            if !researched.isEmpty {
                publishMatches([ProviderSearchBatch(providerID: "research", providerName: "Novi", courses: researched, error: nil)], query: clean, filters: filtersSnapshot)
            } else {
                results = shortlist.filter { CourseHTML.confirmedTopicMatch(title: $0.title, overview: $0.overview ?? "", query: clean) }
            }
            // Topic fit stays primary; fuller published details break ties between similar matches.
            results.sort { left, right in
                let leftScore = CourseHTML.relevanceScore(title: left.title, context: left.overview ?? "", query: clean) * 100 + (scoreByCourseID[left.id]?.total ?? 0) + min(6, left.verifiedFields.count / 2)
                let rightScore = CourseHTML.relevanceScore(title: right.title, context: right.overview ?? "", query: clean) * 100 + (scoreByCourseID[right.id]?.total ?? 0) + min(6, right.verifiedFields.count / 2)
                return leftScore == rightScore ? left.title < right.title : leftScore > rightScore
            }
            searchStage = "Comparing the best matches for you…"
            let advised = academicAdvisorRanking(courses: results, query: clean, filtersSnapshot: filtersSnapshot)
            guard !Task.isCancelled else { return }
            results = advised.courses.filter {
                CourseHTML.confirmedTopicMatch(title: $0.title, overview: $0.overview ?? "", query: clean)
            }
            adviceByCourseID = advised.advice
            searchStage = "Preparing your recommendations…"
            let remaining = 30 - Date().timeIntervalSince(researchStartedAt)
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            coverageText = "\(checkedCount) of \(selected.count) sources completed · \(respondedCount) responded · \(results.count) researched matches"
            isLoading = false
            isRefining = false
            searchStage = ""
            if results.isEmpty {
                errorMessage = "No sufficiently relevant courses could be confirmed. Try a broader search or fewer filters. Some course sources may be temporarily unavailable."
            }
            compareIDs.removeAll { id in !results.contains { $0.id == id } }

        }
    }

    private func applyFilters(_ courses: [CourseRecord]) -> [CourseRecord] {
        courses.filter { course in
            if let subject = filters.subject, course.subject.verified, course.subject.text != subject.rawValue { return false }
            if filters.level != .any, course.level.verified, course.level.text != filters.level.rawValue { return false }
            if let ceiling = filters.price.ceiling, let price = course.numericPriceUSD, price > ceiling { return false }
            if filters.certificate == .required && course.certificateVerified && course.certificate == .unavailable { return false }
            if filters.format != .any, course.format.verified, !course.format.text.localizedCaseInsensitiveContains(filters.format.rawValue.replacingOccurrences(of: "Any format", with: "")) { return false }
            return true
        }
    }

    private func toggleCompare(_ course: CourseRecord) {
        if let index = compareIDs.firstIndex(of: course.id) { compareIDs.remove(at: index) }
        else if compareIDs.count < 3 { compareIDs.append(course.id) }
    }
}

// MARK: - Supporting UI

struct CourseCard: View {
    let course: CourseRecord, query: String, filters: CourseFinderFilters
    let score: NoviCourseScore
    let saved: Bool, compared: Bool
    let personalizedAdvice: String?
    let onScore: () -> Void
    let onSave: () -> Void, onCompare: () -> Void, onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(course.title).font(.title3.bold())
                    Text(course.institution.verified ? "\(course.provider) · \(course.institution.text)" : course.provider).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onScore) {
                    VStack(spacing: 1) { Text("\(score.total)").font(.title2.bold()); Text("Novi Score").font(.caption2) }
                        .frame(minWidth: 72, minHeight: 58).background(Color.accentColor.opacity(0.10)).clipShape(RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain).accessibilityLabel("Novi Score \(score.total) out of 100. Tap for details.")
            }
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 9) {
                ForEach(0..<((publishedFacts.count + 1) / 2), id: \.self) { row in
                    GridRow {
                        CourseFact(publishedFacts[row * 2].0, publishedFacts[row * 2].1)
                        if row * 2 + 1 < publishedFacts.count {
                            CourseFact(publishedFacts[row * 2 + 1].0, publishedFacts[row * 2 + 1].1)
                        } else { Color.clear.frame(height: 1) }
                    }
                }
            }
            if hasUnpublishedDetails {
                Text("Some course details are not published by this source.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Why Novi recommends this").font(.headline)
            Text(recommendationText)
                .foregroundStyle(.secondary)
            HStack {
                Button { onSave() } label: {
                    Label(saved ? "Save Again" : "Save", systemImage: saved ? "bookmark.fill" : "bookmark")
                }
                .buttonStyle(.bordered)
                .accessibilityHint(saved ? "Refresh the saved course with the latest course information" : "Save this course")
                Spacer()
                Button("Open Course", action: onOpen).buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var recommendationText: String {
        let clean = personalizedAdvice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !clean.localizedCaseInsensitiveContains("check provider") else { return whyText }
        return CourseHTML.safeHumanText(clean, maximumLength: 520) ?? whyText
    }

    private var publishedFacts: [(String, String)] {
        var facts: [(String, String)] = []
        for (label, value) in [("Subject", course.subject), ("Level", course.level), ("Duration", course.duration), ("Price", course.price), ("Format", course.format), ("Prerequisites", course.prerequisites), ("Language", course.language)] where value.verified {
            if let text = CourseHTML.safeHumanText(value.text), text != "Check provider" { facts.append((label, text)) }
        }
        if course.certificateVerified { facts.append(("Certificate", course.certificate.rawValue)) }
        if course.ratingVerified, let rating = course.rating {
            facts.append(("Rating", String(format: "%.1f (%d ratings)", rating, course.ratingCount ?? 0)))
        }
        facts.append(("Last checked", course.lastCheckedText))
        return facts
    }

    private var hasUnpublishedDetails: Bool {
        [course.level, course.duration, course.price, course.format, course.prerequisites, course.language].contains { !$0.verified }
            || !course.certificateVerified
    }

    private var whyText: String {
        let overview = CourseHTML.safeHumanText(course.overview ?? "", maximumLength: 260)
        var text = overview.map { "\(course.title): \($0)" }
            ?? "\(course.title) matches the subject and academic terminology in your search for “\(query)”."
        var details: [String] = []
        if course.level.verified { details.append(course.level.text + " level") }
        if course.format.verified { details.append(course.format.text) }
        if course.duration.verified { details.append(course.duration.text) }
        if !details.isEmpty { text += " Course profile: " + details.joined(separator: " · ") + "." }
        if course.prerequisites.verified { text += " Prerequisites: " + course.prerequisites.text + "." }
        return text
    }

}

struct CourseFact: View {
    let label: String, value: String
    init(_ label: String, _ value: String) { self.label = label; self.value = value }
    var body: some View {
        let displayed = value == "Check provider" ? "Not published" : (CourseHTML.safeHumanText(value) ?? "Not published")
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(displayed).font(.subheadline.weight(.medium))
        }
    }
}

struct ScoreDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let score: NoviCourseScore
    var body: some View {
        NavigationStack {
            List {
                Section { LabeledContent("Novi Score", value: "\(score.total)/100") }
                Section("How it was awarded") { ForEach(Array(score.reasons.enumerated()), id: \.offset) { _, row in VStack(alignment: .leading, spacing: 5) { HStack { Text(row.0).bold(); Spacer(); Text("+\(row.1)") }; Text(row.2).font(.footnote).foregroundStyle(.secondary) } } }
                Section { Text("Popularity alone never makes a course top tier. Missing provider details receive reduced or zero credit.").font(.footnote) }
            }.navigationTitle("Novi Score").toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct CourseFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filters: CourseFinderFilters
    let providers: [(String, String)]
    var body: some View {
        NavigationStack {
            Form {
                Section("Subject or category") { Picker("Subject", selection: $filters.subject) { Text("Any subject").tag(CourseSubject?.none); ForEach(CourseSubject.allCases) { Text($0.rawValue).tag(Optional($0)) } } }
                Section("Level") { Picker("Level", selection: $filters.level) { ForEach(CourseLevel.allCases) { Text($0.rawValue).tag($0) } } }
                Section("Price") { Picker("Price", selection: $filters.price) { ForEach(CoursePriceFilter.allCases) { Text($0.rawValue).tag($0) } } }
                Section("Time") { Picker("Time", selection: $filters.time) { Text("Any time").tag(CourseTimeFilter?.none); ForEach(CourseTimeFilter.allCases) { Text($0.rawValue).tag(Optional($0)) } } }
                Section("Certificate") { Picker("Certificate", selection: $filters.certificate) { ForEach(CourseCertificateFilter.allCases) { Text($0.rawValue).tag($0) } } }
                Section("Format") { Picker("Format", selection: $filters.format) { ForEach(CourseFormatFilter.allCases) { Text($0.rawValue).tag($0) } } }
                Section("Providers") {
                    HStack {
                        Text("\(filters.includedProviders.count) of \(providers.count) sources enabled").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Search all") { filters.includedProviders = Set(providers.map(\.0)) }
                    }
                    ForEach(providers.indices, id: \.self) { index in
                        let provider = providers[index]
                        Toggle(provider.1, isOn: Binding(get: { filters.includedProviders.contains(provider.0) }, set: { enabled in if enabled { filters.includedProviders.insert(provider.0) } else { filters.includedProviders.remove(provider.0) } }))
                    }
                    Text("Providers are neither promoted nor penalized because they have more courses.").font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("Filters").toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct SavedCoursesView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: CourseFinderStore

    var body: some View {
        NavigationStack {
            List {
                if !store.hasLoaded {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading saved courses…").foregroundStyle(.secondary)
                    }
                } else if store.saved.isEmpty {
                    ContentUnavailableView(
                        "No saved courses",
                        systemImage: "bookmark",
                        description: Text("Courses you save will stay here between app launches.")
                    )
                } else {
                    ForEach(store.saved) { saved in
                        NavigationLink {
                            SavedCourseEditor(store: store, savedID: saved.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(saved.course.title).font(.headline)
                                Text("\(saved.course.provider) · \(saved.status.rawValue)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Saved Courses")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

struct SavedCourseEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ObservedObject var store: CourseFinderStore
    let savedID: String
    @State private var note = ""
    @State private var status: CourseProgressStatus = .interested
    @State private var savedNote = ""
    @State private var savedStatus: CourseProgressStatus = .interested
    @State private var didLoadDraft = false
    @State private var saveConfirmation = ""

    private var saved: SavedCourse? { store.savedCourse(savedID) }
    private var hasUnsavedChanges: Bool {
        note != savedNote || status != savedStatus
    }

    var body: some View {
        Group {
            if let saved {
                Form {
                    Section("Course") {
                        Text(saved.course.title).font(.headline)
                        Text(saved.course.provider)
                        Button("Open Course", systemImage: "safari") {
                            openURL(saved.course.canonicalURL)
                        }
                    }
                    Section("Status") {
                        Picker("Status", selection: $status) {
                            ForEach(CourseProgressStatus.allCases) { Text($0.rawValue).tag($0) }
                        }
                    }
                    Section("Personal note") {
                        TextEditor(text: $note).frame(minHeight: 140)
                    }
                    Section {
                        Button("Save Changes") {
                            store.updateSaved(id: saved.id, note: note, status: status)
                            savedNote = note
                            savedStatus = status
                            saveConfirmation = "Saved"
                        }
                        .buttonStyle(.borderedProminent)

                        if !saveConfirmation.isEmpty {
                            Label(saveConfirmation, systemImage: "checkmark.circle.fill")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.green)
                        }

                        Button("Remove from Saved", role: .destructive) {
                            store.removeSaved(id: saved.id)
                            dismiss()
                        }
                    }
                }
                .navigationTitle("Saved Course")
                .onAppear { loadDraftIfNeeded(from: saved) }
                .onChange(of: saved.id) { _, _ in loadDraftIfNeeded(from: saved, force: true) }
                .onChange(of: note) { _, _ in
                    if hasUnsavedChanges { saveConfirmation = "" }
                }
                .onChange(of: status) { _, _ in
                    if hasUnsavedChanges { saveConfirmation = "" }
                }
            } else {
                ContentUnavailableView(
                    "Course is no longer saved",
                    systemImage: "bookmark.slash",
                    description: Text("It was removed from Saved Courses.")
                )
            }
        }
    }

    private func loadDraftIfNeeded(from saved: SavedCourse, force: Bool = false) {
        guard force || !didLoadDraft else { return }
        note = saved.note
        status = saved.status
        savedNote = saved.note
        savedStatus = saved.status
        saveConfirmation = ""
        didLoadDraft = true
    }
}

struct CourseCompareView: View {
    @Environment(\.dismiss) private var dismiss
    let courses: [CourseRecord], query: String, filters: CourseFinderFilters
    private let labels = ["Institution", "Level", "Duration", "Price", "Certificate", "Format", "Prerequisites", "Novi Score", "Main strengths", "Important limitations"]
    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow { Text("").frame(width: 160); ForEach(courses) { Text($0.title).font(.headline).frame(width: 230, alignment: .leading) } }
                    Divider()
                    ForEach(labels, id: \.self) { label in GridRow { Text(label).bold().frame(width: 160, alignment: .leading); ForEach(courses) { course in Text(compareValue(label, course)).frame(width: 230, alignment: .leading) } } }
                }.padding(24)
            }.navigationTitle("Compare Courses").toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
    private func compareValue(_ label: String, _ c: CourseRecord) -> String {
        switch label {
        case "Institution": c.institution.text; case "Level": c.level.text; case "Duration": c.duration.text; case "Price": c.price.text
        case "Certificate": c.certificateVerified ? c.certificate.rawValue : "Not published"; case "Format": c.format.text; case "Prerequisites": c.prerequisites.text
        case "Novi Score": "\(noviScore(for: c, query: query, filters: filters).total)/100"
        case "Main strengths": c.institution.verified && c.price.verified ? "Verified institution and access cost" : "Live canonical provider result"
        default: (!c.level.verified || !c.certificateVerified) ? "Level/certificate details still need provider verification" : "No major verified limitation"
        }
    }
}

struct SafariURL: Identifiable { let id = UUID(); let url: URL }


struct SafariContainer: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
