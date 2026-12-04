import Foundation
import CoreGraphics
import ImageIO

/// The backdrop a screenshot can be set on: what fills it, and how the screenshot sits in it.
/// Lengths are in points, and scaled by the capture's own scale when drawn.
public struct MarkupBackground: Equatable, Codable, Sendable {
    public enum Fill: Equatable, Codable, Sendable {
        case gradient(Int)
        case solid(MarkupColor)
        case image(path: String)
    }

    public enum Ratio: String, CaseIterable, Codable, Sendable {
        case auto, square, fiveFour, fourThree, threeTwo, sixteenNine, nineSixteen

        public var title: String {
            switch self {
            case .auto: "Auto"
            case .square: "1:1"
            case .fiveFour: "5:4"
            case .fourThree: "4:3"
            case .threeTwo: "3:2"
            case .sixteenNine: "16:9"
            case .nineSixteen: "9:16"
            }
        }

        /// Width over height; nil leaves the shape to the content.
        public var value: CGFloat? {
            switch self {
            case .auto: nil
            case .square: 1
            case .fiveFour: 5 / 4
            case .fourThree: 4 / 3
            case .threeTwo: 3 / 2
            case .sixteenNine: 16 / 9
            case .nineSixteen: 9 / 16
            }
        }
    }

    public struct Preset: Equatable, Codable, Sendable, Identifiable {
        public var id = UUID()
        public var name: String
        public var background: MarkupBackground

        public init(name: String, background: MarkupBackground) {
            self.name = name
            self.background = background
        }
    }

    public var fill: Fill = .gradient(0)
    public var padding: CGFloat = 48
    public var cornerRadius: CGFloat = 12
    /// 0 is none, 1 the heaviest.
    public var shadow: CGFloat = 0.5
    public var ratio: Ratio = .auto
    /// Where the screenshot sits, each from -1 to 1 with 0 the middle; y counts up.
    public var alignX: Int = 0
    public var alignY: Int = 0

    public init() {}

    public static let gradients: [[MarkupColor]] = [
        [hex(0x8E7BFF), hex(0xFF7EB6)], [hex(0x4FACFE), hex(0x00D9E8)], [hex(0xFF9A5A), hex(0xFF4E7A)],
        [hex(0x34D399), hex(0x0E8FA8)], [hex(0xF9D976), hex(0xF39F86)], [hex(0xC3CFE2), hex(0xF5F7FA)],
        [hex(0x1E3C72), hex(0x2A7DB8)], [hex(0x2B2D42), hex(0x6B6F8F)], [hex(0xFF5F6D), hex(0xFFC371)],
        [hex(0x5F2C82), hex(0x49A09D)], [hex(0xA8E063), hex(0x56AB2F)], [hex(0xFBC2EB), hex(0xA6C1EE)],
        [hex(0x0F2027), hex(0x2C5364)], [hex(0x7F00FF), hex(0xE100FF)], [hex(0xFFDEE9), hex(0xB5FFFC)],
    ]

    public static let solids: [MarkupColor] = [
        .white, hex(0xE5E7EB), hex(0x1F2937), .black, hex(0xFDE68A), hex(0xBFDBFE),
    ]

    private static func hex(_ value: Int) -> MarkupColor {
        MarkupColor(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
                    blue: Double(value & 255) / 255)
    }

    // MARK: - Layout

    public struct Layout: Equatable, Sendable {
        public var canvas: CGSize
        /// Where the screenshot goes, in the canvas's pixels, counting up from the bottom.
        public var content: CGRect
        public var cornerRadius: CGFloat
    }

    public func layout(content size: CGSize, scale: CGFloat) -> Layout {
        let margin = (padding * scale).rounded()
        var canvas = CGSize(width: size.width + margin * 2, height: size.height + margin * 2)
        if let ratio = ratio.value {
            if canvas.width / canvas.height < ratio {
                canvas.width = (canvas.height * ratio).rounded()
            } else {
                canvas.height = (canvas.width / ratio).rounded()
            }
        }
        // An edge alignment pushes the screenshot flush against that edge, as if it ran off it.
        let origin = CGPoint(
            x: ((canvas.width - size.width) * CGFloat(alignX + 1) / 2).rounded(),
            y: ((canvas.height - size.height) * CGFloat(alignY + 1) / 2).rounded()
        )
        return Layout(canvas: canvas, content: CGRect(origin: origin, size: size),
                      cornerRadius: min(cornerRadius * scale, min(size.width, size.height) / 2))
    }

