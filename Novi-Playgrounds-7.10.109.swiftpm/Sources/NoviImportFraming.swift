import SwiftUI
import UIKit
import PDFKit

struct NoviImportFrameTarget: Identifiable {
    let id: UUID
    let image: UIImage
    let initial: NoviNormalizedCrop
    init?(page: NoviPage) {
        id = page.id
        if let data = page.importedPDFData, let document = PDFDocument(data: data), let source = document.page(at: 0) {
            image = NoviImportedPageMargins.sourcePreview(source)
        } else if let data = page.importedOriginalImageData ?? page.aiNoteImageData, let source = UIImage(data: data) {
            image = source
        } else { return nil }
        initial = page.importedPageCrop ?? .full
    }
}

/// Framing only: the source file stays intact. Finger/Pencil handling on the
/// notebook is unchanged; this editor is a separate import-only sheet.
struct NoviImportFrameEditor: View {
    let target: NoviImportFrameTarget
    let apply: (NoviNormalizedCrop) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var crop: NoviNormalizedCrop
    init(target: NoviImportFrameTarget, apply: @escaping (NoviNormalizedCrop) -> Void) {
        self.target = target; self.apply = apply
        _crop = State(initialValue: target.initial)
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Text("Set the page edges. The original file is preserved.")
                    .foregroundStyle(.secondary)
                GeometryReader { proxy in
                    let rect = NoviImportGeometry.aspectFit(target.image.size, in: CGRect(origin: .zero, size: proxy.size))
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: target.image).resizable().scaledToFit()
                            .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                        Rectangle().stroke(.blue, lineWidth: 3)
                            .frame(width: rect.width * crop.width, height: rect.height * crop.height)
                            .position(x: rect.minX + rect.width * (crop.x + crop.width / 2),
                                      y: rect.minY + rect.height * (crop.y + crop.height / 2))
                    }
                }
                HStack {
                    Button("Original Page") { crop = .full }
                    Spacer()
                    Button("Trim Blank Borders") {
                        crop = NoviImportedPageMargins.excessBlankMargins(in: target.image) ?? .full
                    }
                }
                edge("Left", value: Binding(get: { crop.x }, set: { value in
                    let right = crop.x + crop.width; crop.x = value; crop.width = right - value
                }), range: 0...max(0.001, crop.x + crop.width - 0.18))
                edge("Right", value: Binding(get: { crop.x + crop.width }, set: { crop.width = $0 - crop.x }),
                     range: min(0.999, crop.x + 0.18)...1)
                edge("Top", value: Binding(get: { crop.y }, set: { value in
                    let bottom = crop.y + crop.height; crop.y = value; crop.height = bottom - value
                }), range: 0...max(0.001, crop.y + crop.height - 0.18))
                edge("Bottom", value: Binding(get: { crop.y + crop.height }, set: { crop.height = $0 - crop.y }),
                     range: min(0.999, crop.y + 0.18)...1)
            }
            .padding(24)
            .navigationTitle("Imported Page")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply") { apply(crop.clamped()); dismiss() } }
            }
        }
    }
    private func edge(_ name: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack { Text(name).frame(width: 65, alignment: .leading); Slider(value: value, in: range) }
    }
}

enum NoviImportCoordinateMap {
    static func transform(oldSize: CGSize, sourceAspect: Double, oldCrop: NoviNormalizedCrop,
                          newSize: CGSize, newCrop: NoviNormalizedCrop) -> CGAffineTransform {
        let source = CGSize(width: sourceAspect * oldCrop.width, height: oldCrop.height)
        let oldImage = NoviImportGeometry.aspectFit(source, in: CGRect(origin: .zero, size: oldSize))
        let sx = newSize.width * oldCrop.width / (newCrop.width * oldImage.width)
        let sy = newSize.height * oldCrop.height / (newCrop.height * oldImage.height)
        let tx = newSize.width * (oldCrop.x - newCrop.x) / newCrop.width - oldImage.minX * sx
        let ty = newSize.height * (oldCrop.y - newCrop.y) / newCrop.height - oldImage.minY * sy
        return CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)
    }
}
