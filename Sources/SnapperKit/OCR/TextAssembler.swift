import Foundation
import CoreGraphics

/// One recognized line, decoupled from Vision so the assembly rules can be tested directly.
///
/// `boundingBox` is normalized with a bottom-left origin, matching Vision's convention: larger
/// `y` means higher up the image.
public struct RecognizedLine: Equatable, Sendable {
    public var text: String
    public var boundingBox: CGRect
    /// Vision's own judgement that this line was only broken to fit the available width.
    /// Nil when unavailable, which sends the assembler to its geometry fallback.
    public var shouldWrapToNextLine: Bool?
    public var isTitle: Bool
    public var confidence: Float
    public var isRightToLeft: Bool

    public init(
        text: String,
        boundingBox: CGRect,
        shouldWrapToNextLine: Bool? = nil,
        isTitle: Bool = false,
        confidence: Float = 1,
        isRightToLeft: Bool = false
    ) {
        self.text = text
        self.boundingBox = boundingBox
        self.shouldWrapToNextLine = shouldWrapToNextLine
        self.isTitle = isTitle
        self.confidence = confidence
        self.isRightToLeft = isRightToLeft
    }
}

public struct TextAssemblyOptions: Equatable, Sendable {
    public var mode: LineBreakMode
    /// Rejoin words split across a line break with a trailing hyphen.
    public var dehyphenate: Bool
    /// Collapse runs of whitespace inside a line.
    public var collapseWhitespace: Bool
    /// The image's width over its height. Vision's boxes are fractions of each dimension
    /// separately, so a line's height has to be scaled by this before it can measure a gap across
    /// the page — otherwise the gutter a column needs would grow and shrink with the aspect ratio.
    public var imageAspectRatio: CGFloat

    public init(
        mode: LineBreakMode = .smartParagraphs,
        dehyphenate: Bool = true,
        collapseWhitespace: Bool = true,
        imageAspectRatio: CGFloat = 1
    ) {
        self.mode = mode
        self.dehyphenate = dehyphenate
        self.collapseWhitespace = collapseWhitespace
        self.imageAspectRatio = imageAspectRatio
    }
}

/// Stitches recognized lines back into text.
///
/// This is where the "line breaks or not" setting actually lives. On macOS 26 the decision is made
/// from Vision's own `shouldWrapToNextLine` flag rather than guessing from line spacing; the
/// spacing heuristic only runs when that signal is absent.
public enum TextAssembler {

    /// Two fragments belong to the same visual line when their vertical spans overlap by more than
    /// this fraction of the shorter one.
    static let sameLineOverlapThreshold: CGFloat = 0.5

    /// Baseline-to-baseline distance beyond this multiple of the median line height reads as a
    /// paragraph break. Single-spaced body text sits around 1.2×.
    static let paragraphDistanceMultiple: CGFloat = 1.5

    /// A line taller than this multiple of the median is a display element — a large heading, a
    /// drop cap — rather than body text. It sits beside several body lines at once, so it can't
    /// share a row with any one of them.
    static let tallLineMultiple: CGFloat = 2

    /// A gap between columns must be at least this many median line heights wide. Typeset gutters
    /// run to an em or more; anything narrower is more likely a wide word space.
    static let minimumGutterMultiple: CGFloat = 1

    /// The lines on each side of a gutter must average at least this many words to count as
    /// columns. Running text clears it easily; table cells and label–value pairs don't, and those
    /// read better a row at a time.
    static let minimumWordsPerColumnLine = 3

