import SwiftUI
import UIKit
import PencilKit
import PhotosUI
import ImageIO
import UniformTypeIdentifiers


private enum NoviDocumentImageProcessor {
    static func preparedImageData(from data: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { return nil }
            let properties = [kCGImageDestinationLossyCompressionQuality: 0.90] as CFDictionary
            CGImageDestinationAddImage(destination, thumbnail, properties)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
        }.value
    }
}

struct NoviTypedDocument: Identifiable, Codable, Sendable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var folderID: UUID? = nil
    var content: Data? = nil
    // Optional fields keep documents created before covers/favorites fully decodable.
    var favorite: Bool? = nil
    var coverStyle: String? = nil
    var coverImageBase64: String? = nil
    // Optional native PencilKit annotation layer for typed documents. This is
    // intentionally independent of Novi's notebook pen controller, so the approved
    // notebook/whiteboard PencilKit implementation remains untouched.
    var drawingData: Data? = nil

    var isFavorite: Bool { favorite ?? false }
}

@MainActor
final class NoviTypedDocumentStore: ObservableObject {
    static let shared = NoviTypedDocumentStore()
    @Published private(set) var documents: [NoviTypedDocument] = []
    @Published private(set) var trashed: [NoviTypedDocument] = []
    private let url: URL
    private let trashURL: URL
    private var pendingSave: Task<Void, Never>?

    private init() {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        url = directory.appendingPathComponent("novi-typed-documents.json")
        trashURL = directory.appendingPathComponent("novi-typed-documents-trash.json")
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([NoviTypedDocument].self, from: data) {
            documents = saved
        }
        if let data = try? Data(contentsOf: trashURL),
           let saved = try? JSONDecoder().decode([NoviTypedDocument].self, from: data) {
            trashed = saved
        }
    }

    @discardableResult
    func create(folderID: UUID? = nil) -> UUID {
        let document = NoviTypedDocument(title: "Untitled Document", folderID: folderID)
        documents.insert(document, at: 0)
        save()
        return document.id
    }

    func document(_ id: UUID) -> NoviTypedDocument? { documents.first { $0.id == id } }

    func update(_ id: UUID, title: String? = nil, content: Data? = nil) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        if let title { documents[index].title = title }
        if let content { documents[index].content = content }
        save()
    }

    func toggleFavorite(_ id: UUID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].favorite = !documents[index].isFavorite
        save()
    }

    func updateCover(_ id: UUID, style: String?, imageBase64: String?) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].coverStyle = style
        documents[index].coverImageBase64 = imageBase64
        save()
    }

    func updateDrawing(_ id: UUID, data: Data) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].drawingData = data
        save()
    }

    func moveToTrash(_ id: UUID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        let document = documents.remove(at: index)
        trashed.removeAll { $0.id == id }
        trashed.insert(document, at: 0)
        save()
    }

    func restore(_ id: UUID) {
        guard let index = trashed.firstIndex(where: { $0.id == id }) else { return }
        let document = trashed.remove(at: index)
        documents.removeAll { $0.id == id }
        documents.insert(document, at: 0)
        save()
    }

    func deletePermanently(_ id: UUID) {
        trashed.removeAll { $0.id == id }
        save()
    }

    // Legacy call sites now get safe Trash semantics instead of destructive deletion.
    func delete(_ id: UUID) { moveToTrash(id) }

    private func save() {
        pendingSave?.cancel()
        let activeSnapshot = documents
        let trashSnapshot = trashed
        let activeDestination = url
        let trashDestination = trashURL
        pendingSave = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(activeSnapshot) {
                    try? data.write(to: activeDestination, options: .atomic)
                }
                if let data = try? JSONEncoder().encode(trashSnapshot) {
                    try? data.write(to: trashDestination, options: .atomic)
                }
            }.value
        }
    }
}

final class NoviRichTextView: UITextView {
    var selectedAttachmentRange: NSRange? {
        didSet { setNeedsLayout() }
    }

    private let attachmentSelectionLayer = CAShapeLayer()

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        attachmentSelectionLayer.fillColor = UIColor.clear.cgColor
        attachmentSelectionLayer.strokeColor = UIColor.systemBlue.cgColor
        attachmentSelectionLayer.lineWidth = 2
        attachmentSelectionLayer.isHidden = true
        layer.addSublayer(attachmentSelectionLayer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        attachmentSelectionLayer.fillColor = UIColor.clear.cgColor
        attachmentSelectionLayer.strokeColor = UIColor.systemBlue.cgColor
        attachmentSelectionLayer.lineWidth = 2
        attachmentSelectionLayer.isHidden = true
        layer.addSublayer(attachmentSelectionLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateAttachmentSelectionFrame()
    }

    private func updateAttachmentSelectionFrame() {
        guard let range = selectedAttachmentRange,
              range.location != NSNotFound,
              range.location < attributedText.length,
              range.length > 0,
              attributedText.attribute(.attachment, at: range.location, effectiveRange: nil) is NSTextAttachment else {
            attachmentSelectionLayer.isHidden = true
            return
        }

        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        rect.origin.x += textContainerInset.left
        rect.origin.y += textContainerInset.top
        rect = rect.insetBy(dx: -5, dy: -5)

        guard rect.width > 1, rect.height > 1 else {
            attachmentSelectionLayer.isHidden = true
            return
        }

        attachmentSelectionLayer.frame = rect
        attachmentSelectionLayer.path = UIBezierPath(
            roundedRect: attachmentSelectionLayer.bounds,
            cornerRadius: 7
        ).cgPath
        attachmentSelectionLayer.isHidden = false
    }
}

@MainActor
final class NoviDocumentEditorBridge: ObservableObject {
    weak var textView: NoviRichTextView?
    @Published private(set) var hasSelectedImage = false

    enum TextStyle: String, CaseIterable, Identifiable {
        case title = "Title"
        case subtitle = "Subtitle"
        case heading1 = "Heading 1"
        case heading2 = "Heading 2"
        case heading3 = "Heading 3"
        case body = "Body"
        case caption = "Caption"
        case quote = "Quote"
        var id: String { rawValue }
    }

    private struct EditorSnapshot {
        let text: NSAttributedString
        let selection: NSRange
        let typingAttributes: [NSAttributedString.Key: Any]
        let contentOffset: CGPoint
    }

