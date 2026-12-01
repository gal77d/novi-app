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

struct TemplateOnlyPage: UIViewRepresentable {
    let template: PaperTemplate
    let isWhiteboard: Bool

    func makeUIView(context: Context) -> TemplateBackgroundUIView {
        let view = TemplateBackgroundUIView()
        view.template = template
        view.isWhiteboard = isWhiteboard
        view.setNeedsDisplay()
        return view
    }

    func updateUIView(_ view: TemplateBackgroundUIView, context: Context) {
        if view.template != template || view.isWhiteboard != isWhiteboard {
            view.template = template
            view.isWhiteboard = isWhiteboard
            view.setNeedsDisplay()
        }
    }
}

final class TemplateBackgroundUIView: UIView {
    override class var layerClass: AnyClass { CATiledLayer.self }

    var template: PaperTemplate = .blank { didSet { setNeedsDisplay() } }
    var isWhiteboard = false { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        contentMode = .redraw
        if let tiled = layer as? CATiledLayer {
            tiled.tileSize = CGSize(width: 512, height: 512)
            tiled.levelsOfDetail = 4
            tiled.levelsOfDetailBias = 4
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        let paper = isWhiteboard
            ? UIColor.white
            : UIColor(red: 1.0, green: 0.997, blue: 0.985, alpha: 1)
        paper.setFill()
        ctx.fill(rect)

        let line = UIColor.systemGray.withAlphaComponent(0.34)
        let subtle = UIColor.systemGray.withAlphaComponent(0.32)
        ctx.setLineWidth(1)

        switch template {
        case .blank:
            break

        case .ruled:
            // College-like ruling across nearly the full logical sheet.
            line.setStroke()
            let spacing: CGFloat = 30
            let left = isWhiteboard ? rect.minX : max(34, rect.minX)
            let right = isWhiteboard ? rect.maxX : min(bounds.width - 34, rect.maxX)
            var y = floor(rect.minY / spacing) * spacing
            if y < 0 { y = 0 }
            while y <= min(bounds.height, rect.maxY + spacing) {
                ctx.move(to: CGPoint(x: left, y: y))
                ctx.addLine(to: CGPoint(x: right, y: y))
                y += spacing
            }
            ctx.strokePath()

        case .grid:
            line.setStroke()
            let spacing: CGFloat = 30
            let horizontalLeft: CGFloat = isWhiteboard ? rect.minX : max(54, rect.minX)
            let horizontalRight: CGFloat = isWhiteboard ? rect.maxX : min(bounds.width - 54, rect.maxX)
            let verticalTop: CGFloat = isWhiteboard ? rect.minY : max(72, rect.minY)
            let verticalBottom: CGFloat = isWhiteboard ? rect.maxY : min(bounds.height - 54, rect.maxY)

            if horizontalRight > horizontalLeft && verticalBottom > verticalTop {
                var y = floor(verticalTop / spacing) * spacing
                while y <= verticalBottom + spacing {
                    if y >= verticalTop - spacing {
                        ctx.move(to: CGPoint(x: horizontalLeft, y: y))
                        ctx.addLine(to: CGPoint(x: horizontalRight, y: y))
                    }
                    y += spacing
                }
                var x = floor(horizontalLeft / spacing) * spacing
                while x <= horizontalRight + spacing {
                    if x >= horizontalLeft - spacing {
                        ctx.move(to: CGPoint(x: x, y: verticalTop))
                        ctx.addLine(to: CGPoint(x: x, y: verticalBottom))
                    }
                    x += spacing
                }
                ctx.strokePath()
            }

        case .dotted:
            subtle.setFill()
            let spacing: CGFloat = 30
            let left: CGFloat = isWhiteboard ? rect.minX : max(54, rect.minX)
            let right: CGFloat = isWhiteboard ? rect.maxX : min(bounds.width - 54, rect.maxX)
            let top: CGFloat = isWhiteboard ? rect.minY : max(72, rect.minY)
            let bottom: CGFloat = isWhiteboard ? rect.maxY : min(bounds.height - 54, rect.maxY)
            guard right > left, bottom > top else { return }

            var y = floor(top / spacing) * spacing
            while y <= bottom + spacing {
                var x = floor(left / spacing) * spacing
                while x <= right + spacing {
                    if x >= left - 1 && y >= top - 1 {
                        ctx.fillEllipse(
                            in: CGRect(x: x - 1.35, y: y - 1.35, width: 2.7, height: 2.7)
                        )
                    }
                    x += spacing
                }
                y += spacing
            }

        case .cornell:
            line.setStroke()
            let left: CGFloat = 54
            let right: CGFloat = bounds.width - 54
            let headerY: CGFloat = 126
            let cueX: CGFloat = 240
            let footerY: CGFloat = bounds.height - 150

            if rect.minY <= headerY && rect.maxY >= headerY {
                ctx.move(to: CGPoint(x: left, y: headerY))
                ctx.addLine(to: CGPoint(x: right, y: headerY))
            }
            if rect.minX <= cueX && rect.maxX >= cueX {
                ctx.move(to: CGPoint(x: cueX, y: headerY))
                ctx.addLine(to: CGPoint(x: cueX, y: footerY))
            }
            if rect.minY <= footerY && rect.maxY >= footerY {
                ctx.move(to: CGPoint(x: left, y: footerY))
                ctx.addLine(to: CGPoint(x: right, y: footerY))
            }

            let spacing: CGFloat = 38
            var y = headerY + spacing
            while y < footerY {
                if y >= rect.minY - spacing && y <= rect.maxY + spacing {
                    ctx.move(to: CGPoint(x: max(cueX + 20, rect.minX), y: y))
                    ctx.addLine(to: CGPoint(x: min(right, rect.maxX), y: y))
                }
                y += spacing
            }
            ctx.strokePath()
        }
    }
}

struct PaperBackground: View {
    let template: PaperTemplate
    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 1, green: 0.995, blue: 0.975)))
                let line = Color.gray.opacity(0.22)
                switch template {
                case .blank: break
                case .ruled:
                    var path = Path(); stride(from: 32.0, through: size.height, by: 32.0).forEach { y in path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)) }; context.stroke(path, with: .color(line), lineWidth: 1)
                case .grid:
                    var path = Path(); stride(from: 28.0, through: size.height, by: 28.0).forEach { y in path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)) }; stride(from: 28.0, through: size.width, by: 28.0).forEach { x in path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)) }; context.stroke(path, with: .color(line), lineWidth: 1)
                case .dotted:
                    for y in stride(from: 28.0, through: size.height, by: 28.0) { for x in stride(from: 28.0, through: size.width, by: 28.0) { context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(Color.gray.opacity(0.35))) } }
                case .cornell:
                    var path = Path(); stride(from: 32.0, through: size.height, by: 32.0).forEach { y in path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)) }; path.move(to: CGPoint(x: size.width * 0.24, y: 0)); path.addLine(to: CGPoint(x: size.width * 0.24, y: size.height)); context.stroke(path, with: .color(line), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

struct PagesSheet: View {
    @EnvironmentObject var store: NoviStore
    let bookID: UUID
    @Binding var currentPageID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var pagePendingDeletion: UUID?
    @State private var pendingPageNumber = 0

    var body: some View {
        NavigationStack {
            List {
                if let book = store.notebook(bookID) {
                    ForEach(Array(book.pages.enumerated()), id: \.element.id) { index, page in
                        HStack(spacing: 12) {
                            Button {
                                currentPageID = page.id
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Text("Page \(index + 1)")
                                    Spacer()
                                    Text(page.template.rawValue)
                                        .foregroundStyle(.secondary)
                                    if currentPageID == page.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                pagePendingDeletion = page.id
                                pendingPageNumber = index + 1
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14, weight: .semibold))
                                    .frame(width: 34, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(book.pages.count <= 1)
                            .opacity(book.pages.count <= 1 ? 0.28 : 1)
                            .accessibilityLabel("Delete Page \(index + 1)")
                        }
                    }
                }
            }
            .navigationTitle("Pages")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert(
                "Delete Page \(pendingPageNumber)?",
                isPresented: Binding(
                    get: { pagePendingDeletion != nil },
                    set: { if !$0 { pagePendingDeletion = nil } }
                )
            ) {
                Button("Cancel", role: .cancel) {
                    pagePendingDeletion = nil
                }
                Button("Delete", role: .destructive) {
                    guard let pageID = pagePendingDeletion else { return }
                    let deletingCurrentPage = currentPageID == pageID
                    let nextPageID = store.deletePage(bookID: bookID, pageID: pageID)
                    let currentStillExists = currentPageID.flatMap { selected in
                        store.notebook(bookID)?.pages.contains(where: { $0.id == selected })
                    } ?? false

                    if deletingCurrentPage || !currentStillExists {
                        currentPageID = nextPageID
                    }
                    pagePendingDeletion = nil
                }
            } message: {
                Text("This permanently removes the page, including its handwriting, notes and inserted visuals.")
            }
        }
    }
}

struct NoviChatMessage: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: String
    var content: String
}

