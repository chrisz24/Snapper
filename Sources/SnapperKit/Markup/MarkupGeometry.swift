import Foundation
import CoreGraphics

/// A grab point on a selected annotation, or on the crop.
public enum MarkupHandle: Hashable, Sendable {
    /// A corner or edge of a box. Each is -1, 0 or 1; y counts up.
    case box(x: Int, y: Int)
    case start, end, bend
    /// Scales text and counters, which have a size but no box of their own.
    case scale
}

/// Where image pixels sit in the editor. Image coordinates count up from the bottom, view
/// coordinates down from the top.
public struct MarkupMapping: Equatable, Sendable {
    /// The whole picture, backdrop included.
    public var canvas: CGRect
    /// The screenshot within it.
    public var content: CGRect
    /// The part of the image the content shows: all of it, or the crop.
    public var visible: CGRect

    public init(canvas: CGRect, content: CGRect, visible: CGRect) {
        self.canvas = canvas
        self.content = content
        self.visible = visible
    }

    /// Points on screen per image pixel.
    public var zoom: CGFloat { visible.width > 0 ? content.width / visible.width : 1 }

    public func imagePoint(_ point: CGPoint) -> CGPoint {
        guard zoom > 0 else { return .zero }
        return CGPoint(x: visible.minX + (point.x - content.minX) / zoom,
                       y: visible.maxY - (point.y - content.minY) / zoom)
    }

    public func viewPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: content.minX + (point.x - visible.minX) * zoom,
                y: content.minY + (visible.maxY - point.y) * zoom)
    }

    public func viewRect(_ rect: CGRect) -> CGRect {
        let origin = viewPoint(CGPoint(x: rect.minX, y: rect.maxY))
        return CGRect(x: origin.x, y: origin.y, width: rect.width * zoom, height: rect.height * zoom)
    }
}

public enum MarkupGeometry {