    func apply(_ style: TextStyle) {
        let specification: (CGFloat, UIFont.Weight, UIColor, CGFloat)
        switch style {
        case .title: specification = (34, .bold, UIColor(white: 0.08, alpha: 1), 12)
        case .subtitle: specification = (22, .regular, UIColor(white: 0.34, alpha: 1), 10)
        case .heading1: specification = (27, .bold, UIColor(white: 0.08, alpha: 1), 10)
        case .heading2: specification = (22, .semibold, UIColor(white: 0.10, alpha: 1), 8)
        case .heading3: specification = (19, .semibold, UIColor(white: 0.10, alpha: 1), 7)
        case .body: specification = (18, .regular, UIColor(white: 0.10, alpha: 1), 5)
        case .caption: specification = (14, .regular, UIColor(white: 0.34, alpha: 1), 4)
        case .quote: specification = (19, .medium, UIColor(white: 0.34, alpha: 1), 10)
        }
        changeParagraph { text, range, view in
            let font = UIFont.systemFont(ofSize: specification.0, weight: specification.1)
            if range.length > 0 {
                text.addAttribute(.font, value: font, range: range)
                text.addAttribute(.foregroundColor, value: specification.2, range: range)
            }
            let paragraph = self.paragraphStyle(in: text, at: range.location)
            paragraph.paragraphSpacing = specification.3
            paragraph.firstLineHeadIndent = style == .quote ? 22 : 0
            paragraph.headIndent = style == .quote ? 22 : 0
            if range.length > 0 {
                text.addAttribute(.paragraphStyle, value: paragraph, range: range)
            }
            view.typingAttributes[.font] = font
            view.typingAttributes[.foregroundColor] = specification.2
            view.typingAttributes[.paragraphStyle] = paragraph
        }
    }

    func toggleBold() { toggleTrait(.traitBold) }
    func toggleItalic() { toggleTrait(.traitItalic) }

    func toggleUnderline() {
        guard let view = textView else { return }
        let selected = view.selectedRange
        if selected.length == 0 {
            let current = (view.typingAttributes[.underlineStyle] as? Int) ?? 0
            view.typingAttributes[.underlineStyle] = current == 0 ? NSUnderlineStyle.single.rawValue : 0
            return
        }
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        let current = (text.attribute(.underlineStyle, at: selected.location, effectiveRange: nil) as? Int) ?? 0
        text.addAttribute(.underlineStyle, value: current == 0 ? NSUnderlineStyle.single.rawValue : 0, range: selected)
        commit(text, selection: selected, view: view)
    }

    func changeFontSize(by delta: CGFloat) {
        guard let view = textView else { return }
        let selected = view.selectedRange
        if selected.length == 0 {
            let font = currentFont(in: view)
            view.typingAttributes[.font] = font.withSize(min(72, max(10, font.pointSize + delta)))
            return
        }
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        text.enumerateAttribute(.font, in: selected) { value, range, _ in
            let font = (value as? UIFont) ?? UIFont.systemFont(ofSize: 18)
            text.addAttribute(.font, value: font.withSize(min(72, max(10, font.pointSize + delta))), range: range)
        }
        commit(text, selection: selected, view: view)
    }

    func setTextColor(_ color: UIColor) { setAttribute(.foregroundColor, value: color) }
    func setHighlight(_ color: UIColor?) { setAttribute(.backgroundColor, value: color ?? UIColor.clear) }

    func setAlignment(_ alignment: NSTextAlignment) {
        changeParagraph { text, range, view in
            let paragraph = self.paragraphStyle(in: text, at: range.location)
            paragraph.alignment = alignment
            if range.length > 0 { text.addAttribute(.paragraphStyle, value: paragraph, range: range) }
            view.typingAttributes[.paragraphStyle] = paragraph
        }
    }

    func setLineSpacing(_ spacing: CGFloat) {
        changeParagraph { text, range, view in
            let paragraph = self.paragraphStyle(in: text, at: range.location)
            paragraph.lineSpacing = spacing
            if range.length > 0 { text.addAttribute(.paragraphStyle, value: paragraph, range: range) }
            view.typingAttributes[.paragraphStyle] = paragraph
        }
    }

    func insertList(prefix: String) {
        guard let view = textView else { return }
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        let selected = view.selectedRange
        let paragraph = (text.string as NSString).paragraphRange(for: selected)
        let source = text.string as NSString
        var starts: [Int] = [paragraph.location]
        for index in paragraph.location..<NSMaxRange(paragraph) where source.character(at: index) == 10 {
            if index + 1 < NSMaxRange(paragraph) { starts.append(index + 1) }
        }
        var changes: [(Int, Int, String)] = []
        for (index, start) in starts.enumerated() {
            let line = (text.string as NSString).paragraphRange(for: NSRange(location: start, length: 0))
            let raw = (text.string as NSString).substring(with: line).trimmingCharacters(in: .newlines)
            let old = Self.listPrefix(in: raw)
            changes.append((start, old.utf16.count, prefix == "1." ? "\(index + 1). " : "\(prefix) "))
        }
        for (start, oldLength, marker) in changes.reversed() {
            let attrs = start < text.length ? text.attributes(at: start, effectiveRange: nil) : view.typingAttributes
            text.replaceCharacters(in: NSRange(location: start, length: oldLength),
                                   with: NSAttributedString(string: marker, attributes: attrs))
        }
        let preceding = changes.filter { $0.0 <= selected.location }.reduce(0) { $0 + $1.2.utf16.count - $1.1 }
        let inside = changes.filter { $0.0 > selected.location && $0.0 < NSMaxRange(selected) }.reduce(0) { $0 + $1.2.utf16.count - $1.1 }
        commit(text, selection: NSRange(location: max(0, selected.location + preceding), length: max(0, selected.length + inside)), view: view)
    }

    static func listPrefix(in line: String) -> String {
        for marker in ["• ", "☐ ", "☑ "] where line.hasPrefix(marker) { return marker }
        let digits = line.prefix(while: { $0.isNumber })
        let numbered = "\(digits). "
        return !digits.isEmpty && line.hasPrefix(numbered) ? numbered : ""
    }

    func toggleChecklistItem() {
        guard let view = textView else { return }
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        let start = (text.string as NSString).paragraphRange(for: view.selectedRange).location
        let line = (text.string as NSString).substring(from: start)
        let old = line.hasPrefix("☑ ") ? "☑ " : line.hasPrefix("☐ ") ? "☐ " : ""
        guard !old.isEmpty else { return }
        let attrs = text.attributes(at: start, effectiveRange: nil)
        text.replaceCharacters(in: NSRange(location: start, length: old.utf16.count),
                               with: NSAttributedString(string: old == "☐ " ? "☑ " : "☐ ", attributes: attrs))
        commit(text, selection: view.selectedRange, view: view)
    }

    func insertDivider() { insertText("\n────────────────────────\n") }

    func insertImage(_ image: UIImage) {
        guard let view = textView else { return }

        // Keep the stored image detailed enough for cropping, while preventing a huge
        // Camera Roll image from ballooning the RTFD document or stalling TextKit.
        let imageScale = min(1, 1800 / max(max(image.size.width, image.size.height), 1))
        let storedSize = CGSize(
            width: max(1, image.size.width * imageScale),
            height: max(1, image.size.height * imageScale)
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        format.scale = 1
        let storedImage = UIGraphicsImageRenderer(size: storedSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: storedSize))
        }

        // A tall portrait image used to fit only by width, which could make it taller
        // than the visible document page. Bound BOTH axes on insertion.
        let displaySize = fittedAttachmentSize(for: storedImage.size, in: view)
        let attachment = NSTextAttachment()
        attachment.image = storedImage
        attachment.bounds = CGRect(origin: .zero, size: displaySize)

