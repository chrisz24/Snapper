import Foundation
import CoreGraphics
import AppKit

/// The tools in the palette, in the order it shows them — and what each annotation is.
public enum MarkupTool: String, CaseIterable, Identifiable, Sendable {
    /// Picks up what is already there, to move, resize, restyle or delete it.
    case select
    case crop, arrow, line, rectangle, filledRectangle, ellipse, freehand, highlight, text, counter
    case redact, spotlight
    /// Places the shape you last drew, by clicking rather than dragging. Not a shape itself — it
    /// stands in for one, so what it commits is always a real arrow, box, ellipse and so on.
    case place
    /// Another picture added to the capture. Put there by dropping, pasting or choosing a file, so it
    /// is never the tool in hand.
    case image

    public var id: String { rawValue }

    public static var palette: [MarkupTool] { allCases.filter { $0 != .image } }

    public var title: String {
        switch self {
        case .select: "Select"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .filledRectangle: "Filled Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .freehand: "Pencil"
        case .highlight: "Highlight"
        case .redact: "Redact"
        case .spotlight: "Spotlight"
        case .text: "Text"
        case .counter: "Counter"
        case .crop: "Crop"
        case .place: "Place"
        case .image: "Image"
        }
    }

    public var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .filledRectangle: "rectangle.fill"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .freehand: "pencil.tip"
        case .highlight: "highlighter"
        case .redact: "eye.slash"
        case .spotlight: "flashlight.on.fill"
        case .text: "textformat"
        case .counter: "1.circle"
        case .crop: "crop"
        case .place: "cursorarrow.click"
        case .image: "photo"
        }
    }

    /// The key that picks the tool, with no modifiers.
    public var key: Character? {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .rectangle: "r"
        case .filledRectangle: "f"
        case .ellipse: "o"
        case .line: "l"
        case .freehand: "p"
        case .highlight: "h"
        case .redact: "b"
        case .spotlight: "s"
        case .text: "t"
        case .counter: "n"
        case .crop: "c"
        case .place: "d"
        case .image: nil
        }
    }

    /// Tools defined by a start and end point rather than a free path or a single spot.
    var isDragDefined: Bool {
        switch self {
        case .select, .freehand, .text, .counter, .image: false
        default: true
        }
    }

    /// Whether the annotation is drawn in a colour of the user's choosing.
    var usesColor: Bool { ![.select, .crop, .redact, .spotlight, .image].contains(self) }
    var usesSize: Bool { usesColor && self != .filledRectangle }
    var usesShadow: Bool { usesColor && self != .highlight }

    /// True for the stand-in tool, which draws whatever shape was last used rather than one of its
    /// own. Nothing is ever committed as `.place`; it resolves to a real shape first.
    public var placesLastShape: Bool { self == .place }

    /// "an arrow", "a rectangle" — so the interface can name a shape mid-sentence without a
    /// hand-written special case per tool.
    public var titleWithArticle: String {
        let name = title.lowercased()
        let article = "aeiou".contains(name.first ?? "x") ? "an" : "a"
        return "\(article) \(name)"
    }

    /// The shapes `.place` is allowed to stand in for — the ones defined by two points, which is
    /// what clicking a start and an end can express.
    public static var placeableShapes: [MarkupTool] {
        allCases.filter { $0.supportsClickAnchor && !$0.placesLastShape }
    }

    /// Tools that can be placed by clicking a start point and then clicking an end point, instead
    /// of holding the button down. Crop is excluded on purpose: its preview and its committed value
    /// are the same piece of state, so a half-placed crop would be indistinguishable from a real one.
    public var supportsClickAnchor: Bool { isDragDefined && self != .crop }
}

/// Codable colour, so markup state can be persisted later without dragging NSColor along.
public struct MarkupColor: Equatable, Codable, Sendable {
    public var red: Double, green: Double, blue: Double, alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    public static let red = MarkupColor(red: 1, green: 0.23, blue: 0.19)
    public static let yellow = MarkupColor(red: 1, green: 0.8, blue: 0)
    public static let green = MarkupColor(red: 0.2, green: 0.78, blue: 0.35)
    public static let blue = MarkupColor(red: 0, green: 0.48, blue: 1)
    public static let black = MarkupColor(red: 0, green: 0, blue: 0)
    public static let white = MarkupColor(red: 1, green: 1, blue: 1)

    public static let orange = MarkupColor(red: 1, green: 0.58, blue: 0)
    public static let pink = MarkupColor(red: 1, green: 0.18, blue: 0.58)
    public static let purple = MarkupColor(red: 0.55, green: 0.32, blue: 0.95)

    public static let palette: [MarkupColor] = [
        .red, .orange, .yellow, .green, .blue, .purple, .pink, .black, .white,
    ]

    public init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? .black
        self.init(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: c.alphaComponent)
    }

    /// Black or white, whichever can be read on top of this colour.
    var readable: MarkupColor { 0.299 * red + 0.587 * green + 0.114 * blue > 0.62 ? .black : .white }
}


/// The modifier keys that change what a click or drag does.
public struct MarkupModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = MarkupModifiers(rawValue: 1)
    public static let option = MarkupModifiers(rawValue: 2)
    public static let command = MarkupModifiers(rawValue: 4)
    public static let control = MarkupModifiers(rawValue: 8)

    public init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.control) { insert(.control) }
    }
}