struct NoviAIPenRequest: Codable, Equatable {
    static let prefix = "NOVI_AI_PEN_V2:"

    var action: String
    var selection: String
    var pageContext: String

    var transport: String {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else {
            return Self.prefix
        }
        return Self.prefix + json
    }

    static func decodeTransport(_ raw: String) -> NoviAIPenRequest? {
        guard raw.hasPrefix(prefix) else { return nil }
        let json = String(raw.dropFirst(prefix.count))
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(NoviAIPenRequest.self, from: data)
    }

    var displayText: String {
        let cleanSelection = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanSelection.isEmpty
            ? "AI Pen · \(action)"
            : "AI Pen · \(action)\n\(cleanSelection)"
    }
}

enum NoviAcademicWebResearch {
    /// Lightweight academic web context for Teacher and AI Pen.
    /// Study/Practice/Flashcards never call this path.
    static func research(question: String, contextHint: String = "") async -> String {
        let clean = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let hint = contextHint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 3 else { return "" }

        let searchText = [clean, hint]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let boundedSearch = String(searchText.prefix(320))

        var components = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrsearch", value: boundedSearch),
            URLQueryItem(name: "gsrlimit", value: "3"),
            URLQueryItem(name: "prop", value: "extracts"),
            URLQueryItem(name: "exintro", value: "1"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "exchars", value: "750"),
            URLQueryItem(name: "format", value: "json")
        ]

        guard let url = components.url else { return "" }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.cachePolicy = .reloadRevalidatingCacheData
        request.setValue(
            "Novi/1.0 (educational tutor; iPad Swift Playgrounds)",
            forHTTPHeaderField: "User-Agent"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let query = root["query"] as? [String: Any],
                  let pages = query["pages"] as? [String: Any] else {
                return ""
            }

            var rows: [(index: Int, text: String)] = []
            for value in pages.values {
                guard let page = value as? [String: Any] else { continue }
                let title = (page["title"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let extract = (page["extract"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, !extract.isEmpty else { continue }
                let index = page["index"] as? Int ?? Int.max
                rows.append((index, "\(title): \(extract)"))
            }

            return rows
                .sorted { $0.index < $1.index }
                .prefix(2)
                .map { $0.text }
                .joined(separator: "\n\n")
        } catch {
            // Teacher still has the model's broader academic knowledge if the network
            // is unavailable. Never make an internet failure break Teacher.
            return ""
        }
    }
}