        let text = NSMutableAttributedString(attributedString: view.attributedText)
        let insertion = min(view.selectedRange.location, text.length)
        let block = NSMutableAttributedString(string: insertion == 0 ? "" : "\n", attributes: view.typingAttributes)
        let attachmentOffset = block.length
        block.append(NSAttributedString(attachment: attachment))
        block.append(NSAttributedString(string: "\n", attributes: view.typingAttributes))
        text.insert(block, at: insertion)
        let attachmentRange = NSRange(location: insertion + attachmentOffset, length: 1)
        commit(text, selection: attachmentRange, view: view)
        view.selectedAttachmentRange = attachmentRange
        hasSelectedImage = true
    }

    func resizeSelectedImage(by scale: CGFloat) {
        guard let view = textView,
              let (range, attachment) = selectedAttachment(in: view),
              let image = attachment.image else { return }
        let current = attachment.bounds.size == .zero ? fittedAttachmentSize(for: image.size, in: view) : attachment.bounds.size
        let proposed = CGSize(width: current.width * scale, height: current.height * scale)
        let size = fittedAttachmentSize(for: proposed, in: view, minimumWidth: 96, allowUpscale: true)
        replaceAttachment(in: range, image: image, size: size, view: view)
    }

    func fitSelectedImageToWidth() {
        guard let view = textView,
              let (range, attachment) = selectedAttachment(in: view),
              let image = attachment.image else { return }
        let source = attachment.bounds.size == .zero ? image.size : attachment.bounds.size
        let availableWidth = max(96, view.bounds.width - view.textContainerInset.left - view.textContainerInset.right)
        let ratio = max(0.01, source.height / max(source.width, 1))
        let proposed = CGSize(width: availableWidth, height: availableWidth * ratio)
        let size = fittedAttachmentSize(for: proposed, in: view, minimumWidth: 96, allowUpscale: true)
        replaceAttachment(in: range, image: image, size: size, view: view)
    }

    func cropSelectedImage(aspectRatio: CGFloat) {
        guard aspectRatio > 0,
              let view = textView,
              let (range, attachment) = selectedAttachment(in: view),
              let sourceImage = attachment.image,
              let cgImage = sourceImage.cgImage else { return }

        let pixelWidth = CGFloat(cgImage.width)
        let pixelHeight = CGFloat(cgImage.height)
        let currentRatio = pixelWidth / max(pixelHeight, 1)
        let cropRect: CGRect
        if currentRatio > aspectRatio {
            let width = pixelHeight * aspectRatio
            cropRect = CGRect(x: (pixelWidth - width) / 2, y: 0, width: width, height: pixelHeight)
        } else {
            let height = pixelWidth / aspectRatio
            cropRect = CGRect(x: 0, y: (pixelHeight - height) / 2, width: pixelWidth, height: height)
        }
        guard let cropped = cgImage.cropping(to: cropRect.integral) else { return }
        let image = UIImage(cgImage: cropped, scale: sourceImage.scale, orientation: .up)
        let currentWidth = max(96, attachment.bounds.width)
        let target = CGSize(width: currentWidth, height: currentWidth / aspectRatio)
        let size = fittedAttachmentSize(for: target, in: view, minimumWidth: 96, allowUpscale: true)
        replaceAttachment(in: range, image: image, size: size, view: view)
    }