    // MARK: - Drawing

    /// The backdrop with the screenshot's shadow on it, but not the screenshot. The editor shows
    /// this behind the live image and export draws the image onto it, so the two cannot differ.
    public func backdrop(for content: CGImage, scale: CGFloat) -> CGImage? {
        let layout = layout(content: CGSize(width: content.width, height: content.height), scale: scale)
        guard let context = MarkupRenderer.makeContext(size: layout.canvas) else { return nil }
        let full = CGRect(origin: .zero, size: layout.canvas)
        drawFill(in: context, full: full)

        if shadow > 0, let shape = Self.rounded(content, radius: layout.cornerRadius) {
            // The screenshot itself is drawn off to the side and only its shadow lands on the canvas.
            // That way the shadow follows the image's own outline: a window capture has transparent
            // margins, and a plain rectangle's shadow showed straight through them.
            let away = layout.canvas.width + layout.content.width
            context.saveGState()
            context.setShadow(offset: CGSize(width: away, height: -10 * shadow * scale),
                              blur: 44 * shadow * scale,
                              color: CGColor(gray: 0, alpha: 0.25 + 0.35 * shadow))
            context.draw(shape, in: layout.content.offsetBy(dx: -away, dy: 0))
            context.restoreGState()
        }
        return context.makeImage()
    }

    /// The finished picture: the screenshot, corners rounded, on its backdrop.
    public func compose(_ content: CGImage, scale: CGFloat) -> CGImage? {
        let layout = layout(content: CGSize(width: content.width, height: content.height), scale: scale)
        guard let backdrop = backdrop(for: content, scale: scale),
              let context = MarkupRenderer.makeContext(size: layout.canvas) else { return nil }
        context.draw(backdrop, in: CGRect(origin: .zero, size: layout.canvas))
        context.addPath(Self.roundedPath(layout.content, radius: layout.cornerRadius))
        context.clip()
        context.draw(content, in: layout.content)
        return context.makeImage()
    }

    private static func rounded(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let context = MarkupRenderer.makeContext(size: rect.size) else { return nil }
        context.addPath(roundedPath(rect, radius: radius))
        context.clip()
        context.draw(image, in: rect)
        return context.makeImage()
    }

    static func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let radius = max(0, min(radius, rect.width / 2, rect.height / 2))
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func drawFill(in context: CGContext, full: CGRect) {
        switch fill {
        case .solid(let color):
            context.setFillColor(color.cgColor)
            context.fill(full)
        case .gradient(let index):
            drawGradient(index, in: context, full: full)
        case .image(let path):
            guard let image = Self.loadImage(at: path, covering: full.size) else {
                // Moved or deleted since it was chosen; something has to be there.
                drawGradient(0, in: context, full: full)
                return
            }
            let size = CGSize(width: image.width, height: image.height)
            let factor = max(full.width / size.width, full.height / size.height)
            let drawn = CGSize(width: size.width * factor, height: size.height * factor)
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: (full.width - drawn.width) / 2, y: (full.height - drawn.height) / 2,
                                           width: drawn.width, height: drawn.height))
        }
    }

    private func drawGradient(_ index: Int, in context: CGContext, full: CGRect) {
        let colors = Self.gradients[min(max(index, 0), Self.gradients.count - 1)].map(\.cgColor)
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: colors as CFArray, locations: nil) else { return }
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: full.maxY),
                                   end: CGPoint(x: full.maxX, y: 0),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// Decoded no larger than needed, and the right way up for a photo with an orientation tag.
    private static func loadImage(at path: String, covering size: CGSize) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(8192, max(size.width, size.height) * 2),
        ] as CFDictionary)
    }
}
