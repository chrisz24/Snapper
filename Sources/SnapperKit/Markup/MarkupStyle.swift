import Foundation
import CoreGraphics

/// The variants an annotation can be drawn in. One value carries all of them, whatever the tool, so
/// an element, the toolbar's current choice and what is remembered between sessions are the same type.
public struct MarkupStyle: Equatable, Codable, Sendable {
    public enum Arrow: String, CaseIterable, Codable, Sendable {
        case tapered, straight, curved, double

        public var title: String {
            switch self {
            case .tapered: "Tapered"
            case .straight: "Straight"
            case .curved: "Curved"
            case .double: "Double-headed"
            }
        }
    }

    public enum Text: String, CaseIterable, Codable, Sendable {
        case plain, outlined, box, rounded, light, monospaced, serif

        public var title: String {
            switch self {
            case .plain: "Plain"
            case .outlined: "Outlined"
            case .box: "Color box"
            case .rounded: "Rounded box"
            case .light: "Light box"
            case .monospaced: "Code"
            case .serif: "Serif"
            }
        }

        /// Drawn on a filled box rather than straight onto the image.
        var hasBox: Bool { self == .box || self == .rounded || self == .light || self == .monospaced }
    }

    public enum Redaction: String, CaseIterable, Codable, Sendable {
        case pixelate, secureBlur, smoothBlur, blackOut

        public var title: String {
            switch self {
            case .pixelate: "Pixelate"
            case .secureBlur: "Secure blur"
            case .smoothBlur: "Smooth blur"
            case .blackOut: "Black out"
            }
        }
    }

    public enum Highlight: String, CaseIterable, Codable, Sendable {
        case smart, rectangle, brush

        public var title: String {
            switch self {
            case .smart: "Snap to text"
            case .rectangle: "Rectangle"
            case .brush: "Brush"
            }
        }
    }

    public enum Spotlight: String, CaseIterable, Codable, Sendable {
        case rectangle, ellipse

        public var title: String { self == .rectangle ? "Rectangle" : "Ellipse" }
    }

    public enum Counter: String, CaseIterable, Codable, Sendable {
        case filled, ring, letters

        public var title: String {
            switch self {
            case .filled: "Filled"
            case .ring: "Outlined"
            case .letters: "Letters"
            }
        }
    }

    public var arrow: Arrow = .tapered
    public var text: Text = .plain
    public var redaction: Redaction = .pixelate
    /// How coarse a redaction is: an index into `redactionBlocks`.
    public var redactionLevel: Int = 1
    public var highlight: Highlight = .smart
    public var spotlight: Spotlight = .rectangle
    public var counter: Counter = .filled
    public var shadow: Bool = false

    public init() {}

    /// Block sizes in image pixels. The finest is as fine as redaction is allowed to get: below it,
    /// large text stays legible through the blocks.
    public static let redactionBlocks: [CGFloat] = [14, 20, 28, 38, 50, 64]

    public static func redactionBlock(level: Int) -> CGFloat {
        redactionBlocks[min(max(level, 0), redactionBlocks.count - 1)]
    }

    /// The sizes behind the 1–6 keys, in points.
    public static let sizes: [CGFloat] = [1.5, 2.5, 4, 6, 9, 13]
}

/// What the editor picks up from last time. Stored as one value: every part of it is remembered
/// state rather than a setting anyone would look for.
public struct MarkupPreferences: Equatable, Codable, Sendable {
    public var style: MarkupStyle
    public var color: MarkupColor
    public var highlightColor: MarkupColor
    /// Line width in points, so it looks the same on a 1× and a 2× capture.
    public var size: CGFloat
    /// The last background used, offered again when the panel is next opened.
    public var background: MarkupBackground
    public var presets: [MarkupBackground.Preset]

    public init() {
        style = MarkupStyle()
        style.shadow = true
        color = .red
        highlightColor = .yellow
        size = 4
        background = MarkupBackground()
        presets = []
    }

    public init(data: Data?) {
        self = data.flatMap { try? JSONDecoder().decode(MarkupPreferences.self, from: $0) } ?? MarkupPreferences()
    }

    public var data: Data? { try? JSONEncoder().encode(self) }
}