    func rotateSelectedImageClockwise() {
        guard let view = textView,
              let (range, attachment) = selectedAttachment(in: view),
              let source = attachment.image else { return }
        let size = CGSize(width: source.size.height, height: source.size.width)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = source.scale
        format.opaque = false
        let rotated = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.translateBy(x: size.width / 2, y: size.height / 2)
            cg.rotate(by: .pi / 2)
            source.draw(in: CGRect(x: -source.size.width / 2, y: -source.size.height / 2, width: source.size.width, height: source.size.height))
        }
        let display = fittedAttachmentSize(for: rotated.size, in: view)
        replaceAttachment(in: range, image: rotated, size: display, view: view)
    }

    func alignSelectedImage(_ alignment: NSTextAlignment) {
        guard let view = textView, let (range, _) = selectedAttachment(in: view) else { return }
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        let paragraphRange = (text.string as NSString).paragraphRange(for: range)
        let style = paragraphStyle(in: text, at: paragraphRange.location)
        style.alignment = alignment
        text.addAttribute(.paragraphStyle, value: style, range: paragraphRange)
        commit(text, selection: range, view: view)
    }

    func moveSelectedImage(_ direction: Int) {
        guard direction != 0,
              let view = textView,
              let (attachmentRange, _) = selectedAttachment(in: view) else { return }

        let text = NSMutableAttributedString(attributedString: view.attributedText)
        let sourceString = text.string as NSString
        let currentParagraph = sourceString.paragraphRange(for: attachmentRange)
        let relativeAttachmentLocation = attachmentRange.location - currentParagraph.location
        let block = text.attributedSubstring(from: currentParagraph)

        var destination: Int
        if direction < 0 {
            guard currentParagraph.location > 0 else { return }
            let previous = sourceString.paragraphRange(for: NSRange(location: max(0, currentParagraph.location - 1), length: 0))
            destination = previous.location
        } else {
            let nextStart = NSMaxRange(currentParagraph)
            guard nextStart < text.length else { return }
            let next = sourceString.paragraphRange(for: NSRange(location: nextStart, length: 0))
            destination = NSMaxRange(next)
        }

        text.deleteCharacters(in: currentParagraph)
        if destination > currentParagraph.location { destination -= currentParagraph.length }
        destination = min(max(0, destination), text.length)
        text.insert(block, at: destination)
        let selected = NSRange(location: destination + relativeAttachmentLocation, length: 1)
        commit(text, selection: selected, view: view)
    }

    func copySelectedImage() {
        guard let view = textView, let (_, attachment) = selectedAttachment(in: view), let image = attachment.image else { return }
        UIPasteboard.general.image = image
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func deleteSelectedImage() {
        guard let view = textView, let (range, _) = selectedAttachment(in: view) else { return }
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        text.deleteCharacters(in: range)
        let selection = NSRange(location: min(range.location, text.length), length: 0)
        commit(text, selection: selection, view: view)
    }

    func undo() { textView?.undoManager?.undo() }
    func redo() { textView?.undoManager?.redo() }

    func documentText(maxCharacters: Int = 18_000) -> String {
        guard let raw = textView?.attributedText.string else { return "" }
        let clean = raw
            .replacingOccurrences(of: "\u{FFFC}", with: "[Image]")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > maxCharacters else { return clean }
        return String(clean.prefix(maxCharacters))
    }

    func selectedText(maxCharacters: Int = 8_000) -> String? {
        guard let view = textView, view.selectedRange.length > 0 else { return nil }
        let source = view.attributedText.string as NSString
        let range = NSIntersectionRange(view.selectedRange, NSRange(location: 0, length: source.length))
        guard range.length > 0 else { return nil }
        let clean = source.substring(with: range)
            .replacingOccurrences(of: "\u{FFFC}", with: "[Image]")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return clean.count > maxCharacters ? String(clean.prefix(maxCharacters)) : clean
    }

    func syncSelectionState() {
        guard let view = textView else {
            hasSelectedImage = false
            return
        }
        let range = selectedAttachment(in: view)?.0
        view.selectedAttachmentRange = range
        hasSelectedImage = range != nil
    }

    func selectAttachment(at location: Int) {
        guard let view = textView, location >= 0, location < view.attributedText.length,
              view.attributedText.attribute(.attachment, at: location, effectiveRange: nil) is NSTextAttachment else { return }
        let range = NSRange(location: location, length: 1)
        view.selectedRange = range
        view.selectedAttachmentRange = range
        hasSelectedImage = true
    }

    private func insertText(_ string: String) {
        guard let view = textView else { return }
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        let selected = view.selectedRange
        let insertion = min(selected.location, text.length)
        if selected.length > 0 { text.deleteCharacters(in: selected) }
        text.insert(NSAttributedString(string: string, attributes: view.typingAttributes), at: insertion)
        commit(text, selection: NSRange(location: insertion + string.utf16.count, length: 0), view: view)
    }

    private func toggleTrait(_ trait: UIFontDescriptor.SymbolicTraits) {
        guard let view = textView else { return }
        let selected = view.selectedRange
        if selected.length == 0 {
            view.typingAttributes[.font] = toggledFont(currentFont(in: view), trait: trait)
            return
        }
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        text.enumerateAttribute(.font, in: selected) { value, range, _ in
            let font = (value as? UIFont) ?? UIFont.systemFont(ofSize: 18)
            text.addAttribute(.font, value: self.toggledFont(font, trait: trait), range: range)
        }
        commit(text, selection: selected, view: view)
    }

    private func toggledFont(_ font: UIFont, trait: UIFontDescriptor.SymbolicTraits) -> UIFont {
        var traits = font.fontDescriptor.symbolicTraits
        if traits.contains(trait) { traits.remove(trait) } else { traits.insert(trait) }
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    private func currentFont(in view: UITextView) -> UIFont {
        if view.selectedRange.location < view.attributedText.length,
           let font = view.attributedText.attribute(.font, at: view.selectedRange.location, effectiveRange: nil) as? UIFont {
            return font
        }
        return (view.typingAttributes[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 18)
    }

    private func setAttribute(_ key: NSAttributedString.Key, value: Any) {
        guard let view = textView else { return }
        let selected = view.selectedRange
        if selected.length == 0 {
            view.typingAttributes[key] = value
            return
        }
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        text.addAttribute(key, value: value, range: selected)
        commit(text, selection: selected, view: view)
    }

    private func changeParagraph(_ change: (NSMutableAttributedString, NSRange, NoviRichTextView) -> Void) {
        guard let view = textView else { return }
        let previous = snapshot(of: view)
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        let selected = view.selectedRange
        let paragraph: NSRange
        if text.length == 0 {
            paragraph = NSRange(location: 0, length: 0)
        } else {
            paragraph = (text.string as NSString).paragraphRange(for: selected)
        }
        change(text, paragraph, view)
        commit(text, selection: selected, view: view, previous: previous)
    }

    private func paragraphStyle(in text: NSAttributedString, at location: Int) -> NSMutableParagraphStyle {
        let safeLocation = min(max(0, location), max(0, text.length - 1))
        if text.length > 0,
           let existing = text.attribute(.paragraphStyle, at: safeLocation, effectiveRange: nil) as? NSParagraphStyle,
           let copy = existing.mutableCopy() as? NSMutableParagraphStyle {
            return copy
        }
        return NSMutableParagraphStyle()
    }

    private func fittedAttachmentSize(
        for source: CGSize,
        in view: NoviRichTextView,
        minimumWidth: CGFloat = 96,
        allowUpscale: Bool = false
    ) -> CGSize {
        let availableWidth = max(minimumWidth, min(680, view.bounds.width - view.textContainerInset.left - view.textContainerInset.right))
        // This editor is intentionally page-like. An inserted image should never occupy
        // more than a comfortable page viewport even when the source is an extremely tall photo.
        let availableHeight: CGFloat = 560
        let safeWidth = max(1, source.width)
        let safeHeight = max(1, source.height)
        var scale = min(availableWidth / safeWidth, availableHeight / safeHeight)
        if !allowUpscale { scale = min(1, scale) }
        var result = CGSize(width: safeWidth * scale, height: safeHeight * scale)
        if result.width < minimumWidth {
            let up = minimumWidth / max(result.width, 1)
            result = CGSize(width: result.width * up, height: result.height * up)
            if result.height > availableHeight {
                let down = availableHeight / result.height
                result = CGSize(width: result.width * down, height: result.height * down)
            }
        }
        return CGSize(width: max(1, result.width), height: max(1, result.height))
    }

    private func selectedAttachment(in view: NoviRichTextView) -> (NSRange, NSTextAttachment)? {
        let selected = view.selectedRange
        guard view.attributedText.length > 0 else { return nil }

        let candidates: [Int]
        if selected.length > 0 {
            candidates = Array(selected.location..<min(NSMaxRange(selected), view.attributedText.length))
        } else {
            candidates = [selected.location, selected.location - 1]
        }

        for location in candidates where location >= 0 && location < view.attributedText.length {
            if let attachment = view.attributedText.attribute(.attachment, at: location, effectiveRange: nil) as? NSTextAttachment {
                return (NSRange(location: location, length: 1), attachment)
            }
        }
        return nil
    }

    private func replaceAttachment(in range: NSRange, image: UIImage, size: CGSize, view: NoviRichTextView) {
        let replacement = NSTextAttachment()
        replacement.image = image
        replacement.bounds = CGRect(origin: .zero, size: size)
        let text = NSMutableAttributedString(attributedString: view.attributedText)
        text.replaceCharacters(in: range, with: NSAttributedString(attachment: replacement))
        commit(text, selection: range, view: view)
    }

    private func snapshot(of view: NoviRichTextView) -> EditorSnapshot {
        EditorSnapshot(
            text: NSAttributedString(attributedString: view.attributedText),
            selection: view.selectedRange,
            typingAttributes: view.typingAttributes,
            contentOffset: view.contentOffset
        )
    }

    private func commit(
        _ text: NSAttributedString,
        selection: NSRange,
        view: NoviRichTextView,
        previous: EditorSnapshot? = nil
    ) {
        let previous = previous ?? snapshot(of: view)
        let nextTypingAttributes = view.typingAttributes
        let nextContentOffset = view.contentOffset
        apply(
            text,
            selection: selection,
            typingAttributes: nextTypingAttributes,
            contentOffset: nextContentOffset,
            to: view
        )
        view.undoManager?.registerUndo(withTarget: self) { [weak view] bridge in
            guard let view else { return }
            bridge.restore(previous, in: view)
        }
    }

    private func restore(_ snapshot: EditorSnapshot, in view: NoviRichTextView) {
        let inverse = self.snapshot(of: view)
        apply(
            snapshot.text,
            selection: snapshot.selection,
            typingAttributes: snapshot.typingAttributes,
            contentOffset: snapshot.contentOffset,
            to: view
        )
        view.undoManager?.registerUndo(withTarget: self) { [weak view] bridge in
            guard let view else { return }
            bridge.restore(inverse, in: view)
        }
    }

    private func apply(
        _ text: NSAttributedString,
        selection: NSRange,
        typingAttributes: [NSAttributedString.Key: Any],
        contentOffset: CGPoint,
        to view: NoviRichTextView
    ) {
        view.attributedText = text
        let location = min(max(0, selection.location), text.length)
        let length = min(selection.length, max(0, text.length - location))
        view.selectedRange = NSRange(location: location, length: length)
        view.typingAttributes = typingAttributes
        view.setContentOffset(contentOffset, animated: false)
        syncSelectionState()
        view.setNeedsLayout()
        view.delegate?.textViewDidChange?(view)
    }
}

private final class NoviTypedDocumentEditorContainer: UIView {
    let textView = NoviRichTextView()
    let drawingCanvas = PKCanvasView()
    var onLayout: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        addSubview(textView)
        addSubview(drawingCanvas)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .clear
        addSubview(textView)
        addSubview(drawingCanvas)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        textView.frame = bounds
        drawingCanvas.frame = bounds
        onLayout?()
    }
}

private struct NoviRichTextEditor: UIViewRepresentable {
    let document: NoviTypedDocument
    @ObservedObject var bridge: NoviDocumentEditorBridge
    let drawMode: Bool
    let save: (Data) -> Void
    let saveDrawing: (Data) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(save: save, saveDrawing: saveDrawing, bridge: bridge)
    }

    func makeUIView(context: Context) -> NoviTypedDocumentEditorContainer {
        let container = NoviTypedDocumentEditorContainer()
        let view = container.textView
        let canvas = container.drawingCanvas

        view.delegate = context.coordinator
        context.coordinator.textView = view
        context.coordinator.drawingCanvas = canvas
        context.coordinator.container = container
        view.backgroundColor = UIColor(red: 0.965, green: 0.958, blue: 0.94, alpha: 1)
        view.textColor = UIColor(white: 0.10, alpha: 1)
        view.tintColor = .systemBlue
        view.font = .systemFont(ofSize: 18)
        view.textContainerInset = UIEdgeInsets(top: 54, left: 54, bottom: 120, right: 54)
        view.textContainer.lineFragmentPadding = 0
        view.keyboardDismissMode = .interactive
        view.alwaysBounceVertical = true
        view.allowsEditingTextAttributes = true
        view.typingAttributes = defaultTypingAttributes()
        if let data = document.content,
           let restored = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtfd],
                documentAttributes: nil
           ) {
            view.attributedText = restored
        }

        let attachmentTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleAttachmentTap(_:)))
        attachmentTap.cancelsTouchesInView = false
        attachmentTap.delegate = context.coordinator
        view.addGestureRecognizer(attachmentTap)

        canvas.delegate = context.coordinator
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .pencilOnly
        canvas.tool = PKInkingTool(.pen, color: UIColor(white: 0.08, alpha: 1), width: 1.0)
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 1
        canvas.alwaysBounceVertical = true
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = true
        if let data = document.drawingData,
           let drawing = try? PKDrawing(data: data) {
            canvas.drawing = drawing
        }

        container.onLayout = { [weak coordinator = context.coordinator] in
            coordinator?.synchronizeCanvasGeometry()
        }

        bridge.textView = view
        bridge.syncSelectionState()
        context.coordinator.setDrawMode(drawMode)
        context.coordinator.synchronizeCanvasGeometry()
        return container
    }

    func updateUIView(_ container: NoviTypedDocumentEditorContainer, context: Context) {
        context.coordinator.save = save
        context.coordinator.saveDrawing = saveDrawing
        context.coordinator.bridge = bridge
        context.coordinator.textView = container.textView
        context.coordinator.drawingCanvas = container.drawingCanvas
        context.coordinator.container = container
        bridge.textView = container.textView
        context.coordinator.setDrawMode(drawMode)
        context.coordinator.synchronizeCanvasGeometry()
    }

    static func dismantleUIView(_ container: NoviTypedDocumentEditorContainer, coordinator: Coordinator) {
        coordinator.persist(container.textView)
        coordinator.persistDrawing(container.drawingCanvas)
    }

    private func defaultTypingAttributes() -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 5
        paragraph.baseWritingDirection = .natural
        paragraph.alignment = .natural
        return [
            .font: UIFont.systemFont(ofSize: 18),
            .foregroundColor: UIColor(white: 0.10, alpha: 1),
            .paragraphStyle: paragraph
        ]
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, PKCanvasViewDelegate {
        var save: (Data) -> Void
        var saveDrawing: (Data) -> Void
        weak var textView: NoviRichTextView?
        weak var drawingCanvas: PKCanvasView?
        weak var container: NoviTypedDocumentEditorContainer?
        var bridge: NoviDocumentEditorBridge
        private var saveWork: DispatchWorkItem?
        private var drawingSaveWork: DispatchWorkItem?
        private var applyingListReturn = false
        private var synchronizingScroll = false
        private var isDrawingMode = false

        init(
            save: @escaping (Data) -> Void,
            saveDrawing: @escaping (Data) -> Void,
            bridge: NoviDocumentEditorBridge
        ) {
            self.save = save
            self.saveDrawing = saveDrawing
            self.bridge = bridge
        }

        func setDrawMode(_ enabled: Bool) {
            guard isDrawingMode != enabled || drawingCanvas?.isUserInteractionEnabled != enabled else { return }
            isDrawingMode = enabled
            drawingCanvas?.isUserInteractionEnabled = enabled
            drawingCanvas?.isScrollEnabled = enabled
            drawingCanvas?.showsVerticalScrollIndicator = enabled
            textView?.isEditable = !enabled
            textView?.isSelectable = !enabled
            if enabled {
                textView?.resignFirstResponder()
                if let textView, let canvas = drawingCanvas {
                    canvas.setContentOffset(textView.contentOffset, animated: false)
                }
            } else if let textView, let canvas = drawingCanvas {
                textView.setContentOffset(canvas.contentOffset, animated: false)
            }
        }

        func synchronizeCanvasGeometry() {
            guard let textView, let canvas = drawingCanvas else { return }
            textView.layoutIfNeeded()
            let width = max(textView.bounds.width, textView.contentSize.width)
            let height = max(textView.bounds.height, textView.contentSize.height)
            let next = CGSize(width: width, height: height)
            if canvas.contentSize != next { canvas.contentSize = next }
            if !isDrawingMode {
                let maxY = max(0, height - canvas.bounds.height)
                let y = min(max(0, textView.contentOffset.y), maxY)
                if abs(canvas.contentOffset.y - y) > 0.5 {
                    canvas.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                }
            }
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText: String) -> Bool {
            guard replacementText == "\n", !applyingListReturn else { return true }
            let full = textView.text as NSString
            let paragraph = full.paragraphRange(for: NSRange(location: min(range.location, full.length), length: 0))
            let beforeCursor = full.substring(with: NSRange(location: paragraph.location, length: max(0, range.location - paragraph.location)))
            let prefix = NoviDocumentEditorBridge.listPrefix(in: beforeCursor)
            guard !prefix.isEmpty else { return true }
            applyingListReturn = true
            defer { applyingListReturn = false }
            if beforeCursor == prefix {
                textView.selectedRange = NSRange(location: paragraph.location, length: prefix.utf16.count)
                textView.deleteBackward()
            } else {
                let next: String
                if prefix.hasSuffix(". "), let number = Int(prefix.dropLast(2)) { next = "\(number + 1). " }
                else if prefix == "☑ " { next = "☐ " }
                else { next = prefix }
                textView.selectedRange = range
                textView.insertText("\n" + next)
            }
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let rich = textView as? NoviRichTextView else { return }
            schedulePersist(rich)
            bridge.syncSelectionState()
            synchronizeCanvasGeometry()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            bridge.syncSelectionState()
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            guard let rich = textView as? NoviRichTextView else { return }
            persist(rich)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !synchronizingScroll, let textView, let canvas = drawingCanvas else { return }
            synchronizingScroll = true
            defer { synchronizingScroll = false }
            if scrollView === canvas {
                textView.setContentOffset(canvas.contentOffset, animated: false)
            } else if scrollView === textView {
                canvas.setContentOffset(textView.contentOffset, animated: false)
            }
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            scheduleDrawingPersist(canvasView)
        }

        private func schedulePersist(_ textView: NoviRichTextView) {
            saveWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.persist(textView)
            }
            saveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }

        private func scheduleDrawingPersist(_ canvas: PKCanvasView) {
            drawingSaveWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak canvas] in
                guard let self, let canvas else { return }
                self.persistDrawing(canvas)
            }
            drawingSaveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }

        func persist(_ textView: NoviRichTextView) {
            saveWork?.cancel()
            saveWork = nil
            if let data = try? textView.attributedText.data(
                from: NSRange(location: 0, length: textView.attributedText.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
            ) {
                save(data)
            }
        }

        func persistDrawing(_ canvas: PKCanvasView) {
            drawingSaveWork?.cancel()
            drawingSaveWork = nil
            saveDrawing(canvas.drawing.dataRepresentation())
        }

        @objc func handleAttachmentTap(_ recognizer: UITapGestureRecognizer) {
            guard !isDrawingMode, recognizer.state == .ended, let view = textView else { return }
            let point = recognizer.location(in: view)
            var textPoint = point
            // TextKit coordinates live in the scroll view's content space. Without the
            // contentOffset correction, an image could become impossible to select after scrolling.
            textPoint.x += view.contentOffset.x - view.textContainerInset.left
            textPoint.y += view.contentOffset.y - view.textContainerInset.top

            view.layoutManager.ensureLayout(for: view.textContainer)
            let glyphIndex = view.layoutManager.glyphIndex(for: textPoint, in: view.textContainer)
            guard glyphIndex < view.layoutManager.numberOfGlyphs else { return }
            let charIndex = view.layoutManager.characterIndexForGlyph(at: glyphIndex)
            guard charIndex < view.attributedText.length else { return }

            let paragraph = (view.text as NSString).paragraphRange(for: NSRange(location: charIndex, length: 0))
            let line = (view.text as NSString).substring(with: paragraph)
            if (line.hasPrefix("☐ ") || line.hasPrefix("☑ ")) && charIndex <= paragraph.location + 1 {
                let markerGlyphs = view.layoutManager.glyphRange(
                    forCharacterRange: NSRange(location: paragraph.location, length: 1), actualCharacterRange: nil)
                let markerRect = view.layoutManager.boundingRect(forGlyphRange: markerGlyphs, in: view.textContainer)
                    .insetBy(dx: -10, dy: -8)
                if markerRect.contains(textPoint) {
                    view.selectedRange = NSRange(location: paragraph.location, length: 0)
                    bridge.toggleChecklistItem()
                    return
                }
            }
            guard view.attributedText.attribute(.attachment, at: charIndex, effectiveRange: nil) is NSTextAttachment else { return }

            let glyphRange = view.layoutManager.glyphRange(
                forCharacterRange: NSRange(location: charIndex, length: 1),
                actualCharacterRange: nil
            )
            var hitRect = view.layoutManager.boundingRect(forGlyphRange: glyphRange, in: view.textContainer)
            hitRect = hitRect.insetBy(dx: -12, dy: -12)
            guard hitRect.contains(textPoint) else { return }
            bridge.selectAttachment(at: charIndex)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }
    }
}

