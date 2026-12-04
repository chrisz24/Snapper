import Foundation
import CoreGraphics
import CoreImage
import AppKit

/// Draws the base image plus its annotations.
///
/// Display and export both go through here, so what appears on screen is exactly what lands in the
/// exported file — no second drawing path to drift out of sync.
public enum MarkupRenderer {

    static func makeContext(size: CGSize) -> CGContext? {
        CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// - Parameters:
    ///   - pixelated: what a redaction shows when `redacted` has nothing for it.
    ///   - redacted: the obscured copy of the image for a redaction's style and level.
    ///   - counterStart: the number the first counter gets; the rest follow in the order drawn.
    public static func render(
        base: CGImage,
        elements: [MarkupElement],
        inProgress: MarkupElement?,
        cropRect: CGRect?,
        pixelated: CGImage?,
        redacted: ((MarkupStyle) -> CGImage?)? = nil,
        counterStart: Int = 1
    ) -> CGImage? {
        let height = base.height
        let full = CGRect(x: 0, y: 0, width: base.width, height: height)
        guard let context = makeContext(size: full.size) else { return nil }
        context.draw(base, in: full)

        let all = elements + (inProgress.map { [$0] } ?? [])

        // Added pictures are part of what is being marked up, so they go under everything —
        // including redactions, which must be able to hide what is in them.
        drawPictures(all, in: context)

        // Redactions next: they replace pixels, so anything drawn on top stays visible.
        for element in all where element.tool == .redact {
            draw(redaction: element, in: context,
                 pixelated: redacted?(element.style) ?? pixelated, bounds: full)
        }

        drawSpotlights(all.filter { $0.tool == .spotlight }, in: context, bounds: full)

        for element in all where ![.redact, .crop, .image, .spotlight, .counter].contains(element.tool) {
            draw(element, in: context)
        }

        // Counters on top, numbered by order, so deleting one closes the gap.
        for (index, element) in all.filter({ $0.tool == .counter }).enumerated() {
            drawCounter(element, number: counterStart + index, in: context)
        }

        // The crop marquee is guidance, not content: it never draws, it only trims the result.
        guard let rendered = context.makeImage() else { return nil }

        if let cropRect, cropRect.width > 1, cropRect.height > 1 {
            let clamped = cropRect.intersection(full).integral
            // The crop is in drawing space, which counts up from the bottom like everything else
            // here, but `cropping(to:)` counts pixel rows down from the top. Passed through
            // unflipped, a crop of the top half exported the bottom half.
            let rows = CGRect(x: clamped.minX, y: CGFloat(height) - clamped.maxY,
                              width: clamped.width, height: clamped.height)
            if clamped.width > 1, clamped.height > 1, let cropped = rendered.cropping(to: rows) {
                return cropped
            }
        }
        return rendered
    }

    /// A pre-pixelated copy of the whole image; redactions are drawn by clipping to it.
    public static func pixelate(_ image: CGImage, blockSize: CGFloat = 14) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        // Each block takes its colour from a point at its centre. Along the right and top edges
        // that point falls outside the image unless the width and height happen to divide by the
        // block size, and outside an unclamped image there is nothing, so those blocks came back
        // transparent and the original showed through them. Clamped, the edge pixels stretch out
        // to meet the sample and every block is filled.
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(blockSize, forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return CIContext().createCGImage(output, from: input.extent)
    }

    /// The image obscured in one of the redaction styles, or nil for the one that needs no image.
    public static func obscure(_ image: CGImage, style: MarkupStyle.Redaction, level: Int) -> CGImage? {
        let block = MarkupStyle.redactionBlock(level: level)
        switch style {
        case .pixelate:
            return pixelate(image, blockSize: block).map { shuffle($0, blockSize: Int(block)) }
        case .secureBlur:
            // Blurring what has already been pixelated and shuffled: it looks like a blur, but the
            // detail a deblurring tool would go looking for is not in there.
            return pixelate(image, blockSize: block)
                .map { shuffle($0, blockSize: Int(block)) }
                .flatMap { blur($0, radius: block * 0.7) }
        case .smoothBlur:
            return blur(image, radius: block * 0.8)
        case .blackOut:
            return nil
        }
    }

    private static func blur(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return CIContext().createCGImage(output, from: input.extent)
    }

    /// Swaps each block of a pixelated image with a random neighbour. Plain pixelation is a fixed sum
    /// over the original, which lets text be recovered by pixelating guesses until one matches;
    /// with the blocks moved about at random there is nothing exact to match against.
    static func shuffle(_ image: CGImage, blockSize: Int) -> CGImage {
        let width = image.width, height = image.height
        let columns = (width + blockSize - 1) / blockSize, rows = (height + blockSize - 1) / blockSize
        guard columns > 1 || rows > 1,
              let context = makeContext(size: CGSize(width: width, height: height)),
              let data = context.data else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let stride = context.bytesPerRow
        let bytes = data.bindMemory(to: UInt8.self, capacity: stride * height)

        // Blocks count from the bottom left, as Core Image lays them out; rows of memory from the top.
        var blocks = [UInt32](repeating: 0, count: columns * rows)
        func offset(x: Int, y: Int) -> Int { (height - 1 - y) * stride + x * 4 }
        for row in 0..<rows {
            for column in 0..<columns {
                let at = offset(x: min(column * blockSize + blockSize / 2, width - 1),
                                y: min(row * blockSize + blockSize / 2, height - 1))
                blocks[row * columns + column] = UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8
                    | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
            }
        }
        for row in 0..<rows {
            for column in 0..<columns {
                let otherRow = min(max(row + Int.random(in: -1...1), 0), rows - 1)
                let otherColumn = min(max(column + Int.random(in: -1...1), 0), columns - 1)
                let here = row * columns + column, there = otherRow * columns + otherColumn
                // Only between solid blocks, so a window's outline does not fray into its margin.
                guard blocks[here] >> 24 == 255, blocks[there] >> 24 == 255 else { continue }
                blocks.swapAt(here, there)
            }
        }
        for y in 0..<height {
            let line = UnsafeMutableRawPointer(bytes + offset(x: 0, y: y)).bindMemory(to: UInt32.self, capacity: width)
            let row = y / blockSize * columns
            for x in 0..<width { line[x] = blocks[row + x / blockSize] }
        }
        return context.makeImage() ?? image
    }

    // MARK: - Element drawing

    static func drawPictures(_ elements: [MarkupElement], in context: CGContext) {
        for element in elements where element.tool == .image {
            guard let image = element.picture?.image else { continue }
            context.interpolationQuality = .high
            context.draw(image, in: element.rect)
        }
    }

    /// Darkens everything outside the spotlights, however many there are and however they overlap.
    private static func drawSpotlights(_ spotlights: [MarkupElement], in context: CGContext, bounds: CGRect) {
        guard !spotlights.isEmpty else { return }
        context.saveGState()
        // Atop, so a capture's transparent margins stay transparent.
        context.setBlendMode(.sourceAtop)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setBlendMode(.normal)
        context.setFillColor(CGColor(gray: 0, alpha: 0.6))
        context.fill(bounds)
        context.setBlendMode(.clear)
        for spotlight in spotlights {
            let rect = spotlight.rect
            if spotlight.style.spotlight == .ellipse {
                context.fillEllipse(in: rect)
            } else {
                context.addPath(MarkupBackground.roundedPath(rect, radius: min(12, min(rect.width, rect.height) * 0.12)))
                context.fillPath()
            }
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private static func drawCounter(_ element: MarkupElement, number: Int, in context: CGContext) {
        let circle = element.bounds, radius = element.counterRadius
        guard radius > 0 else { return }
        let isRing = element.style.counter == .ring
        withShadow(element, in: context) {
            context.setFillColor(isRing ? MarkupColor.white.cgColor : element.color.cgColor)
            context.fillEllipse(in: circle)
            context.setStrokeColor(isRing ? element.color.cgColor : MarkupColor.white.cgColor)
            let border = isRing ? radius * 0.18 : radius * 0.1
            context.setLineWidth(border)
            context.strokeEllipse(in: circle.insetBy(dx: border / 2, dy: border / 2))

            let label = element.style.counter == .letters ? letters(number) : String(number)
            let size = radius * (label.count > 2 ? 0.8 : label.count > 1 ? 1.0 : 1.2)
            let base = NSFont.systemFont(ofSize: size, weight: .bold)
            let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
            let string = NSAttributedString(string: label, attributes: [
                .font: font,
                .foregroundColor: (isRing ? element.color : element.color.readable).nsColor,
            ])
            let extent = string.size()
            withText(in: context) {
                // Centred on the digits themselves; the line around them has more room below than above.
                string.draw(at: NSPoint(x: circle.midX - extent.width / 2,
                                        y: circle.midY - font.capHeight / 2 + font.descender))
            }
        }
    }

    /// 1 is A, 26 is Z, 27 is AA. Anything below 1 has no letter and stays a number.
    static func letters(_ number: Int) -> String {
        guard number > 0 else { return String(number) }
        var left = number, result = ""
        while left > 0 {
            left -= 1
            result = String(UnicodeScalar(UInt8(65 + left % 26))) + result
            left /= 26
        }
        return result
    }

    /// Draws with the annotation's drop shadow, if it has one. As a layer, so a shape made of several
    /// pieces casts one shadow rather than each piece shading the next.
    private static func withShadow(_ element: MarkupElement, in context: CGContext, _ draw: () -> Void) {
        guard element.style.shadow else { return draw() }
        let size = max(2, min(element.lineWidth, 12))
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -size * 0.4), blur: size * 1.2,
                          color: CGColor(gray: 0, alpha: 0.45))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        draw()
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private static func withText(in context: CGContext, _ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func draw(redaction element: MarkupElement, in context: CGContext, pixelated: CGImage?, bounds: CGRect) {
        let rect = element.rect.integral
        guard rect.width > 1, rect.height > 1 else { return }

        context.saveGState()
        context.clip(to: rect)
        if element.style.redaction == .blackOut {
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(rect)
        } else if let pixelated {
            // Copy, not the usual source-over: the pixelated blocks *replace* what is under them.
            // Drawn over the original, any block that is less than opaque — a capture's
            // transparent shadow margin pixelates to transparent blocks, which can reach into
            // the window beside it — let the very pixels being hidden show through.
            context.setBlendMode(.copy)
            context.draw(pixelated, in: bounds)
        } else {
            // No Core Image available: a solid block still removes the information.
            context.setFillColor(CGColor(gray: 0.1, alpha: 1))
            context.fill(rect)
        }
        context.restoreGState()
    }

    private static func draw(_ element: MarkupElement, in context: CGContext) {
        guard element.tool.usesShadow else { return drawShape(element, in: context) }
        withShadow(element, in: context) { drawShape(element, in: context) }
    }

    private static func drawShape(_ element: MarkupElement, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }

        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(element.strokeWidth)
        context.setStrokeColor(element.color.cgColor)
        context.setFillColor(element.color.cgColor)

        switch element.tool {
        case .rectangle:
            context.stroke(element.rect)

        case .filledRectangle:
            context.fill(element.rect)

        case .ellipse:
            context.strokeEllipse(in: element.rect)

        case .line:
            guard let a = element.points.first, let b = element.points.last else { break }
            context.move(to: a)
            context.addLine(to: b)
            context.strokePath()

        case .arrow:
            guard let a = element.points.first, let b = element.points.last, a != b else { break }
            switch element.style.arrow {
            case .tapered:
                drawArrow(from: a, to: b, in: context, lineWidth: element.lineWidth, color: element.color.cgColor)
            case .straight, .double, .curved:
                drawEvenArrow(along: element.path, bothEnds: element.style.arrow == .double,
                              in: context, lineWidth: element.lineWidth)
            }

        case .freehand:
            guard element.points.count > 1 else { break }
            context.addPath(MarkupGeometry.smoothPath(element.points))
            context.strokePath()

        case .highlight:
            // Multiply keeps the text underneath readable, the way a real highlighter does.
            context.setBlendMode(.multiply)
            var colour = element.color
            colour.alpha *= 0.38
            if element.isBrush {
                guard element.points.count > 1 else { break }
                context.setStrokeColor(colour.cgColor)
                context.addPath(MarkupGeometry.smoothPath(element.points))
                context.strokePath()
            } else {
                context.setFillColor(colour.cgColor)
                context.fill(element.rect)
            }

        case .text:
            drawText(element, in: context)

        case .redact, .crop, .spotlight, .counter, .image:
            break // handled elsewhere

        case .place, .select:
            // Never reaches here: `.place` resolves to a real shape before anything is committed, and
            // nothing is drawn with `.select`, so an element carrying either would be a bug.
            break
        }
    }

    /// An arrow whose line keeps one width, along a straight or curved path, with a head at the far
    /// end or at both.
    private static func drawEvenArrow(along path: [CGPoint], bothEnds: Bool, in context: CGContext, lineWidth: CGFloat) {
        guard let end = path.last, let start = path.first else { return }
        let length = zip(path, path.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        let head = min(max(12, lineWidth * 4), length * (bothEnds ? 0.45 : 0.9))

        // The line stops inside the head, so its round end never pokes out past the point.
        var shaft = path
        let tip = trim(&shaft, by: head * 0.7)
        shaft.reverse()
        let tail = bothEnds ? trim(&shaft, by: head * 0.7) : nil

        if shaft.count > 1 {
            context.move(to: shaft[0])
            for point in shaft.dropFirst() { context.addLine(to: point) }
            context.strokePath()
        }
        func drawHead(at point: CGPoint, from back: CGPoint) {
            let angle = atan2(point.y - back.y, point.x - back.x)
            context.move(to: point)
            for side in [-CGFloat.pi / 7, .pi / 7] {
                context.addLine(to: CGPoint(x: point.x - head * cos(angle + side),
                                            y: point.y - head * sin(angle + side)))
            }
            context.closePath()
            context.fillPath()
        }
        drawHead(at: end, from: tip)
        if let tail { drawHead(at: start, from: tail) }
    }

    /// Takes `distance` off the end of a path and returns where it now stops.
    private static func trim(_ path: inout [CGPoint], by distance: CGFloat) -> CGPoint {
        var left = distance
        while path.count > 1 {
            let a = path[path.count - 2], b = path[path.count - 1]
            let length = hypot(b.x - a.x, b.y - a.y)
            if length > left {
                let t = left / length
                path[path.count - 1] = CGPoint(x: b.x + (a.x - b.x) * t, y: b.y + (a.y - b.y) * t)
                break
            }
            left -= length
            path.removeLast()
        }
        return path.last ?? .zero
    }

    /// A tapered arrow: nearly a point at the tail, thickening towards the head.
    ///
    /// The shaft is filled rather than stroked, because a stroke has one width along its whole
    /// length and cannot taper. Shaft and head are filled as two separate paths on purpose: in a
    /// single path their subpaths wind in opposite directions where they overlap, and the non-zero
    /// winding rule then cancels that region out, leaving a white notch across the arrow at larger
    /// line widths. Two fills of the same colour simply paint over each other.
    private static func drawArrow(from start: CGPoint, to end: CGPoint, in context: CGContext, lineWidth: CGFloat, color: CGColor) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLength = max(12, lineWidth * 4)
        let headAngle = CGFloat.pi / 7

        // Across the shaft, not along it.
        let normal = angle + .pi / 2
        let tailHalf = max(0.4, lineWidth * 0.16)
        let baseHalf = max(1.2, lineWidth * 0.62)

        // Where the shaft meets the head, pulled back so the two never leave a notch.
        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * headLength * 0.62,
            y: end.y - sin(angle) * headLength * 0.62
        )

        func offset(_ point: CGPoint, by distance: CGFloat) -> CGPoint {
            CGPoint(x: point.x + cos(normal) * distance, y: point.y + sin(normal) * distance)
        }

        context.setFillColor(color)

        // The shaft, as a wedge from tail to head base.
        context.beginPath()
        context.move(to: offset(start, by: tailHalf))
        context.addLine(to: offset(shaftEnd, by: baseHalf))
        context.addLine(to: offset(shaftEnd, by: -baseHalf))
        context.addLine(to: offset(start, by: -tailHalf))
        context.closePath()
        context.fillPath()

        // The head, filled separately — see above.
        context.beginPath()
        context.move(to: end)
        context.addLine(to: CGPoint(
            x: end.x - headLength * cos(angle - headAngle),
            y: end.y - headLength * sin(angle - headAngle)
        ))
        context.addLine(to: CGPoint(
            x: end.x - headLength * cos(angle + headAngle),
            y: end.y - headLength * sin(angle + headAngle)
        ))
        context.closePath()
        context.fillPath()
    }

    private static func drawText(_ element: MarkupElement, in context: CGContext) {
        guard !element.text.isEmpty, !element.points.isEmpty else { return }
        let layout = element.textLayout

        if let box = element.boxColor {
            let radius = element.fontSize * (element.style.text == .rounded ? 0.7 : 0.25)
            context.setFillColor(box.cgColor)
            context.addPath(MarkupBackground.roundedPath(layout.box, radius: radius))
            context.fillPath()
        }

        var attributes: [NSAttributedString.Key: Any] = [
            .font: element.font,
            .foregroundColor: element.textColor.nsColor,
        ]
        func draw() {
            NSAttributedString(string: element.text, attributes: attributes)
                .draw(with: layout.text, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        withText(in: context) {
            if element.style.text == .outlined {
                // The outline on its own first, then the letters over it: stroked together, the
                // stroke eats into the letters as much as it surrounds them.
                attributes[.strokeColor] = element.color.readable.nsColor
                attributes[.strokeWidth] = 22
                draw()
                attributes[.strokeColor] = nil
                attributes[.strokeWidth] = nil
            }
            draw()
        }
    }
}
