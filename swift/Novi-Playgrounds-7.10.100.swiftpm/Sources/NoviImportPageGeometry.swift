import CoreGraphics

/// One geometry contract for import, tiled PDF display and exported PDF pages.
/// Crops use top-left coordinates relative to the rotated source CropBox.
enum NoviImportPageGeometry {
    static func sourceSize(_ page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox).standardized
        let turn = ((page.rotationAngle % 360) + 360) % 360
        return turn == 90 || turn == 270
            ? CGSize(width: box.height, height: box.width) : box.size
    }

    static func validCrop(_ crop: NoviNormalizedCrop?) -> NoviNormalizedCrop? {
        guard let crop, crop.x.isFinite, crop.y.isFinite,
              crop.width.isFinite, crop.height.isFinite else { return nil }
        let rect = crop.cgRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }
        return NoviNormalizedCrop(x: Double(rect.minX), y: Double(rect.minY),
                                  width: Double(rect.width), height: Double(rect.height))
    }

    static func visibleSize(source: CGSize, crop: NoviNormalizedCrop?) -> CGSize {
        let c = validCrop(crop)
        return CGSize(width: source.width * CGFloat(c?.width ?? 1),
                      height: source.height * CGFloat(c?.height ?? 1))
    }

    static func sourceRect(in bounds: CGRect, crop: NoviNormalizedCrop?) -> CGRect {
        let c = validCrop(crop)
        let width = bounds.width / CGFloat(c?.width ?? 1)
        let height = bounds.height / CGFloat(c?.height ?? 1)
        return CGRect(x: -CGFloat(c?.x ?? 0) * width,
                      y: -CGFloat(1 - (c?.y ?? 0) - (c?.height ?? 1)) * height,
                      width: width, height: height)
    }
}