private struct NoviDocumentRibbon: View {
    @ObservedObject var editor: NoviDocumentEditorBridge
    @Binding var chosenPhoto: PhotosPickerItem?
    @Binding var drawMode: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Section("Style") {
                        ForEach(NoviDocumentEditorBridge.TextStyle.allCases) { style in
                            Button(style.rawValue) { editor.apply(style) }
                        }
                    }
                    Section("Emphasis") {
                        Button("Bold", systemImage: "bold") { editor.toggleBold() }
                        Button("Italic", systemImage: "italic") { editor.toggleItalic() }
                        Button("Underline", systemImage: "underline") { editor.toggleUnderline() }
                    }
                    Section("Text size") {
                        Button("Smaller", systemImage: "textformat.size.smaller") { editor.changeFontSize(by: -2) }
                        Button("Larger", systemImage: "textformat.size.larger") { editor.changeFontSize(by: 2) }
                    }
                    Section("Alignment") {
                        Button("Align Left", systemImage: "text.alignleft") { editor.setAlignment(.left) }
                        Button("Centre", systemImage: "text.aligncenter") { editor.setAlignment(.center) }
                        Button("Align Right", systemImage: "text.alignright") { editor.setAlignment(.right) }
                    }
                    Section("Spacing") {
                        Button("Compact") { editor.setLineSpacing(2) }
                        Button("Normal") { editor.setLineSpacing(5) }
                        Button("Wide") { editor.setLineSpacing(10) }
                    }
                    Section("Colour") {
                        Button("Black") { editor.setTextColor(.black) }
                        Button("Blue") { editor.setTextColor(.systemBlue) }
                        Button("Red") { editor.setTextColor(.systemRed) }
                        Divider()
                        Button("Yellow Highlight") { editor.setHighlight(.systemYellow.withAlphaComponent(0.42)) }
                        Button("Blue Highlight") { editor.setHighlight(.systemBlue.withAlphaComponent(0.24)) }
                        Button("Remove Highlight") { editor.setHighlight(nil) }
                    }
                } label: {
                    ribbonLabel("Format", systemImage: "textformat")
                }

                Menu {
                    Button("Bulleted List", systemImage: "list.bullet") { editor.insertList(prefix: "•") }
                    Button("Numbered List", systemImage: "list.number") { editor.insertList(prefix: "1.") }
                    Button("Checklist", systemImage: "checklist") { editor.insertList(prefix: "☐") }
                    Button("Check or uncheck item", systemImage: "checkmark.square") { editor.toggleChecklistItem() }
                    Divider()
                    Button("Insert Divider", systemImage: "minus") { editor.insertDivider() }
                } label: {
                    ribbonLabel("Lists", systemImage: "list.bullet")
                }

                PhotosPicker(selection: $chosenPhoto, matching: .images) {
                    ribbonLabel("Image", systemImage: "photo")
                }
                .disabled(drawMode)

                if editor.hasSelectedImage && !drawMode {
                    Menu {
                        Section("Size") {
                            Button("Smaller", systemImage: "arrow.down.right.and.arrow.up.left") { editor.resizeSelectedImage(by: 0.86) }
                            Button("Larger", systemImage: "arrow.up.left.and.arrow.down.right") { editor.resizeSelectedImage(by: 1.16) }
                            Button("Fit to Text Width", systemImage: "arrow.left.and.right.square") { editor.fitSelectedImageToWidth() }
                        }
                        Section("Edit") {
                            Button("Crop Square", systemImage: "crop") { editor.cropSelectedImage(aspectRatio: 1) }
                            Button("Crop 4:3", systemImage: "crop") { editor.cropSelectedImage(aspectRatio: 4.0 / 3.0) }
                            Button("Crop 16:9", systemImage: "crop") { editor.cropSelectedImage(aspectRatio: 16.0 / 9.0) }
                            Button("Rotate 90°", systemImage: "rotate.right") { editor.rotateSelectedImageClockwise() }
                        }
                        Section("Position") {
                            Button("Move Earlier", systemImage: "arrow.up") { editor.moveSelectedImage(-1) }
                            Button("Move Later", systemImage: "arrow.down") { editor.moveSelectedImage(1) }
                            Button("Align Left", systemImage: "text.alignleft") { editor.alignSelectedImage(.left) }
                            Button("Centre", systemImage: "text.aligncenter") { editor.alignSelectedImage(.center) }
                            Button("Align Right", systemImage: "text.alignright") { editor.alignSelectedImage(.right) }
                        }
                        Section {
                            Button("Copy Image", systemImage: "doc.on.doc") { editor.copySelectedImage() }
                            Button("Delete Image", systemImage: "trash", role: .destructive) { editor.deleteSelectedImage() }
                        }
                    } label: {
                        ribbonLabel("Image Edit", systemImage: "photo.badge.checkmark")
                    }
                }

                Button {
                    drawMode.toggle()
                } label: {
                    ribbonLabel(drawMode ? "Done Drawing" : "Draw", systemImage: drawMode ? "checkmark.circle.fill" : "pencil.tip")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(drawMode ? "Finish drawing" : "Draw on document")


                ribbonDivider
                toolButton("arrow.uturn.backward", accessibility: "Undo") { editor.undo() }
                    .disabled(drawMode)
                toolButton("arrow.uturn.forward", accessibility: "Redo") { editor.redo() }
                    .disabled(drawMode)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(Color(red: 0.075, green: 0.085, blue: 0.10))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.10)).frame(height: 1) }
    }

    private func toolButton(_ systemImage: String, accessibility: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { ribbonLabel(nil, systemImage: systemImage) }.accessibilityLabel(accessibility)
    }

    private func ribbonLabel(_ title: String?, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.system(size: 15, weight: .semibold))
            if let title { Text(title).font(.system(size: 14, weight: .semibold)) }
        }
        .foregroundStyle(.white)
        .frame(minWidth: title == nil ? 34 : 62, minHeight: 32)
        .padding(.horizontal, title == nil ? 1 : 7)
        .background(Color.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var ribbonDivider: some View {
        Rectangle().fill(Color.white.opacity(0.16)).frame(width: 1, height: 25).padding(.horizontal, 2)
    }
}