@MainActor
public final class MarkupModel: ObservableObject {
    @Published public var elements: [MarkupElement] = []
    @Published public var tool: MarkupTool = .arrow {
        didSet {
            // A half-placed shape belongs to the tool that started it.
            guard tool != oldValue else { return }
            cancelAnchor()
            // Picking another tool is moving on from the text box as surely as clicking away is.
            commitPendingText()
            selectedID = nil
            detectTextIfNeeded()
        }
    }

    // What the next annotation will look like.
    @Published public var color: MarkupColor = .red
    /// Kept apart from `color`: a highlighter in the red used for arrows is no highlighter at all.
    @Published public var highlightColor: MarkupColor = .yellow
    @Published public var lineWidth: CGFloat = 4
    @Published public var style = MarkupStyle() { didSet { detectTextIfNeeded() } }

    @Published public var inProgress: MarkupElement?
    @Published public var cropRect: CGRect?
    /// A crop being dragged out, shown as the marquee until the drag ends. Kept apart from
    /// `cropRect` so the whole drag lands as one undo step, and so a click that wobbles a pixel
    /// or two cannot wipe out the crop already in place on its way to being discarded.
    @Published public var pendingCrop: CGRect?
    @Published public private(set) var cropRatio: MarkupBackground.Ratio = .auto
    /// The shape `.place` stands in for: whatever was last drawn with a real shape tool.
    @Published public var lastShape: MarkupTool = .arrow
    /// Where a click-placed shape starts, while it waits for the click that finishes it.
    @Published public var anchor: CGPoint?
    /// Set while a text element is being typed.
    @Published public var pendingTextOrigin: CGPoint?
    @Published public var pendingText: String = ""
    /// The annotation the text box will become: a new one, or the one being edited again.
    @Published private var pendingTemplate: MarkupElement?

    @Published public private(set) var selectedID: UUID?
    /// What the first counter counts from.
    @Published public private(set) var counterStart = 1

    @Published public private(set) var background: MarkupBackground?
    /// The background last in use, so reopening the panel carries on from it.
    @Published public var lastBackground = MarkupBackground()
    @Published public var backgroundPresets: [MarkupBackground.Preset] = []
    @Published public var showsBackgroundPanel = false

    /// 1 fits the picture to the window.
    @Published public private(set) var zoom: CGFloat = 1
    @Published public private(set) var pan: CGSize = .zero
    /// The canvas's size and where the pointer is over it, so a zoom can centre on the pointer.
    public var viewSize: CGSize = .zero
    public var pointer: CGPoint?
    /// Space is down, which turns a drag into moving the view around.
    @Published public var isPanning = false

    /// The image under the annotations. Changes only when the canvas itself does: a turn, a flip,
    /// a resize, or room made for another picture.
    @Published public private(set) var base: CGImage
    private let original: CGImage
    public let scale: CGFloat

    /// Everything undo steps back through. The crop is part of it: with the shapes alone, ⌘Z
    /// skipped straight past a crop, and undoing Clear brought the shapes back but not the crop.
    private struct Snapshot {
        var base: CGImage
        var elements: [MarkupElement]
        var cropRect: CGRect?
        var background: MarkupBackground?
        var counterStart: Int
    }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    /// What the last undo step was for, when more of the same should join it: a slider dragged
    /// through fifty values is one change, not fifty.
    private var coalescing: String?

