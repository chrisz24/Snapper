import Foundation
import CoreGraphics
import AppKit

/// A picture inside an annotation. Compared by identity: the pixels never change once placed.
public struct MarkupPicture: Equatable, @unchecked Sendable {
    public let image: CGImage
    public init(_ image: CGImage) { self.image = image }
    public static func == (a: MarkupPicture, b: MarkupPicture) -> Bool { a.image === b.image }
}

/// One annotation, in image pixel coordinates so export is exact at any zoom.
public struct MarkupElement: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var tool: MarkupTool
    /// Two opposite corners for boxes, the two ends for lines, every sample for drawn strokes, the
    /// first line's bottom left for text, the centre for counters. A curved arrow has a third point
    /// in the middle: where the curve bends to.
    public var points: [CGPoint]
    public var color: MarkupColor
    public var lineWidth: CGFloat
    public var text: String
    public var style: MarkupStyle
    /// How wide text may run before it wraps. Nil never wraps.
    public var wrapWidth: CGFloat?
    public var picture: MarkupPicture?

    public init(
        id: UUID = UUID(),
        tool: MarkupTool,
        points: [CGPoint],
        color: MarkupColor,
        lineWidth: CGFloat,
        text: String = "",
        style: MarkupStyle = MarkupStyle(),
        wrapWidth: CGFloat? = nil,
        picture: MarkupPicture? = nil
    ) {
        self.id = id
        self.tool = tool
        self.points = points
        self.color = color
        self.lineWidth = lineWidth
        self.text = text
        self.style = style
        self.wrapWidth = wrapWidth
        self.picture = picture
    }

    /// Bounding rect for the drag-defined tools.
    public var rect: CGRect {
        guard let first = points.first, let last = points.last else { return .zero }
        return MarkupGeometry.rect(from: first, to: last)
    }

    /// Everything the annotation covers, line width aside.
    public var bounds: CGRect {
        switch tool {
        case .text:
            return textLayout.box
        case .counter:
            guard let center = points.first else { return .zero }
            return CGRect(x: center.x - counterRadius, y: center.y - counterRadius,
                          width: counterRadius * 2, height: counterRadius * 2)
        default:
            guard let first = points.first else { return .zero }
            return path.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        }
    }

    var isCurved: Bool { tool == .arrow && style.arrow == .curved && points.count == 3 }

    /// The points a line-like annotation actually runs through.
    var path: [CGPoint] {
        isCurved ? MarkupGeometry.curve(from: points[0], through: points[1], to: points[2]) : points
    }

    var isBrush: Bool { tool == .freehand || (tool == .highlight && style.highlight == .brush) }

    /// Width of the line as drawn: a highlighter brush is much broader than a pen at the same size.
    var strokeWidth: CGFloat { tool == .highlight ? lineWidth * 4 : lineWidth }

    var counterRadius: CGFloat { max(10, lineWidth * 3.5) }

    // MARK: - Text

    var fontSize: CGFloat { max(14, lineWidth * 5) }

    var font: NSFont {
        let base = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        func design(_ design: NSFontDescriptor.SystemDesign) -> NSFont {
            base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: fontSize) } ?? base
        }
        switch style.text {
        case .rounded: return design(.rounded)
        case .serif: return design(.serif)
        case .monospaced: return .monospacedSystemFont(ofSize: fontSize, weight: .medium)
        case .outlined: return .systemFont(ofSize: fontSize, weight: .bold)
        default: return base
        }
    }

    var textColor: MarkupColor { style.text == .box || style.text == .rounded ? color.readable : color }

    var boxColor: MarkupColor? {
        switch style.text {
        case .box, .rounded: color
        case .light: .white
        case .monospaced: MarkupColor(red: 0.12, green: 0.13, blue: 0.16)
        case .plain, .outlined, .serif: nil
        }
    }

    /// Where text goes, and the box around it. It grows down from the first line, so adding a line
    /// does not move what is already typed.
    var textLayout: (text: CGRect, box: CGRect) {
        guard let origin = points.first else { return (.zero, .zero) }
        let font = font
        let lineHeight = NSAttributedString(string: "X", attributes: [.font: font]).size().height
        let string = NSAttributedString(string: text.isEmpty ? " " : text, attributes: [.font: font])
        let size = string.boundingRect(
            with: CGSize(width: wrapWidth ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let width = size.width.rounded(.up) + 1, height = max(lineHeight, size.height).rounded(.up)
        let rect = CGRect(x: origin.x, y: origin.y - (height - lineHeight), width: width, height: height)
        let box = style.text.hasBox ? rect.insetBy(dx: -fontSize * 0.45, dy: -fontSize * 0.2) : rect
        return (rect, box)
    }

    // MARK: - Moving and resizing

    public func moved(dx: CGFloat, dy: CGFloat) -> MarkupElement {
        var copy = self
        copy.points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        return copy
    }

    public var handles: [(MarkupHandle, CGPoint)] {
        switch tool {
        case .arrow, .line:
            guard let first = points.first, let last = points.last else { return [] }
            return [(.start, first), (.end, last)] + (isCurved ? [(.bend, points[1])] : [])
        case .text, .counter:
            let bounds = bounds
            return [(.scale, CGPoint(x: bounds.maxX, y: bounds.minY))]
        default:
            return MarkupGeometry.handles(of: bounds, cornersOnly: tool == .image)
        }
    }

    /// The annotation with one handle dragged to `point`. Always worked out from where the drag
    /// began, so nothing drifts however long it goes on.
    public func resized(_ handle: MarkupHandle, to point: CGPoint, constrain: Bool) -> MarkupElement {
        var copy = self
        switch handle {
        case .start, .end:
            guard let first = points.first, let last = points.last else { return self }
            let fixed = handle == .start ? last : first
            let end = constrain ? MarkupGeometry.constrained(from: fixed, to: point, isLine: true) : point
            let ends = handle == .start ? (end, last) : (first, end)
            copy.points = isCurved
                ? [ends.0, Self.carry(points[1], from: (first, last), to: ends), ends.1]
                : [ends.0, ends.1]
        case .bend:
            guard points.count == 3 else { return self }
            copy.points[1] = point
        case .scale:
            let old = bounds
            guard old.width > 0, old.height > 0 else { return self }
            if tool == .counter {
                let reach = max(abs(point.x - old.midX), abs(point.y - old.midY))
                copy.lineWidth = min(max(reach / 3.5, 2), 120)
            } else {
                let factor = max((point.x - old.minX) / old.width, (old.maxY - point.y) / old.height)
                // The size text actually has, which small line widths do not go below.
                let width = min(max(fontSize / 5 * factor, 2.8), 120)
                copy.wrapWidth = wrapWidth.map { $0 * width / (fontSize / 5) }
                copy.lineWidth = width
                let new = copy.bounds
                copy = copy.moved(dx: old.minX - new.minX, dy: old.maxY - new.maxY)
            }
        case .box:
            let old = bounds
            let keepShape = tool == .image || (constrain && old.height > 0)
            let new = MarkupGeometry.resize(old, handle: handle, to: point,
                                            ratio: keepShape && old.height > 0 ? old.width / old.height : nil)
            guard new.width >= 1 || new.height >= 1 else { return self }
            copy.points = points.map {
                CGPoint(x: new.minX + (old.width > 0 ? ($0.x - old.minX) / old.width : 0) * new.width,
                        y: new.minY + (old.height > 0 ? ($0.y - old.minY) / old.height : 0) * new.height)
            }
        }
        return copy
    }

    /// Keeps a curve's bend in the same place relative to its ends while one of them moves.
    private static func carry(_ bend: CGPoint, from old: (CGPoint, CGPoint), to new: (CGPoint, CGPoint)) -> CGPoint {
        let dx = old.1.x - old.0.x, dy = old.1.y - old.0.y
        let length = dx * dx + dy * dy
        guard length > 1 else { return MarkupGeometry.defaultBend(from: new.0, to: new.1) }
        let px = bend.x - old.0.x, py = bend.y - old.0.y
        let along = (px * dx + py * dy) / length, across = (py * dx - px * dy) / length
        let nx = new.1.x - new.0.x, ny = new.1.y - new.0.y
        return CGPoint(x: new.0.x + along * nx - across * ny, y: new.0.y + along * ny + across * nx)
    }

    /// Gives an arrow the number of points its style needs.
    mutating func settlePoints() {
        guard tool == .arrow, let first = points.first, let last = points.last else { return }
        if style.arrow == .curved {
            if points.count != 3 { points = [first, MarkupGeometry.defaultBend(from: first, to: last), last] }
        } else {
            points = [first, last]
        }
    }

    /// Follows the image through a turn, flip, resize or canvas change. Text and counters keep
    /// reading the right way up; only where they sit changes.
    func transformed(by transform: CGAffineTransform, scale: CGFloat) -> MarkupElement {
        var copy = self
        copy.lineWidth = lineWidth * scale
        copy.wrapWidth = wrapWidth.map { $0 * scale }
        if tool == .text {
            let old = bounds
            let center = CGPoint(x: old.midX, y: old.midY).applying(transform)
            let new = copy.bounds
            return copy.moved(dx: center.x - new.midX, dy: center.y - new.midY)
        }
        copy.points = points.map { $0.applying(transform) }
        return copy
    }

    // MARK: - Hit testing

    /// On the annotation itself: the line of an outline, anywhere in something solid.
    func isHit(at point: CGPoint, tolerance: CGFloat) -> Bool {
        let reach = max(tolerance, strokeWidth / 2 + tolerance / 2)
        switch tool {
        case .arrow, .line, .freehand:
            return MarkupGeometry.distance(from: point, toPath: path) <= reach
        case .highlight where isBrush:
            return MarkupGeometry.distance(from: point, toPath: path) <= reach
        case .rectangle:
            let r = rect
            return r.insetBy(dx: -reach, dy: -reach).contains(point)
                && !r.insetBy(dx: min(reach, r.width / 2), dy: min(reach, r.height / 2)).contains(point)
        case .ellipse:
            let r = rect
            guard r.width > 0, r.height > 0 else { return false }
            let radius = hypot((point.x - r.midX) / (r.width / 2), (point.y - r.midY) / (r.height / 2))
            return abs(radius - 1) * min(r.width, r.height) / 2 <= reach
        default:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
    }

    /// Inside an outline. Checked only once nothing was hit properly, so a box drawn around other
    /// annotations does not get in the way of picking them.
    func isEnclosing(_ point: CGPoint) -> Bool {
        (tool == .rectangle || tool == .ellipse) && rect.contains(point)
    }
}