struct NoviTypedDocumentView: View {
    @ObservedObject private var store = NoviTypedDocumentStore.shared
    let documentID: UUID
    @StateObject private var editor = NoviDocumentEditorBridge()
    @State private var chosenPhoto: PhotosPickerItem?
    @State private var titleDraft = ""
    @State private var showCoverPicker = false
    @State private var isImportingImage = false
    @State private var drawMode = false

    var body: some View {
        Group {
            if let document = store.document(documentID) {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.text.fill").foregroundStyle(.blue).font(.title3)
                        TextField("Document name", text: $titleDraft)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .textFieldStyle(.plain)
                            .onSubmit { saveTitle(document.title) }
                            .onChange(of: titleDraft) { _, newValue in
                                let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !clean.isEmpty { store.update(documentID, title: clean) }
                            }
                        Spacer()
                        Button {
                            store.toggleFavorite(documentID)
                        } label: {
                            Image(systemName: document.isFavorite ? "star.fill" : "star")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(document.isFavorite ? Color.yellow : Color.white.opacity(0.84))
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.07), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(document.isFavorite ? "Remove from Favorites" : "Add to Favorites")

                        Button {
                            showCoverPicker = true
                        } label: {
                            Image(systemName: "rectangle.on.rectangle.angled")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.84))
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.07), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Change document cover")

                        Label("Saved", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.green.opacity(0.88))
                    }
                    .padding(.horizontal, 22)
                    .frame(height: 54)
                    .background(Color(red: 0.055, green: 0.062, blue: 0.075))