    public init(base: CGImage, scale: CGFloat) {
        self.base = base
        self.original = base
        self.scale = scale
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var imageSize: CGSize {
        CGSize(width: base.width, height: base.height)
    }

    private var imageRect: CGRect { CGRect(origin: .zero, size: imageSize) }

    /// The shape actually being drawn. `.place` is a stand-in and resolves to `lastShape`; every
    /// other tool is itself. Everything that draws or commits goes through this, so no element is
    /// ever created carrying `.place`.
    public var effectiveTool: MarkupTool {
        tool.placesLastShape ? lastShape : tool
    }

    /// Anything worth carrying back to the capture. Text still in its box counts: it is on screen,
    /// and leaving it out meant closing before pressing Return quietly dropped it.
    public var hasEdits: Bool {
        !elements.isEmpty || cropRect != nil || background != nil || base !== original || pendingTextElement != nil
    }

    // MARK: - Preferences

    public var preferences: MarkupPreferences {
        get {
            var preferences = MarkupPreferences()
            preferences.style = style
            preferences.color = color
            preferences.highlightColor = highlightColor
            preferences.size = lineWidth / max(scale, 0.1)
            preferences.background = lastBackground
            preferences.presets = backgroundPresets
            return preferences
        }
        set {
            style = newValue.style
            color = newValue.color
            highlightColor = newValue.highlightColor
            lineWidth = newValue.size * scale
            lastBackground = newValue.background
            backgroundPresets = newValue.presets
        }
    }

    // MARK: - What the toolbar shows and changes

    public var selected: MarkupElement? { elements.first { $0.id == selectedID } }

    /// The annotation the toolbar is about: the text being typed or the one selected. Nil when it is
    /// about the next one to be drawn.
    private var subject: MarkupElement? { pendingTemplate ?? selected }

    public var shownTool: MarkupTool { subject?.tool ?? effectiveTool }
    public var shownColor: MarkupColor {
        subject?.color ?? (effectiveTool == .highlight ? highlightColor : color)
    }
    public var shownLineWidth: CGFloat { subject?.lineWidth ?? lineWidth }
    public var shownStyle: MarkupStyle { subject?.style ?? style }

    public func setColor(_ new: MarkupColor) {
        let isHighlight = shownTool == .highlight
        change("color", element: { $0.color = new }) {
            if isHighlight { highlightColor = new } else { color = new }
        }
    }

    public func setLineWidth(_ new: CGFloat) {
        change("size", element: { $0.lineWidth = new }) { lineWidth = new }
    }

    public func setStyle(_ edit: (inout MarkupStyle) -> Void) {
        change("style", element: {
            edit(&$0.style)
            $0.settlePoints()
        }) { edit(&style) }
    }

    /// Applies a toolbar change to whatever the toolbar is about. Restyling something already drawn
    /// leaves the settings for the next annotation alone.
    private func change(_ name: String, element edit: (inout MarkupElement) -> Void, defaults: () -> Void) {
        if var template = pendingTemplate {
            edit(&template)
            pendingTemplate = template
            if !elements.contains(where: { $0.id == template.id }) { defaults() }
        } else if let index = elements.firstIndex(where: { $0.id == selectedID }) {
            var element = elements[index]
            edit(&element)
            guard element != elements[index] else { return }
            pushUndo(coalescing: "\(name) \(element.id)")
            elements[index] = element
        } else {
            defaults()
        }
    }

    // MARK: - Text

    /// What the text box holds, as the annotation it would become; nil while it holds nothing
    /// that would show.
    public var pendingTextElement: MarkupElement? {
        guard pendingTextOrigin != nil, var element = pendingTemplate,
              !pendingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        element.text = pendingText
        return element
    }

    /// The same, but there even while the box is empty, for laying the box out.
    var textBoxElement: MarkupElement? {
        guard pendingTextOrigin != nil, var element = pendingTemplate else { return nil }
        element.text = pendingText
        return element
    }

    /// Opens a text box at `point`. Whatever the last one held is kept rather than thrown away:
    /// clicking somewhere else is how people finish typing as often as pressing Return is.
    public func beginText(at point: CGPoint) {
        commitPendingText()
        selectedID = nil
        var element = MarkupElement(tool: .text, points: [point], color: color,
                                    lineWidth: lineWidth, style: style)
        // Wraps at the edge of the picture, unless it starts so close that nothing would fit.
        element.wrapWidth = max(visibleRect.maxX - point.x - element.fontSize * 0.5, element.fontSize * 8)
        pendingTemplate = element
        pendingTextOrigin = point
    }

    /// Opens the text box on text that is already there.
    public func editText(_ element: MarkupElement) {
        guard element.tool == .text, let origin = element.points.first else { return }
        commitPendingText()
        selectedID = nil
        pendingTemplate = element
        pendingText = element.text
        pendingTextOrigin = origin
    }

    /// Turns the text box's contents into an annotation, if there are any, and closes the box.
    /// Text being edited is changed in place; emptied, it is removed.
    public func commitPendingText() {
        guard pendingTextOrigin != nil else { return }
        let element = pendingTextElement
        let editing = elements.firstIndex { $0.id == pendingTemplate?.id }
        pendingTextOrigin = nil
        pendingTemplate = nil
        pendingText = ""

        if let editing {
            guard element != elements[editing] else { return }
            pushUndo()
            if let element { elements[editing] = element } else { elements.remove(at: editing) }
        } else if let element {
            commit(element)
        }
    }

    // MARK: - Drawing

    private func makeElement(_ shape: MarkupTool, from start: CGPoint, to end: CGPoint,
                             modifiers: MarkupModifiers = []) -> MarkupElement {
        var end = end
        if modifiers.contains(.shift) {
            end = MarkupGeometry.constrained(from: start, to: end, isLine: shape == .arrow || shape == .line)
        }
        var element = MarkupElement(tool: shape, points: [start, end],
                                    color: shape == .highlight ? highlightColor : color,
                                    lineWidth: lineWidth, style: style)
        if shape == .highlight, style.highlight == .smart, !modifiers.contains(.command),
           let snapped = MarkupGeometry.highlight(from: start, to: end, lines: textLines) {
            element.points = [CGPoint(x: snapped.minX, y: snapped.minY), CGPoint(x: snapped.maxX, y: snapped.maxY)]
        }
        element.settlePoints()
        return element
    }

    /// Click once to fix where the shape starts, move, then click again to finish it — for placing
    /// an arrow's tail exactly without holding the button down. Dragging still works as before.
    public func handleClick(at point: CGPoint, modifiers: MarkupModifiers = []) {
        guard tool.supportsClickAnchor else { return }
        let shape = effectiveTool

        guard let start = anchor else {
            anchor = point
            inProgress = makeElement(shape, from: point, to: point, modifiers: modifiers)
            return
        }

        guard max(abs(point.x - start.x), abs(point.y - start.y)) >= 3 else {
            // Clicking the same spot again means "never mind", rather than committing a shape too
            // small to see or to select afterwards.
            cancelAnchor()
            return
        }
        commit(makeElement(shape, from: start, to: point, modifiers: modifiers))
        anchor = nil
    }

    /// Follows the pointer between the two clicks, so the shape is previewed before it is placed.
    public func moveAnchoredEnd(to point: CGPoint, modifiers: MarkupModifiers = []) {
        guard let anchor, tool.supportsClickAnchor else { return }
        inProgress = makeElement(effectiveTool, from: anchor, to: point, modifiers: modifiers)
    }

    public func cancelAnchor() {
        guard anchor != nil else { return }
        anchor = nil
        inProgress = nil
    }

    public func commit(_ element: MarkupElement) {
        pushUndo()
        elements.append(element)
        inProgress = nil
        // Recorded from the element rather than from `tool`, so a shape drawn *through* `.place`
        // keeps the memory pointing at a real shape instead of at the stand-in.
        if MarkupTool.placeableShapes.contains(element.tool) {
            lastShape = element.tool
        }
    }

    // MARK: - Clicks

    /// A click on the picture, whatever the tool. `tolerance` is how near counts, in image pixels.
    public func click(at point: CGPoint, tolerance: CGFloat, isDouble: Bool = false,
                      modifiers: MarkupModifiers = []) {
        let hit = element(at: point, tolerance: tolerance)
        // ⌘ picks things up with any tool in hand, saving the trip to Select and back.
        if tool == .select || (modifiers.contains(.command) && hit != nil && tool != .crop) {
            commitPendingText()
            cancelAnchor()
            selectedID = hit?.id
            if isDouble, let hit { editText(hit) }
            return
        }
        selectedID = nil
        switch tool {
        case .text:
            if let hit, hit.tool == .text {
                editText(hit)
            } else {
                // The click is where the middle of the line goes, not its bottom edge.
                beginText(at: CGPoint(x: point.x, y: point.y - max(14, lineWidth * 5) * 0.6))
            }
        case .counter:
            commit(makeCounter(at: point))
        default:
            handleClick(at: point, modifiers: modifiers)
        }
    }

    private func makeCounter(at point: CGPoint) -> MarkupElement {
        MarkupElement(tool: .counter, points: [point], color: color, lineWidth: lineWidth, style: style)
    }

    /// The topmost annotation at a point, in the order they are drawn.
    public func element(at point: CGPoint, tolerance: CGFloat) -> MarkupElement? {
        func layer(_ tool: MarkupTool) -> Int {
            switch tool {
            case .counter: 3
            case .redact, .spotlight: 1
            case .image: 0
            default: 2
            }
        }
        let topDown = elements.enumerated()
            .sorted { (layer($0.element.tool), $0.offset) > (layer($1.element.tool), $1.offset) }
            .map(\.element)
        let onTop = topDown.filter { $0.tool != .image }
        return onTop.first { $0.isHit(at: point, tolerance: tolerance) }
            ?? onTop.first { $0.isEnclosing(point) }
            ?? topDown.first { $0.tool == .image && $0.isHit(at: point, tolerance: 0) }
    }

    // MARK: - Drags

    private enum Drag {
        case drawing(from: CGPoint)
        case moving(MarkupElement, from: CGPoint)
        case resizing(MarkupElement, MarkupHandle)
        case newCrop(from: CGPoint)
        case movingCrop(CGRect, from: CGPoint)
        case resizingCrop(CGRect, MarkupHandle)
    }
    private var drag: Drag?
    /// Set once the drag has changed an existing annotation, so a drag is one undo step and one that
    /// goes nowhere is none.
    private var dragPushedUndo = false

    public func beginDrag(at start: CGPoint, tolerance: CGFloat, modifiers: MarkupModifiers = []) {
        drag = nil
        dragPushedUndo = false
        inProgress = nil
        cancelAnchor()

        func grabbed(_ handles: [(MarkupHandle, CGPoint)]) -> MarkupHandle? {
            handles.map { ($0.0, hypot($0.1.x - start.x, $0.1.y - start.y)) }
                .filter { $0.1 <= tolerance * 1.5 }
                .min { $0.1 < $1.1 }?.0
        }

        if tool == .crop {
            if let crop = cropRect {
                if let handle = grabbed(MarkupGeometry.handles(of: crop)) {
                    drag = .resizingCrop(crop, handle)
                    return
                }
                // A crop of everything has nowhere to move to, so a drag in it starts a new one.
                if crop.contains(start), crop != imageRect {
                    drag = .movingCrop(crop, from: start)
                    return
                }
            }
            drag = .newCrop(from: clamped(start))
            return
        }

        if let selected, let handle = grabbed(selected.handles) {
            drag = .resizing(selected, handle)
            return
        }
        let hit = element(at: start, tolerance: tolerance)
        if tool == .select || (modifiers.contains(.command) && hit != nil) {
            commitPendingText()
            // Something selected can be dragged by any part of it, even one lying under another.
            let target = selected.flatMap { $0.isHit(at: start, tolerance: tolerance) ? $0 : nil } ?? hit
            selectedID = target?.id
            guard let target else { return }
            if modifiers.contains(.option) {
                // ⌥-drag leaves the original where it is and moves a copy.
                var copy = target
                copy.id = UUID()
                pushUndo()
                dragPushedUndo = true
                elements.append(copy)
                selectedID = copy.id
                drag = .moving(copy, from: start)
            } else {
                drag = .moving(target, from: start)
            }
            return
        }
        guard tool != .text else { return }
        selectedID = nil
        drag = .drawing(from: start)
    }

    /// - Parameter snap: how near an edge of the image a crop has to come to land on it.
    public func continueDrag(to point: CGPoint, snap: CGFloat = 0, modifiers: MarkupModifiers = []) {
        guard let drag else { return }
        switch drag {
        case .drawing(let start):
            draw(from: start, to: point, modifiers: modifiers)

        case .moving(let element, let start):
            var dx = point.x - start.x, dy = point.y - start.y
            if modifiers.contains(.shift) {
                if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 }
            }
            replaceDragged(element.moved(dx: dx, dy: dy))

        case .resizing(let element, let handle):
            replaceDragged(element.resized(handle, to: point, constrain: modifiers.contains(.shift)))

        case .newCrop(let start):
            dragCrop(from: start, to: snapped(point, within: snap), square: modifiers.contains(.shift))

        case .movingCrop(let crop, let start):
            var moved = crop.offsetBy(dx: point.x - start.x, dy: point.y - start.y)
            moved.origin.x = min(max(moved.minX, 0), imageSize.width - moved.width)
            moved.origin.y = min(max(moved.minY, 0), imageSize.height - moved.height)
            pendingCrop = moved

        case .resizingCrop(let crop, let handle):
            let resized = MarkupGeometry.resize(crop, handle: handle, to: snapped(point, within: snap),
                                                ratio: modifiers.contains(.shift) ? 1 : cropRatio.value)
            pendingCrop = MarkupGeometry.fit(resized, anchor: MarkupGeometry.anchor(of: crop, for: handle),
                                             in: imageRect)
        }
    }

