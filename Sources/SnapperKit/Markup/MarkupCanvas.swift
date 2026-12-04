import Foundation
import CoreGraphics

/// Work on the image itself rather than on what is drawn over it.
extension MarkupRenderer {

    /// Takes a piece out of an image. `rect` counts up from the bottom like everything else here,
    /// while `cropping(to:)` counts rows down from the top.
    static func crop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        if rect == CGRect(x: 0, y: 0, width: image.width, height: image.height) { return image }
        return image.cropping(to: CGRect(x: rect.minX, y: CGFloat(image.height) - rect.maxY,
                                         width: rect.width, height: rect.height))
    }

    /// Where a point in an image of `size` ends up once the image is turned or flipped.
    static func transform(for turn: MarkupModel.Turn, size: CGSize) -> CGAffineTransform {
        switch turn {
        case .right: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.width)
        case .left: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0)
        case .flipHorizontal: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: size.width, ty: 0)
        case .flipVertical: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
        }
    }

    static func turned(_ image: CGImage, _ turn: MarkupModel.Turn) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let isQuarter = turn == .left || turn == .right
        guard let context = makeContext(size: isQuarter ? CGSize(width: size.height, height: size.width) : size)
        else { return nil }
        context.interpolationQuality = .none
        context.concatenate(transform(for: turn, size: size))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    /// The colour in an image's top left corner, for filling canvas added around it. Clear when the
    /// corner is see-through, as a window capture's is.
    static func cornerColor(of image: CGImage) -> CGColor {
        guard let corner = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)),
              let context = makeContext(size: CGSize(width: 1, height: 1)), let data = context.data
        else { return CGColor(gray: 1, alpha: 1) }
        context.draw(corner, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = data.bindMemory(to: UInt8.self, capacity: 4)
        guard p[3] == 255 else { return CGColor(gray: 0, alpha: 0) }
        return CGColor(srgbRed: CGFloat(p[0]) / 255, green: CGFloat(p[1]) / 255, blue: CGFloat(p[2]) / 255, alpha: 1)
    }

    /// The image trimmed so its empty margins are all as wide as the narrowest of them. Nil when they
    /// already are, or when the image is one flat colour.
    static func balancedRect(of image: CGImage) -> CGRect? {
        let width = image.width, height = image.height
        guard width > 2, height > 2, let context = makeContext(size: CGSize(width: width, height: height)),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let stride = context.bytesPerRow
        let bytes = data.bindMemory(to: UInt8.self, capacity: stride * height)

        // The margin is whatever matches the top left corner, give or take compression noise.
        func isContent(_ x: Int, _ y: Int) -> Bool {
            let at = y * stride + x * 4
            return (0..<4).contains { abs(Int(bytes[at + $0]) - Int(bytes[$0])) > 10 }
        }
        let columns = 0..<width
        guard let top = (0..<height).first(where: { y in columns.contains { isContent($0, y) } }),
              let bottom = (0..<height).last(where: { y in columns.contains { isContent($0, y) } }) else { return nil }
        let rows = top...bottom
        guard let left = columns.first(where: { x in rows.contains { isContent(x, $0) } }),
              let right = columns.last(where: { x in rows.contains { isContent(x, $0) } }) else { return nil }

        let margins = [left, width - 1 - right, top, height - 1 - bottom]
        let margin = margins.min() ?? 0
        guard margins.contains(where: { $0 != margin }) else { return nil }
        // Rows run from the top here and from the bottom in the result.
        let rect = CGRect(x: left - margin, y: height - 1 - bottom - margin,
                          width: right - left + 1 + margin * 2, height: bottom - top + 1 + margin * 2)
        return rect.width > 4 && rect.height > 4 ? rect : nil
    }
}