                    ZStack(alignment: .trailing) {
                        NoviDocumentRibbon(
                            editor: editor,
                            chosenPhoto: $chosenPhoto,
                            drawMode: $drawMode
                        )
                        if isImportingImage {
                            HStack(spacing: 7) {
                                ProgressView().controlSize(.small).tint(.white)
                                Text("Preparing image…")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.82))
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .padding(.trailing, 12)
                        }
                    }

                    NoviRichTextEditor(
                        document: document,
                        bridge: editor,
                        drawMode: drawMode,
                        save: { data in store.update(documentID, content: data) },
                        saveDrawing: { data in store.updateDrawing(documentID, data: data) }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(drawMode ? Color.blue.opacity(0.72) : Color.white.opacity(0.10), lineWidth: drawMode ? 2 : 1)
                    }
                    .shadow(color: Color.black.opacity(0.38), radius: 18, y: 8)
                    .padding(.horizontal, 34)
                    .padding(.top, 24)
                    .padding(.bottom, 28)
                }
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.10, green: 0.11, blue: 0.13), Color(red: 0.055, green: 0.06, blue: 0.072)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Color(red: 0.055, green: 0.062, blue: 0.075), for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .onAppear {
                    titleDraft = document.title
                }
                .onDisappear { saveTitle(document.title) }
                .onChange(of: chosenPhoto) { _, item in
                    guard let item else { return }
                    isImportingImage = true
                    Task {
                        let raw = try? await item.loadTransferable(type: Data.self)
                        var prepared: Data?
                        if let raw {
                            prepared = await NoviDocumentImageProcessor.preparedImageData(from: raw)
                        } else {
                            prepared = nil
                        }
                        await MainActor.run {
                            if let prepared, let image = UIImage(data: prepared) {
                                editor.insertImage(image)
                            }
                            chosenPhoto = nil
                            isImportingImage = false
                        }
                    }
                }
                .sheet(isPresented: $showCoverPicker) {
                    NoviCoverPickerSheet(
                        title: document.title,
                        kind: .document,
                        initialStyle: document.coverStyle,
                        initialImageBase64: document.coverImageBase64,
                        previewLoader: { await NoviContentCoverRenderer.documentPreview(document) }
                    ) { style, image in
                        store.updateCover(documentID, style: style, imageBase64: image)
                    }
                }
            } else {
                ContentUnavailableView("Document not found", systemImage: "doc.badge.xmark")
            }
        }
    }

    private func saveTitle(_ fallback: String) {
        let clean = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        store.update(documentID, title: clean.isEmpty ? fallback : clean)
    }

}