    public static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// The far end of a drag with Shift held: a square for boxes, the nearest 45° for lines.
    public static func constrained(from start: CGPoint, to end: CGPoint, isLine: Bool) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        if isLine {
            let step = CGFloat.pi / 4
            let angle = (atan2(dy, dx) / step).rounded() * step
            let length = hypot(dx, dy)
            return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
        }
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
    }

    /// `end` moved so the rectangle it makes with `anchor` has the given width-to-height ratio.
    static func withRatio(_ ratio: CGFloat, from anchor: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - anchor.x, dy = end.y - anchor.y
        let width = max(abs(dx), abs(dy) * ratio)
        return CGPoint(x: anchor.x + (dx < 0 ? -width : width),
                       y: anchor.y + (dy < 0 ? -width : width) / ratio)
    }

    /// `rect` with one of its handles dragged to `point`. Dragging past the far side turns it over
    /// rather than letting it go negative.
    public static func resize(_ rect: CGRect, handle: MarkupHandle, to point: CGPoint,
                              ratio: CGFloat? = nil) -> CGRect {
        guard case .box(let x, let y) = handle else { return rect }
        let anchor = self.anchor(of: rect, for: handle)

        if x != 0, y != 0 {
            let end = ratio.map { withRatio($0, from: anchor, to: point) } ?? point
            return self.rect(from: anchor, to: end)
        }
        if x != 0 {
            let width = abs(point.x - anchor.x)
            let height = ratio.map { width / $0 } ?? rect.height
            return CGRect(x: min(point.x, anchor.x), y: rect.midY - height / 2, width: width, height: height)
        }
        let height = abs(point.y - anchor.y)
        let width = ratio.map { height * $0 } ?? rect.width
        return CGRect(x: rect.midX - width / 2, y: min(point.y, anchor.y), width: width, height: height)
    }

    /// The point opposite a handle, which stays put while it is dragged.
    static func anchor(of rect: CGRect, for handle: MarkupHandle) -> CGPoint {
        guard case .box(let x, let y) = handle else { return CGPoint(x: rect.midX, y: rect.midY) }
        return CGPoint(x: x < 0 ? rect.maxX : x > 0 ? rect.minX : rect.midX,
                       y: y < 0 ? rect.maxY : y > 0 ? rect.minY : rect.midY)
    }

    static func handles(of rect: CGRect, cornersOnly: Bool = false) -> [(MarkupHandle, CGPoint)] {
        var result: [(MarkupHandle, CGPoint)] = []
        for x in -1...1 {
            for y in -1...1 where !(x == 0 && y == 0) && !(cornersOnly && x * y == 0) {
                result.append((.box(x: x, y: y),
                               CGPoint(x: rect.midX + CGFloat(x) * rect.width / 2,
                                       y: rect.midY + CGFloat(y) * rect.height / 2)))
            }
        }
        return result
    }

    /// `rect` shrunk towards `anchor` until it fits in `bounds`, keeping its proportions.
    static func fit(_ rect: CGRect, anchor: CGPoint, in bounds: CGRect) -> CGRect {
        var factor: CGFloat = 1
        if rect.minX < bounds.minX { factor = min(factor, (anchor.x - bounds.minX) / (anchor.x - rect.minX)) }
        if rect.maxX > bounds.maxX { factor = min(factor, (bounds.maxX - anchor.x) / (rect.maxX - anchor.x)) }
        if rect.minY < bounds.minY { factor = min(factor, (anchor.y - bounds.minY) / (anchor.y - rect.minY)) }
        if rect.maxY > bounds.maxY { factor = min(factor, (bounds.maxY - anchor.y) / (rect.maxY - anchor.y)) }
        factor = max(0, factor)
        return CGRect(x: anchor.x + (rect.minX - anchor.x) * factor, y: anchor.y + (rect.minY - anchor.y) * factor,
                      width: rect.width * factor, height: rect.height * factor)
    }

    /// The largest centred rectangle of a given ratio inside `rect`.
    public static func largest(ratio: CGFloat, in rect: CGRect) -> CGRect {
        let size = rect.width / rect.height > ratio
            ? CGSize(width: rect.height * ratio, height: rect.height)
            : CGSize(width: rect.width, height: rect.width / ratio)
        return CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        guard length > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }

    static func distance(from p: CGPoint, toPath points: [CGPoint]) -> CGFloat {
        guard points.count > 1 else {
            return points.first.map { hypot(p.x - $0.x, p.y - $0.y) } ?? .infinity
        }
        return zip(points, points.dropFirst()).map { distance(from: p, toSegment: $0, $1) }.min() ?? .infinity
    }

    /// Where a new curved arrow bends: off to one side of the middle.
    static func defaultBend(from a: CGPoint, to b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2 - (b.y - a.y) * 0.18, y: (a.y + b.y) / 2 + (b.x - a.x) * 0.18)
    }

    /// Points along a curve from `a` to `b` passing through `bend` halfway.
    static func curve(from a: CGPoint, through bend: CGPoint, to b: CGPoint, steps: Int = 40) -> [CGPoint] {
        let control = CGPoint(x: 2 * bend.x - (a.x + b.x) / 2, y: 2 * bend.y - (a.y + b.y) / 2)
        return (0...steps).map { step in
            let t = CGFloat(step) / CGFloat(steps), u = 1 - t
            return CGPoint(x: u * u * a.x + 2 * u * t * control.x + t * t * b.x,
                           y: u * u * a.y + 2 * u * t * control.y + t * t * b.y)
        }
    }

    /// A hand-drawn path with the jitter taken out: each point is averaged with its neighbours, then
    /// the stroke curves through the midpoints instead of turning a corner at every sample.
    static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            path.addLine(to: last)
            return path
        }
        var eased = points
        for i in 1..<(points.count - 1) {
            eased[i] = CGPoint(x: (points[i - 1].x + 2 * points[i].x + points[i + 1].x) / 4,
                               y: (points[i - 1].y + 2 * points[i].y + points[i + 1].y) / 4)
        }
        for i in 1..<(eased.count - 1) {
            let middle = CGPoint(x: (eased[i].x + eased[i + 1].x) / 2, y: (eased[i].y + eased[i + 1].y) / 2)
            path.addQuadCurve(to: middle, control: eased[i])
        }
        path.addLine(to: last)
        return path
    }

    /// The highlight for a drag across text: whole words, as tall as their line. Nil when the drag
    /// did not start on a line. `lines` holds each line's word boxes.
    public static func highlight(from start: CGPoint, to end: CGPoint, lines: [[CGRect]]) -> CGRect? {
        for words in lines {
            let line = words.reduce(CGRect.null) { $0.union($1) }
            guard !line.isNull, line.insetBy(dx: -line.height * 0.5, dy: -line.height * 0.25).contains(start)
            else { continue }
            let low = min(start.x, end.x), high = max(start.x, end.x)
            let covered = words.filter { $0.maxX >= low && $0.minX <= high }
            guard !covered.isEmpty else { return nil }
            let span = covered.reduce(CGRect.null) { $0.union($1) }
            return CGRect(x: span.minX, y: line.minY, width: span.width, height: line.height)
                .insetBy(dx: -line.height * 0.12, dy: -line.height * 0.08)
        }
        return nil
    }
}
