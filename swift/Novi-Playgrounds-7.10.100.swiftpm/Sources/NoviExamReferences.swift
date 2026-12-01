import Foundation
import SwiftUI

struct NoviExamPaperLink: Codable, Identifiable, Equatable {
    var id: String { url.absoluteString }
    let title: String
    let url: URL
}
/// Bounded, optional discovery. Web results never replace the selected notebook.
enum NoviExamPaperSearch {
    static func search(configuration: NoviExamConfiguration, objectives: [NoviExamObjective]) async -> [NoviExamPaperLink] {
        let domain: String
        switch configuration.level {
        case .ap: domain = "apcentral.collegeboard.org"
        case .gcse, .aLevel: domain = "ocr.org.uk"
        case .ib: domain = "ibo.org"
        default: return []
        }
        let topic = objectives.prefix(3).map(\.title).joined(separator: " ")
        let subject = configuration.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = subject.isEmpty ? String(topic.prefix(150)) : subject
        guard !terms.isEmpty else { return [] }
        var components = URLComponents(string: "https://www.bing.com/search")!
        components.queryItems = [.init(name: "format", value: "rss"),
            .init(name: "q", value: "site:\(domain) \(configuration.level.rawValue) \(terms) past exam questions mark scheme scoring guidelines")]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url); request.timeoutInterval = 6
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            var data = Data()
            for try await byte in bytes { if data.count >= 300_000 { return [] }; data.append(byte) }
            try Task.checkCancellation()
            let delegate = NoviExamRSSParser(domain: domain)
            let parser = XMLParser(data: data); parser.delegate = delegate
            guard parser.parse() else { return [] }
            return Array(delegate.links.prefix(5))
        } catch { return [] }
    }
}
private final class NoviExamRSSParser: NSObject, XMLParserDelegate {
    let domain: String
    var links: [NoviExamPaperLink] = []
    private var inItem = false
    private var field = "", title = "", link = ""
    init(domain: String) { self.domain = domain }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        field = name
        if name == "item" { inItem = true; title = ""; link = "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
        if field == "title" { title += string }
        if field == "link" { link += string }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "item" {
            inItem = false
            if let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https",
               let host = url.host, (host == domain || host.hasSuffix("." + domain)), !links.contains(where: { $0.url == url }) {
                links.append(NoviExamPaperLink(title: title, url: url))
            }
        }
        field = ""
    }
}
struct NoviExamPaperLinksView: View {
    let document: NoviExamDocument
    var body: some View {
        if let links = document.paperLinks, !links.isEmpty {
            DisclosureGroup("Released papers and marking resources") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(links) { item in Link(item.title, destination: item.url) }
                    Text("Novi checks downloadable paper/marking-guide pairs where their identity can be verified. Matching skills can inform original questions; other links remain references. You can also add a paper and its marking guide in setup.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 8)
            }
        }
    }
}
/// Separate view keeps the setup's SwiftUI expression small enough for Playgrounds.
struct NoviExamSourceOptions: View {
    @ObservedObject var model: NoviExamController
    let document: NoviExamDocument
    let source: NoviExamSource
    private func update(_ change: @escaping (inout NoviExamSource) -> Void) {
        model.mutate(document.id) { doc in
            if let i = doc.sources.firstIndex(where: { $0.id == source.id }) { change(&doc.sources[i]) }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Use this file as", selection: Binding<String>(get: { source.referenceRole ?? "study" },
                set: { value in update { $0.referenceRole = value == "study" ? nil : value } })) {
                Text("Study material").tag("study")
                Text("Past question paper").tag("paper")
                Text("Marking guide").tag("guide")
            }
            if source.referenceRole != nil {
                Toggle("I have permission to adapt this material", isOn: Binding(
                    get: { source.reuseAllowed == true }, set: { value in update { $0.reuseAllowed = value } }))
            }
            if source.referenceRole == "paper" {
                Picker("Paired marking guide", selection: Binding<UUID?>(
                    get: { source.markingGuideID }, set: { value in update { $0.markingGuideID = value } })) {
                    Text("Choose marking guide").tag(UUID?.none)
                    ForEach(document.sources.filter { $0.referenceRole == "guide" }) { guide in
                        Text(guide.title).tag(Optional(guide.id))
                    }
                }
            }
        }.disabled(model.busy)
    }
}