private struct NoviTypedDocumentShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

private enum NoviTypedDocumentExporter {
    static func export(_ document: NoviTypedDocument) throws -> URL {
        let cleaned = document.title
            .replacingOccurrences(of: #"[^A-Za-z0-9 _-]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (cleaned.isEmpty ? "Novi Document" : cleaned) + ".rtfd"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        let data: Data
        if let content = document.content {
            data = content
        } else {
            let attributed = NSAttributedString(string: document.title)
            data = try attributed.data(
                from: NSRange(location: 0, length: attributed.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
            )
        }
        try data.write(to: url, options: .atomic)
        return url
    }
}

struct NoviTypedDocumentCard: View {
    @ObservedObject private var store = NoviTypedDocumentStore.shared
    @State private var confirmDelete = false
    @State private var renaming = false
    @State private var draftName = ""
    @State private var showCoverPicker = false
    @State private var shareItem: NoviTypedDocumentShareItem?
    @State private var exportError: String?
    let document: NoviTypedDocument
    let open: () -> Void

    var body: some View {
        let coverKey = document.coverStyle == nil || document.coverStyle == NoviCoverStyle.none.rawValue || document.coverStyle == NoviCoverStyle.transparent.rawValue
            ? NoviContentCoverRenderer.key(for: document)
            : nil
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                NoviLibraryCover(
                    title: document.title,
                    kind: .document,
                    styleRaw: document.coverStyle,
                    imageBase64: document.coverImageBase64,
                    previewKey: coverKey,
                    previewLoader: { await NoviContentCoverRenderer.documentPreview(document, cacheKey: coverKey) },
                    contentPreview: document.coverStyle == nil
                )
            }
            .buttonStyle(.plain)

            HStack(alignment: .firstTextBaseline) {
                Button(action: open) {
                    Text(document.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)
                Menu {
                    Button(document.isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: document.isFavorite ? "star.slash" : "star") {
                        store.toggleFavorite(document.id)
                    }
                    Button("Change Cover", systemImage: "rectangle.on.rectangle.angled") { showCoverPicker = true }
                    Button("Rename", systemImage: "pencil") { draftName = document.title; renaming = true }
                    Button("Export", systemImage: "square.and.arrow.up", action: exportDocument)
                    Button("Move to Trash", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Document actions")
            }

            Text("Document · \(document.createdAt.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)

            HStack {
                Button { store.toggleFavorite(document.id) } label: {
                    Image(systemName: document.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(Color.blue)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(document.isFavorite ? "Remove from Favorites" : "Add to Favorites")

                Button(action: exportDocument) {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)

                Spacer()

                Button(role: .destructive) { confirmDelete = true } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Move document to Trash")
            }
            .font(.caption.weight(.semibold))
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.secondary.opacity(0.10), lineWidth: 1)
        }
        .alert("Document name", isPresented: $renaming) {
            TextField("Name", text: $draftName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { store.update(document.id, title: name) }
            }
        }
        .alert(
            "Export failed",
            isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })
        ) {
            Button("OK", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "The document could not be exported.")
        }
        .sheet(isPresented: $showCoverPicker) {
            NoviCoverPickerSheet(
                title: document.title,
                kind: .document,
                initialStyle: document.coverStyle,
                initialImageBase64: document.coverImageBase64,
                        previewLoader: { await NoviContentCoverRenderer.documentPreview(document) }
            ) { style, image in
                store.updateCover(document.id, style: style, imageBase64: image)
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .confirmationDialog("Move this document to Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) { store.moveToTrash(document.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can restore it later from Trash.")
        }
    }

    private func exportDocument() {
        do {
            shareItem = NoviTypedDocumentShareItem(url: try NoviTypedDocumentExporter.export(document))
        } catch {
            exportError = error.localizedDescription
        }
    }
}

@MainActor
final class NoviDocumentPreviewCache {
    static let shared = NoviDocumentPreviewCache()
    private let images = NSCache<NSString, UIImage>()

    private init() { images.totalCostLimit = 32 * 1024 * 1024 }

    func image(for document: NoviTypedDocument, cacheKey: String? = nil) -> UIImage? {
        let keyValue = cacheKey ?? NoviContentCoverRenderer.key(for: document)
        let key = keyValue as NSString
        if let cached = images.object(forKey: key) { return cached }
        if let persistent = NoviCoverPreviewCache.shared.image(for: keyValue) {
            images.setObject(persistent, forKey: key, cost: Int(persistent.size.width * persistent.size.height * 4))
            return persistent
        }
        let content: NSAttributedString
        if let data = document.content,
           let decoded = try? NSAttributedString(data: data,
               options: [.documentType: NSAttributedString.DocumentType.rtfd],
               documentAttributes: nil) {
            content = decoded
        } else {
            content = NSAttributedString(string: document.title, attributes: [
                .font: UIFont.systemFont(ofSize: 46, weight: .semibold),
                .foregroundColor: UIColor.darkText
            ])
        }
        if content.length == 0 && (document.drawingData?.isEmpty ?? true) { return nil }
        let size = CGSize(width: 1200, height: 1540)
        let logicalSize = CGSize(width: 640, height: 820)
        let renderScale = size.width / logicalSize.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let preview = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.965, green: 0.958, blue: 0.94, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            context.cgContext.scaleBy(x: renderScale, y: renderScale)
            // Use TextKit to lay out the same rich text and attachments as the
            // editor. Drawing the text as a plain string would lose formatting.
            let storage = NSTextStorage(attributedString: content)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: 550, height: 735))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            let glyphs = layout.glyphRange(for: container)
            layout.drawBackground(forGlyphRange: glyphs, at: CGPoint(x: 45, y: 48))
            layout.drawGlyphs(forGlyphRange: glyphs, at: CGPoint(x: 45, y: 48))
            if let drawingData = document.drawingData,
               let drawing = try? PKDrawing(data: drawingData), !drawing.strokes.isEmpty {
                drawing.image(from: CGRect(origin: .zero, size: logicalSize), scale: renderScale)
                    .draw(in: CGRect(origin: .zero, size: logicalSize))
            }
        }
        let finished = preview
        images.setObject(finished, forKey: key, cost: Int(size.width * size.height * 4))
        return finished
    }
}