    public static func assemble(_ lines: [RecognizedLine], options: TextAssemblyOptions) -> String {
        let visualLines = groupIntoVisualLines(lines, collapseWhitespace: options.collapseWhitespace,
                                               aspectRatio: options.imageAspectRatio)
        guard !visualLines.isEmpty else { return "" }
        guard visualLines.count > 1 else {
            return visualLines[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let medianHeight = median(visualLines.map(\.boundingBox.height))

        var result = ""
        for (index, line) in visualLines.enumerated() {
            guard index < visualLines.count - 1 else {
                result += line.text
                break
            }
            let next = visualLines[index + 1]
            let kind = breakKind(after: line, before: next, medianHeight: medianHeight)

            var text = line.text
            var separator = self.separator(for: kind, mode: options.mode)

            // A trailing hyphen only matters where the two halves are actually being rejoined: a
            // genuine wrap, in a mode that rejoins wraps. Anywhere else it is real punctuation that
            // happens to end a line — single-line mode puts a space at every break, but that
            // doesn't make every break a wrap.
            if options.dehyphenate, options.mode != .preserveLines, kind == .softWrap,
               endsWithAttachedHyphen(text) {
                // Either way the halves make one token, so no space goes between them. Only a word
                // split for the wrap loses its hyphen; a compound or a URL keeps it.
                separator = ""
                if isSplitWord(text, continuedBy: next.text) {
                    text.removeLast()
                }
            }

            result += text + separator
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Joining

    /// What separates two consecutive lines, before the mode decides how to write it.
    enum BreakKind {
        /// The line was only broken to fit the width; the text runs straight on.
        case softWrap
        /// A deliberate line break.
        case lineBreak
        /// A gap wide enough to read as a new paragraph.
        case paragraphBreak
    }

    /// Every mode asks this, not just the paragraph-joining one: single-line mode writes every
    /// break as a space, but still needs to know whether a hyphen at the break splits a word.
    private static func breakKind(
        after line: VisualLine,
        before next: VisualLine,
        medianHeight: CGFloat
    ) -> BreakKind {
        // A heading always owns its own line, whichever side of the break it is on.
        if line.isTitle || next.isTitle { return .lineBreak }

        if let wraps = line.shouldWrapToNextLine {
            return wraps ? .softWrap : .lineBreak
        }

        // Fallback for when Vision offers no wrap signal: infer from line spacing.
        let distance = line.boundingBox.midY - next.boundingBox.midY

        // The next line isn't below this one, so reading has gone back up the page: into the next
        // column, or from a tall element to the lines beside it. Spacing says nothing about whether
        // the text flows on, and running two separate blocks together is the worse mistake.
        if distance <= 0 { return .paragraphBreak }

        if medianHeight > 0, distance > paragraphDistanceMultiple * medianHeight {
            return .paragraphBreak
        }
        return .softWrap
    }

    private static func separator(for kind: BreakKind, mode: LineBreakMode) -> String {
        switch mode {
        case .preserveLines:
            "\n"
        case .singleLine:
            " "
        case .smartParagraphs:
            switch kind {
            case .softWrap: " "
            case .lineBreak: "\n"
            case .paragraphBreak: "\n\n"
            }
        }
    }

    // MARK: - Hyphenation

    private static func isHyphen(_ character: Character) -> Bool {
        character == "-" || character == "\u{2010}" || character == "\u{2011}"
    }

    /// The line ends in a hyphen attached to a word. A dash standing on its own ("Options: -") is
    /// ordinary punctuation and joins like any other line end.
    private static func endsWithAttachedHyphen(_ text: String) -> Bool {
        guard let last = text.last, isHyphen(last),
              let beforeHyphen = text.dropLast().last else { return false }
        return !beforeHyphen.isWhitespace
    }

    /// Whether the hyphen ending `text` was only put there to split a word across the wrap, so it
    /// goes when the halves rejoin.
    ///
    /// "a well-" / "known fact" is genuinely ambiguous: a real compound and a syllable break look
    /// identical. It is treated as a split word, because that is the case this feature exists for.
    /// What keeps its hyphen is anything that clearly isn't a plain word broken in two.
    private static func isSplitWord(_ text: String, continuedBy next: String) -> Bool {
        let head = text.split(whereSeparator: \.isWhitespace).last?.dropLast() ?? ""
        let tail = next.split(whereSeparator: \.isWhitespace).first ?? ""

        // Hyphenation breaks a word between letters. A capital after the break marks a compound
        // that keeps its hyphen ("Anglo-Saxon"); a digit on either side marks a range or a code
        // ("5-minute", "1990-1995").
        guard let beforeHyphen = head.last, beforeHyphen.isLetter,
              let afterHyphen = tail.first, afterHyphen.isLowercase else { return false }

        // URLs, paths and identifiers break wherever they run out of room, and their hyphens are
        // part of them.
        return !looksLikeIdentifier(head) && !looksLikeIdentifier(tail)
    }

    /// A slash, an underscore or a digit anywhere in the token, or a dot partway through it as in a
    /// domain name (a dot that merely ends a sentence doesn't count).
    private static func looksLikeIdentifier(_ token: Substring) -> Bool {
        if token.contains(where: { $0 == "/" || $0 == "_" || $0.isNumber }) { return true }
        return zip(token, token.dropFirst()).contains { $0 == "." && ($1.isLetter || $1.isNumber) }
    }

    // MARK: - Visual line grouping

    struct VisualLine {
        var text: String
        var boundingBox: CGRect
        var shouldWrapToNextLine: Bool?
        var isTitle: Bool
    }

    /// Puts the lines in reading order and merges side-by-side fragments that sit on the same row
    /// into a single line.
    ///
    /// Vision returns observations per text region, so a single visual row can arrive as several
    /// pieces. Without this step they would each become their own line.
    static func groupIntoVisualLines(_ lines: [RecognizedLine], collapseWhitespace: Bool,
                                     aspectRatio: CGFloat = 1) -> [VisualLine] {
        let candidates = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !candidates.isEmpty else { return [] }

        let medianHeight = median(candidates.map(\.boundingBox.height))
        // The same height measured in fractions of the width, which is what horizontal gaps are in.
        let lineHeightAcross = aspectRatio > 0 ? medianHeight / aspectRatio : medianHeight

        return readingBlocks(candidates, lineHeightAcross: lineHeightAcross)
            .flatMap { rows(in: $0, medianHeight: medianHeight) }
            .map { visualLine(from: $0, collapseWhitespace: collapseWhitespace) }
    }

    /// Groups one block's lines into rows, top to bottom.
    private static func rows(in lines: [RecognizedLine], medianHeight: CGFloat) -> [[RecognizedLine]] {
        func isTall(_ line: RecognizedLine) -> Bool {
            medianHeight > 0 && line.boundingBox.height > tallLineMultiple * medianHeight
        }

        // Top to bottom. Vision's origin is bottom-left, so descending midY is reading order. A
        // tall element goes by its top edge instead: its middle is level with body lines well
        // below the point where it starts.
        func readingY(_ line: RecognizedLine) -> CGFloat {
            isTall(line) ? line.boundingBox.maxY : line.boundingBox.midY
        }
        let sorted = lines.sorted { readingY($0) > readingY($1) }

        var rows: [[RecognizedLine]] = []
        var rowBoxes: [CGRect] = []

        for line in sorted {
            // A tall element overlaps every body line beside it. Merging on overlap alone would
            // swallow one of them, and the grown row box would then swallow the next line down as
            // well, so tall and ordinary lines never share a row.
            if let lastIndex = rows.indices.last,
               isTall(rows[lastIndex][0]) == isTall(line),
               verticallyOverlap(rowBoxes[lastIndex], line.boundingBox) {
                rows[lastIndex].append(line)
                rowBoxes[lastIndex] = rowBoxes[lastIndex].union(line.boundingBox)
            } else {
                rows.append([line])
                rowBoxes.append(line.boundingBox)
            }
        }

        return rows
    }

    private static func visualLine(from fragments: [RecognizedLine], collapseWhitespace: Bool) -> VisualLine {
        let rightToLeft = fragments.contains(where: \.isRightToLeft)
        let ordered = fragments.sorted {
            rightToLeft
                ? $0.boundingBox.minX > $1.boundingBox.minX
                : $0.boundingBox.minX < $1.boundingBox.minX
        }
        var text = ordered.map(\.text).joined(separator: " ")
        if collapseWhitespace {
            text = text.components(separatedBy: .whitespaces)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        return VisualLine(
            text: text,
            boundingBox: fragments.dropFirst().reduce(fragments[0].boundingBox) { $0.union($1.boundingBox) },
            // The wrap decision belongs to the fragment that ends the row.
            shouldWrapToNextLine: ordered.last?.shouldWrapToNextLine,
            isTitle: fragments.contains(where: \.isTitle)
        )
    }

    // MARK: - Columns

    /// Splits the lines into blocks that are read one after another, each from top to bottom.
    ///
    /// Ordinary text is a single block. Text set in columns would otherwise be read straight across
    /// the gutter, interleaving the columns line by line, so each column becomes a block of its
    /// own: left to right, or right to left for a right-to-left script.
    ///
    /// The test is deliberately conservative. It wants a clear gutter with at least two rows of
    /// running text level with each other on both sides. Anything less — a row of cells, a table,
    /// a label beside its value — keeps the plain row-by-row reading.
    static func readingBlocks(_ lines: [RecognizedLine], lineHeightAcross: CGFloat) -> [[RecognizedLine]] {
        for gutterX in gutterCandidates(lines, lineHeightAcross: lineHeightAcross) {
            if let blocks = splitColumns(lines, gutterX: gutterX, lineHeightAcross: lineHeightAcross) {
                return blocks
            }
        }
        return [lines]
    }

    /// Possible gutters: the middle of each wide enough gap between a line and the nearest line
    /// level with it on its right.
    private static func gutterCandidates(_ lines: [RecognizedLine], lineHeightAcross: CGFloat) -> [CGFloat] {
        let minimumGutter = minimumGutterMultiple * lineHeightAcross
        var candidates: Set<CGFloat> = []
        for line in lines {
            let neighbour = lines
                .filter {
                    $0.boundingBox.minX - line.boundingBox.maxX >= minimumGutter
                        && areLevel($0.boundingBox, line.boundingBox)
                }
                .min { $0.boundingBox.minX < $1.boundingBox.minX }
            if let neighbour {
                candidates.insert((line.boundingBox.maxX + neighbour.boundingBox.minX) / 2)
            }
        }
        // Left to right, so with three or more columns the leftmost peels off first and the rest
        // split again in turn.
        return candidates.sorted()
    }

    /// Reads `lines` as columns either side of a gutter at `gutterX`, or returns nil when they
    /// aren't laid out that way.
    ///
    /// A line straddling the gutter — a full-width heading, say — belongs to neither column. Those
    /// lines cut the page into horizontal bands and each band is tested on its own, so a heading
    /// above two columns still comes first, and a page can switch between one column and two.
    private static func splitColumns(
        _ lines: [RecognizedLine],
        gutterX: CGFloat,
        lineHeightAcross: CGFloat
    ) -> [[RecognizedLine]]? {
        func straddles(_ line: RecognizedLine) -> Bool {
            line.boundingBox.minX < gutterX && line.boundingBox.maxX > gutterX
        }
        let straddling = lines.filter(straddles).sorted { $0.boundingBox.midY > $1.boundingBox.midY }

        // Band 0 is above the first straddling line, band 1 below it, and so on down the page.
        var bands = Array(repeating: [RecognizedLine](), count: straddling.count + 1)
        for line in lines where !straddles(line) {
            let band = straddling.count(where: { $0.boundingBox.midY > line.boundingBox.midY })
            bands[band].append(line)
        }

        var blocks: [[RecognizedLine]] = []
        // Lines that aren't part of a pair of columns, kept in page order and read as before.
        var rest: [RecognizedLine] = []
        var foundColumns = false

        for (index, band) in bands.enumerated() {
            let left = band.filter { $0.boundingBox.maxX <= gutterX }
            let right = band.filter { $0.boundingBox.minX >= gutterX }

            if areColumns(left, right, lineHeightAcross: lineHeightAcross) {
                if !rest.isEmpty {
                    blocks += readingBlocks(rest, lineHeightAcross: lineHeightAcross)
                    rest = []
                }
                // A band can mix scripts, so it takes a majority of right-to-left lines, not just
                // one, to start from the right-hand column.
                let rightToLeft = 2 * band.count(where: \.isRightToLeft) > band.count
                for column in rightToLeft ? [right, left] : [left, right] {
                    // Either side may hold further columns of its own.
                    blocks += readingBlocks(column, lineHeightAcross: lineHeightAcross)
                }
                foundColumns = true
            } else {
                rest += band
            }

            if index < straddling.count {
                rest.append(straddling[index])
            }
        }

        guard foundColumns else { return nil }
        if !rest.isEmpty {
            blocks += readingBlocks(rest, lineHeightAcross: lineHeightAcross)
        }
        return blocks
    }

    /// Whether the lines either side of a gutter read as two columns of running text.
    private static func areColumns(
        _ left: [RecognizedLine],
        _ right: [RecognizedLine],
        lineHeightAcross: CGFloat
    ) -> Bool {
        // A single row of cells side by side is just a row. Each side needs more than one.
        guard spansSeveralRows(left), spansSeveralRows(right) else { return false }

        // The gap has to be a real gutter all the way down, not a wide word space.
        guard let leftEdge = left.map(\.boundingBox.maxX).max(),
              let rightEdge = right.map(\.boundingBox.minX).min(),
              rightEdge - leftEdge >= minimumGutterMultiple * lineHeightAcross else { return false }

        // Columns run alongside each other, so most lines on the shorter side have a line level
        // with them across the gutter. Blocks that merely alternate down the page, like the two
        // sides of a chat, are already in reading order from top to bottom.
        let (shorter, longer) = left.count <= right.count ? (left, right) : (right, left)
        let besideCount = shorter.count(where: { line in
            longer.contains { areLevel($0.boundingBox, line.boundingBox) }
        })
        guard 2 * besideCount >= shorter.count else { return false }

        // Running text, not a table: cells and labels are short, and read better a row at a time.
        return isRunningText(left) && isRunningText(right)
    }

    /// At least two lines, and not all of them on one row.
    private static func spansSeveralRows(_ lines: [RecognizedLine]) -> Bool {
        guard lines.count >= 2,
              let top = lines.max(by: { $0.boundingBox.midY < $1.boundingBox.midY }),
              let bottom = lines.min(by: { $0.boundingBox.midY < $1.boundingBox.midY }) else { return false }
        return !verticallyOverlap(top.boundingBox, bottom.boundingBox)
    }

    private static func isRunningText(_ lines: [RecognizedLine]) -> Bool {
        let words = lines.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        return words >= minimumWordsPerColumnLine * lines.count
    }

    // MARK: - Geometry

    static func verticallyOverlap(_ a: CGRect, _ b: CGRect) -> Bool {
        let top = min(a.maxY, b.maxY)
        let bottom = max(a.minY, b.minY)
        let overlap = top - bottom
        guard overlap > 0 else { return false }
        let shorter = min(a.height, b.height)
        guard shorter > 0 else { return false }
        return overlap / shorter > sameLineOverlapThreshold
    }

    /// The two boxes share some height, however little. Looser than `verticallyOverlap`, so
    /// lines in neighbouring columns still count as level when their baselines are staggered.
    static func areLevel(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxY, b.maxY) > max(a.minY, b.minY)
    }

    static func median(_ values: [CGFloat]) -> CGFloat {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[mid - 1] + sorted[mid]) / 2
            : sorted[mid]
    }
}