    public func endDrag() {
        defer { drag = nil }
        switch drag {
        case .newCrop, .movingCrop, .resizingCrop:
            endCropDrag()
        case .drawing:
            guard let element = inProgress else { return }
            let isDegenerate = element.tool.isDragDefined && !element.isBrush
                && element.rect.width < 3 && element.rect.height < 3
            if isDegenerate {
                inProgress = nil
            } else {
                commit(element)
            }
        case .moving, .resizing, nil:
            break
        }
    }

    private func draw(from start: CGPoint, to point: CGPoint, modifiers: MarkupModifiers) {
        let shape = effectiveTool
        if shape == .counter {
            inProgress = makeCounter(at: point)
            return
        }
        var element = makeElement(shape, from: start, to: point, modifiers: modifiers)
        if element.isBrush, !modifiers.contains(.shift) {
            element.points = (inProgress?.points ?? [start]) + [point]
        }
        inProgress = element
    }

    private func replaceDragged(_ element: MarkupElement) {
        guard let index = elements.firstIndex(where: { $0.id == element.id }), elements[index] != element else { return }
        if !dragPushedUndo {
            pushUndo()
            dragPushedUndo = true
        }
        elements[index] = element
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), imageSize.width), y: min(max(point.y, 0), imageSize.height))
    }

    private func snapped(_ point: CGPoint, within distance: CGFloat) -> CGPoint {
        var result = clamped(point)
        if result.x < distance { result.x = 0 }
        if result.y < distance { result.y = 0 }
        if imageSize.width - result.x < distance { result.x = imageSize.width }
        if imageSize.height - result.y < distance { result.y = imageSize.height }
        return result
    }

    // MARK: - Selection

    public func select(_ id: UUID?) { selectedID = id }

    public func deleteSelected() {
        guard let selectedID else { return }
        pushUndo()
        elements.removeAll { $0.id == selectedID }
        self.selectedID = nil
    }

    public func duplicateSelected() {
        guard var copy = selected else { return }
        let offset = 12 * scale
        copy.id = UUID()
        pushUndo()
        elements.append(copy.moved(dx: offset, dy: -offset))
        selectedID = copy.id
    }

    public func reorderSelected(toFront: Bool) {
        guard let index = elements.firstIndex(where: { $0.id == selectedID }),
              index != (toFront ? elements.count - 1 : 0) else { return }
        pushUndo()
        let element = elements.remove(at: index)
        elements.insert(element, at: toFront ? elements.count : 0)
    }

    public func nudgeSelected(dx: CGFloat, dy: CGFloat) {
        guard let index = elements.firstIndex(where: { $0.id == selectedID }) else { return }
        pushUndo(coalescing: "nudge \(elements[index].id)")
        elements[index] = elements[index].moved(dx: dx, dy: dy)
    }

    public func setCounterStart(_ value: Int) {
        guard value != counterStart, (0...999).contains(value) else { return }
        pushUndo(coalescing: "counter start")
        counterStart = value
    }

    // MARK: - Crop

    public func setCrop(_ rect: CGRect?) {
        pushUndo()
        cropRect = rect
    }

    /// What the crop marquee shows: the crop being dragged out, or else the one in place.
    public var displayedCrop: CGRect? { pendingCrop ?? cropRect }

    /// Follows a crop drag. Nothing changes for real until `endCropDrag`.
    public func dragCrop(from start: CGPoint, to end: CGPoint, square: Bool = false) {
        guard let ratio = square ? 1 : cropRatio.value else {
            pendingCrop = MarkupGeometry.rect(from: start, to: end)
            return
        }
        let shaped = MarkupGeometry.rect(from: start, to: MarkupGeometry.withRatio(ratio, from: start, to: end))
        pendingCrop = MarkupGeometry.fit(shaped, anchor: start, in: imageRect)
    }

    /// Applies the dragged-out crop as a single undoable step. One too thin to mean anything is a
    /// slip of the pointer, so it is dropped and the crop already in place stays as it was.
    public func endCropDrag() {
        guard let rect = pendingCrop else { return }
        pendingCrop = nil
        guard rect.width > 4, rect.height > 4, rect != cropRect else { return }
        setCrop(rect)
    }

    /// Holds crops to a shape, starting with the one in place — or the whole image, so choosing a
    /// shape is enough on its own.
    public func setCropRatio(_ ratio: MarkupBackground.Ratio) {
        cropRatio = ratio
        guard let value = ratio.value else { return }
        setCrop(MarkupGeometry.largest(ratio: value, in: cropRect ?? imageRect))
    }

    /// Crops so the empty margin around what is in the picture is the same on every side. Returns
    /// false when there is nothing to even out.
    @discardableResult
    public func autoBalance() -> Bool {
        let visible = visibleRect
        guard let shown = MarkupRenderer.crop(underlay, to: visible),
              let balanced = MarkupRenderer.balancedRect(of: shown) else { return false }
        setCrop(balanced.offsetBy(dx: visible.minX, dy: visible.minY))
        return true
    }

    // MARK: - Canvas

    public enum Turn: Sendable { case left, right, flipHorizontal, flipVertical }

    public func turn(_ turn: Turn) {
        commitPendingText()
        guard let turned = MarkupRenderer.turned(base, turn) else { return }
        let transform = MarkupRenderer.transform(for: turn, size: imageSize)
        pushUndo()
        replaceBase(with: turned, transform: transform)
        for index in elements.indices {
            guard let image = elements[index].picture?.image,
                  let turned = MarkupRenderer.turned(image, turn) else { continue }
            elements[index].picture = MarkupPicture(turned)
        }
    }

    /// Changes the resolution so the visible picture ends up `width` pixels across.
    public func resize(toWidth width: CGFloat) {
        commitPendingText()
        let factor = width / visibleRect.width
        let size = CGSize(width: (imageSize.width * factor).rounded(), height: (imageSize.height * factor).rounded())
        guard factor > 0, abs(factor - 1) > 0.0005, size.width >= 1, size.height >= 1,
              max(size.width, size.height) <= 20_000,
              let context = MarkupRenderer.makeContext(size: size) else { return }
        context.interpolationQuality = .high
        context.draw(base, in: CGRect(origin: .zero, size: size))
        guard let resized = context.makeImage() else { return }
        pushUndo()
        replaceBase(with: resized,
                    transform: CGAffineTransform(scaleX: size.width / imageSize.width, y: size.height / imageSize.height),
                    scale: factor)
    }

    public enum Placement: Sendable { case onTop, left, right, above, below }

    /// Adds another picture: on top of this one, or beside it with the canvas grown to fit.
    public func insert(_ image: CGImage, _ placement: Placement, at point: CGPoint? = nil) {
        commitPendingText()
        let size = CGSize(width: image.width, height: image.height)
        guard size.width > 0, size.height > 0 else { return }
        var rect = CGRect(origin: .zero, size: size)
        let visible = visibleRect

        if placement == .onTop {
            let factor = min(1, visible.width * 0.6 / size.width, visible.height * 0.6 / size.height)
            rect.size = CGSize(width: size.width * factor, height: size.height * factor)
            let center = point ?? CGPoint(x: visible.midX, y: visible.midY)
            rect.origin = CGPoint(x: center.x - rect.width / 2, y: center.y - rect.height / 2)
            pushUndo()
        } else {
            // Grown around what is showing. A crop becomes the new edge of the picture: the new one
            // belongs next to that, not next to what was cropped away.
            let beside = placement == .left || placement == .right
            let canvas = beside
                ? CGSize(width: visible.width + size.width, height: max(visible.height, size.height))
                : CGSize(width: max(visible.width, size.width), height: visible.height + size.height)
            // Lined up along the top, or down the left.
            var old = CGPoint(x: 0, y: canvas.height - visible.height)
            rect.origin = CGPoint(x: 0, y: canvas.height - size.height)
            switch placement {
            case .left: old.x = size.width
            case .right: rect.origin.x = visible.width
            case .above: old.y = 0
            case .below: rect.origin.y = 0
            case .onTop: break
            }
            guard let shown = MarkupRenderer.crop(base, to: visible),
                  let context = MarkupRenderer.makeContext(size: canvas) else { return }
            context.setFillColor(MarkupRenderer.cornerColor(of: shown))
            context.fill(CGRect(origin: .zero, size: canvas))
            // Replaces the fill rather than covering it, so transparent margins stay transparent.
            context.setBlendMode(.copy)
            context.draw(shown, in: CGRect(origin: old, size: visible.size))
            guard let grown = context.makeImage() else { return }
            pushUndo()
            cropRect = nil
            replaceBase(with: grown, transform: CGAffineTransform(translationX: old.x - visible.minX,
                                                                  y: old.y - visible.minY))
        }

        let element = MarkupElement(
            tool: .image,
            points: [rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)],
            color: color, lineWidth: lineWidth, picture: MarkupPicture(image))
        elements.append(element)
        tool = .select
        selectedID = element.id
    }

    private func replaceBase(with new: CGImage, transform: CGAffineTransform, scale: CGFloat = 1) {
        base = new
        elements = elements.map { $0.transformed(by: transform, scale: scale) }
        cropRect = cropRect?.applying(transform)
        textLines = []
        detectTextIfNeeded()
    }

    // MARK: - Background

    public func setBackground(_ new: MarkupBackground?) {
        guard new != background else { return }
        pushUndo(coalescing: "background")
        background = new
        if let new { lastBackground = new }
    }

    /// Opening the panel puts the last background on, since that is what it was opened for; None is
    /// the first thing in it.
    public func toggleBackgroundPanel() {
        showsBackgroundPanel.toggle()
        guard showsBackgroundPanel else { return }
        if tool == .crop { tool = .select }
        if background == nil { setBackground(lastBackground) }
    }

    // MARK: - Text under the highlighter

    /// Word boxes, line by line, for the highlighter to snap to. Empty until they have been found.
    @Published public var textLines: [[CGRect]] = []
    private var searchedForText: CGImage?

    private func detectTextIfNeeded() {
        guard effectiveTool == .highlight, style.highlight == .smart, searchedForText !== base else { return }
        searchedForText = base
        let picture = MarkupPicture(base)
        Task { [weak self] in
            let lines = await Task.detached(priority: .userInitiated) {
                TextRecognizer.wordBoxes(in: picture.image)
            }.value
            // The canvas may have been turned or resized while this was looking.
            guard let self, self.base === picture.image else { return }
            self.textLines = lines
        }
    }

    // MARK: - Rendering

    /// The part of the image on show. The crop tool works on the whole image; everything else sees
    /// the picture as it will come out.
    public var visibleRect: CGRect { tool == .crop ? imageRect : croppedRect }

    private var croppedRect: CGRect {
        guard let cropRect else { return imageRect }
        let rect = cropRect.intersection(imageRect).integral
        return rect.width > 1 && rect.height > 1 ? rect : imageRect
    }

    /// The backdrop is left out while cropping, which is about the screenshot itself.
    public var shownBackground: MarkupBackground? { tool == .crop ? nil : background }

    /// Everything the picture on screen depends on.
    struct RenderKey: Equatable {
        var base: MarkupPicture
        var elements: [MarkupElement]
        var inProgress: MarkupElement?
        var visible: CGRect
        var background: MarkupBackground?
        var counterStart: Int
    }

    var renderKey: RenderKey {
        // Text being edited again is shown by its text box, not twice.
        RenderKey(base: MarkupPicture(base), elements: elements.filter { $0.id != pendingTemplate?.id },
                  inProgress: inProgress, visible: visibleRect, background: shownBackground,
                  counterStart: counterStart)
    }

    /// The live picture, without its backdrop.
    func renderForDisplay() -> CGImage? {
        let key = renderKey
        return render(key.elements, inProgress: key.inProgress, crop: key.visible)
    }

    /// The image with every annotation drawn in and the crop applied — text not yet confirmed with
    /// Return included, so Copy, Save… and closing all keep what the user can see they typed.
    public func flattened() -> CGImage? {
        var all = elements
        if let typed = pendingTextElement {
            if let index = all.firstIndex(where: { $0.id == typed.id }) { all[index] = typed } else { all.append(typed) }
        }
        guard let image = render(all, inProgress: nil, crop: croppedRect) else { return nil }
        return background.map { $0.compose(image, scale: scale) } ?? image
    }

    private func render(_ elements: [MarkupElement], inProgress: MarkupElement?, crop: CGRect) -> CGImage? {
        let underlay = underlay
        return MarkupRenderer.render(
            base: base, elements: elements, inProgress: inProgress,
            cropRect: crop == imageRect ? nil : crop, pixelated: nil,
            redacted: { [self] style in obscured(underlay, style) }, counterStart: counterStart)
    }

    private struct Obscured: Hashable { var style: MarkupStyle.Redaction; var level: Int }
    private var obscuredCache: [Obscured: CGImage] = [:]
    private var obscuredSource: CGImage?

    /// An obscured copy of the picture, for drawing redactions. Kept until the picture changes, so
    /// what a redaction shows does not shift about while something else is being drawn.
    private func obscured(_ source: CGImage, _ style: MarkupStyle) -> CGImage? {
        if obscuredSource !== source {
            obscuredSource = source
            obscuredCache = [:]
        }
        let key = Obscured(style: style.redaction, level: style.redactionLevel)
        if let cached = obscuredCache[key] { return cached }
        let image = MarkupRenderer.obscure(source, style: key.style, level: key.level)
        obscuredCache[key] = image
        return image
    }

    private var underlayCache: (base: CGImage, pictures: [MarkupElement], image: CGImage)?

    /// The base with any added pictures on it: everything a redaction may have to hide.
    private var underlay: CGImage {
        let pictures = elements.filter { $0.tool == .image }
        guard !pictures.isEmpty else { return base }
        if let cache = underlayCache, cache.base === base, cache.pictures == pictures { return cache.image }
        guard let context = MarkupRenderer.makeContext(size: imageSize) else { return base }
        context.draw(base, in: imageRect)
        MarkupRenderer.drawPictures(pictures, in: context)
        let image = context.makeImage() ?? base
        underlayCache = (base, pictures, image)
        return image
    }

    private var backdropCache: (key: RenderKey, image: CGImage)?

    /// What goes behind the live picture. It depends on the screenshot's outline but not on the
    /// annotations, so it is drawn once rather than with every movement of the pointer.
    func backdropForDisplay() -> CGImage? {
        guard let background = shownBackground else { return nil }
        let key = RenderKey(base: MarkupPicture(base), elements: elements.filter { $0.tool == .image },
                            inProgress: nil, visible: visibleRect, background: background, counterStart: 0)
        if let cache = backdropCache, cache.key == key { return cache.image }
        guard let content = MarkupRenderer.crop(underlay, to: visibleRect),
              let image = background.backdrop(for: content, scale: scale) else { return nil }
        backdropCache = (key, image)
        return image
    }

    /// Where everything goes in a canvas of `size` points, at the current zoom.
    public func mapping(in size: CGSize) -> MarkupMapping {
        let visible = visibleRect
        let layout = shownBackground?.layout(content: visible.size, scale: scale)
            ?? .init(canvas: visible.size, content: CGRect(origin: .zero, size: visible.size), cornerRadius: 0)
        guard layout.canvas.width > 0, layout.canvas.height > 0, size.width > 0, size.height > 0 else {
            return MarkupMapping(canvas: .zero, content: .zero, visible: visible)
        }
        // A margin, so handles on the picture's own edges can be reached.
        let room = CGSize(width: max(size.width - 24, 1), height: max(size.height - 24, 1))
        let factor = min(room.width / layout.canvas.width, room.height / layout.canvas.height, 1) * zoom
        let shown = CGSize(width: layout.canvas.width * factor, height: layout.canvas.height * factor)
        let canvas = CGRect(x: (size.width - shown.width) / 2 + pan.width,
                            y: (size.height - shown.height) / 2 + pan.height,
                            width: shown.width, height: shown.height)
        let content = CGRect(x: canvas.minX + layout.content.minX * factor,
                             y: canvas.minY + (layout.canvas.height - layout.content.maxY) * factor,
                             width: layout.content.width * factor, height: layout.content.height * factor)
        return MarkupMapping(canvas: canvas, content: content, visible: visible)
    }

    // MARK: - Zoom

    public func setZoom(_ new: CGFloat, around point: CGPoint? = nil) {
        let new = min(max(new, 1), 12)
        let center = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let fixed = point ?? center
        let factor = new / zoom
        // Whatever is under `fixed` stays under it.
        let moved = CGSize(width: (fixed.x - center.x) * (1 - factor) + pan.width * factor,
                           height: (fixed.y - center.y) * (1 - factor) + pan.height * factor)
        zoom = new
        setPan(moved)
    }

    public func panBy(dx: CGFloat, dy: CGFloat) {
        setPan(CGSize(width: pan.width + dx, height: pan.height + dy))
    }

    private func setPan(_ new: CGSize) {
        guard zoom > 1 else {
            pan = .zero
            return
        }
        let shown = mapping(in: viewSize).canvas.size
        let limit = CGSize(width: max(0, (shown.width - viewSize.width) / 2 + 40),
                           height: max(0, (shown.height - viewSize.height) / 2 + 40))
        pan = CGSize(width: min(max(new.width, -limit.width), limit.width),
                     height: min(max(new.height, -limit.height), limit.height))
    }

    // MARK: - Keyboard

    /// Keys that work on the picture as a whole. Returns false for any it has no use for, which then
    /// carry on to the buttons and the text box.
    public func handleKey(_ characters: String, keyCode: UInt16, modifiers: MarkupModifiers) -> Bool {
        let isEscape = keyCode == 53
        if pendingTextOrigin != nil {
            guard isEscape else { return false }
            commitPendingText()
            return true
        }
        let key = characters.lowercased()

        if modifiers.contains(.command) {
            guard !modifiers.contains(.option) else { return false }
            switch key {
            case "d" where selectedID != nil: duplicateSelected()
            case "=", "+": setZoom(zoom * 1.5)
            case "-": setZoom(zoom / 1.5)
            case "0": setZoom(1)
            default: return false
            }
            return true
        }
        guard !modifiers.contains(.option), !modifiers.contains(.control) else { return false }

        if isEscape {
            if anchor != nil { cancelAnchor() } else if selectedID != nil { selectedID = nil } else { return false }
            return true
        }
        if selectedID != nil {
            let step = (modifiers.contains(.shift) ? 10 : 1) * max(1, scale)
            switch keyCode {
            case 51, 117: deleteSelected(); return true
            case 123: nudgeSelected(dx: -step, dy: 0); return true
            case 124: nudgeSelected(dx: step, dy: 0); return true
            case 125: nudgeSelected(dx: 0, dy: -step); return true
            case 126: nudgeSelected(dx: 0, dy: step); return true
            default: break
            }
            if key == "]" { reorderSelected(toFront: true); return true }
            if key == "[" { reorderSelected(toFront: false); return true }
        }
        guard !modifiers.contains(.shift) else { return false }
        if key == "g" {
            toggleBackgroundPanel()
            return true
        }
        if let number = Int(key), MarkupStyle.sizes.indices.contains(number - 1) {
            if shownTool == .redact {
                setStyle { $0.redactionLevel = number - 1 }
            } else {
                setLineWidth(MarkupStyle.sizes[number - 1] * scale)
            }
            return true
        }
        if let tool = MarkupTool.palette.first(where: { $0.key.map(String.init) == key }) {
            self.tool = tool
            return true
        }
        return false
    }

    // MARK: - Undo

    public func undo() {
        commitPendingText()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(snapshot)
        restore(previous)
    }

    public func redo() {
        commitPendingText()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot)
        restore(next)
    }

    /// Takes off everything added to the picture. A turn or a resize is not something added, so it
    /// stays; undo is there for those.
    public func clearAll() {
        commitPendingText()
        pushUndo()
        elements = []
        cropRect = nil
        background = nil
        counterStart = 1
        selectedID = nil
    }

    private var snapshot: Snapshot {
        Snapshot(base: base, elements: elements, cropRect: cropRect,
                 background: background, counterStart: counterStart)
    }

    private func restore(_ snapshot: Snapshot) {
        cancelAnchor()
        coalescing = nil
        if base !== snapshot.base {
            base = snapshot.base
            textLines = []
            detectTextIfNeeded()
        }
        elements = snapshot.elements
        cropRect = snapshot.cropRect
        background = snapshot.background
        counterStart = snapshot.counterStart
        if selected == nil { selectedID = nil }
    }

    private func pushUndo(coalescing name: String? = nil) {
        defer { coalescing = name }
        if let name, name == coalescing { return }
        undoStack.append(snapshot)
        redoStack.removeAll()
        if undoStack.count > 100 { undoStack.removeFirst() }
    }
}
