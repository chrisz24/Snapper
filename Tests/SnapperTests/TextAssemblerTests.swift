import Foundation
import CoreGraphics
import SnapperKit

enum TextAssemblerTests {

    /// Builds a line on a given row. Vision's origin is bottom-left, so row 0 sits highest.
    /// Default spacing (0.06) against height (0.05) gives a 1.2× baseline distance — normal single
    /// spacing, comfortably under the 1.5× paragraph threshold.
    private static func line(
        _ text: String,
        row: Int,
        spacing: CGFloat = 0.06,
        height: CGFloat = 0.05,
        wrap: Bool? = nil,
        isTitle: Bool = false,
        x: CGFloat = 0.1,
        width: CGFloat = 0.8,
        rightToLeft: Bool = false
    ) -> RecognizedLine {
        RecognizedLine(
            text: text,
            boundingBox: CGRect(x: x, y: 0.9 - CGFloat(row) * spacing, width: width, height: height),
            shouldWrapToNextLine: wrap,
            isTitle: isTitle,
            isRightToLeft: rightToLeft
        )
    }

    /// Two columns of two lines each with a clear gutter between them, their rows level with each
    /// other. Supplied row by row, the order in which reading straight across would interleave them.
    private static func columns(firstRow: Int = 0, wraps: Bool = false,
                                rightToLeft: Bool = false) -> [RecognizedLine] {
        func cell(_ text: String, row: Int, x: CGFloat, wrap: Bool) -> RecognizedLine {
            line(text, row: firstRow + row, wrap: wraps ? wrap : nil, x: x, width: 0.4,
                 rightToLeft: rightToLeft)
        }
        return [
            cell("Left col line one", row: 0, x: 0.05, wrap: true),
            cell("Right col line one", row: 0, x: 0.55, wrap: true),
            cell("left col line two.", row: 1, x: 0.05, wrap: false),
            cell("right col line two.", row: 1, x: 0.55, wrap: false),
        ]
    }

    private static func assemble(_ lines: [RecognizedLine], _ mode: LineBreakMode,
                                 dehyphenate: Bool = true) -> String {
        TextAssembler.assemble(lines, options: TextAssemblyOptions(mode: mode, dehyphenate: dehyphenate))
    }

    static func run() {
        Harness.suite("TextAssembler — line break modes") {
            let wrapped = [
                line("The quick brown fox", row: 0, wrap: true),
                line("jumps over the lazy", row: 1, wrap: true),
                line("dog.", row: 2, wrap: false),
            ]

            Harness.test("preserve keeps every recognized line") {
                Harness.expectEqual(assemble(wrapped, .preserveLines),
                                    "The quick brown fox\njumps over the lazy\ndog.")
            }

            Harness.test("smart rejoins soft-wrapped lines using Vision's own wrap flag") {
                Harness.expectEqual(assemble(wrapped, .smartParagraphs),
                                    "The quick brown fox jumps over the lazy dog.")
            }

            Harness.test("single line collapses everything") {
                Harness.expectEqual(assemble(wrapped, .singleLine),
                                    "The quick brown fox jumps over the lazy dog.")
            }

            Harness.test("smart respects a hard break between paragraphs") {
                let text = assemble([
                    line("End of the first idea.", row: 0, wrap: false),
                    line("Start of the second.", row: 1, wrap: false),
                ], .smartParagraphs)
                Harness.expectEqual(text, "End of the first idea.\nStart of the second.")
            }
        }

        Harness.suite("TextAssembler — geometry fallback (no wrap signal)") {
            Harness.test("normal line spacing reads as a soft wrap") {
                let text = assemble([
                    line("continues onto", row: 0),
                    line("the next line", row: 1),
                ], .smartParagraphs)
                Harness.expectEqual(text, "continues onto the next line")
            }

            Harness.test("a wide gap reads as a paragraph break") {
                let text = assemble([
                    line("First paragraph.", row: 0, spacing: 0.14),
                    line("Second paragraph.", row: 1, spacing: 0.14),
                ], .smartParagraphs)
                Harness.expectEqual(text, "First paragraph.\n\nSecond paragraph.")
            }

            Harness.test("the wrap flag wins over spacing when both are present") {
                // Wide spacing would suggest a paragraph break, but Vision says it wraps.
                let text = assemble([
                    line("held together", row: 0, spacing: 0.14, wrap: true),
                    line("regardless", row: 1, spacing: 0.14),
                ], .smartParagraphs)
                Harness.expectEqual(text, "held together regardless")
            }
        }

        Harness.suite("TextAssembler — headings") {
            Harness.test("a title keeps its own line even amid wrapped text") {
                let text = assemble([
                    line("Chapter One", row: 0, wrap: true, isTitle: true),
                    line("The body text begins", row: 1, wrap: true),
                    line("and continues here.", row: 2, wrap: false),
                ], .smartParagraphs)
                Harness.expectEqual(text, "Chapter One\nThe body text begins and continues here.")
            }
        }

        Harness.suite("TextAssembler — hyphenation") {
            Harness.test("rejoins a word split across a wrap") {
                let text = assemble([
                    line("This docu-", row: 0, wrap: true),
                    line("ment continues.", row: 1, wrap: false),
                ], .smartParagraphs)
                Harness.expectEqual(text, "This document continues.")
            }

            Harness.test("keeps a real hyphen before a capitalised word, with no stray space") {
                let text = assemble([
                    line("the Anglo-", row: 0, wrap: true),
                    line("Saxon period", row: 1, wrap: false),
                ], .smartParagraphs)
                Harness.expectEqual(text, "the Anglo-Saxon period")
            }

            Harness.test("keeps the hyphens in a wrapped URL") {
                let lines = [
                    line("see https://example.com/how-", row: 0, wrap: true),
                    line("to-fix for details", row: 1, wrap: false),
                ]
                Harness.expectEqual(assemble(lines, .smartParagraphs),
                                    "see https://example.com/how-to-fix for details")
                Harness.expectEqual(assemble(lines, .singleLine),
                                    "see https://example.com/how-to-fix for details")
            }

            Harness.test("keeps a hyphen with a digit before it") {
                let text = assemble([
                    line("a 5-", row: 0, wrap: true),
                    line("minute walk", row: 1, wrap: false),
                ], .smartParagraphs)
                Harness.expectEqual(text, "a 5-minute walk")
            }

            Harness.test("a dash standing on its own is not a split word") {
                let text = assemble([
                    line("Options: -", row: 0, wrap: true),
                    line("verbose output", row: 1, wrap: false),
                ], .smartParagraphs)
                Harness.expectEqual(text, "Options: - verbose output")
            }

            Harness.test("single line still rejoins a word split across a wrap") {
                // A real compound and a syllable break look identical here; the feature takes the
                // lowercase continuation as a split word.
                let text = assemble([
                    line("a well-", row: 0, wrap: true),
                    line("known fact", row: 1, wrap: false),
                ], .singleLine)
                Harness.expectEqual(text, "a wellknown fact")
            }

            Harness.test("single line leaves a hyphen alone at a hard break") {
                let dash = assemble([
                    line("Options: -", row: 0, wrap: false),
                    line("verbose output", row: 1, wrap: false),
                ], .singleLine)
                Harness.expectEqual(dash, "Options: - verbose output")

                let word = assemble([
                    line("a well-", row: 0, wrap: false),
                    line("known fact", row: 1, wrap: false),
                ], .singleLine)
                Harness.expectEqual(word, "a well- known fact")
            }

            Harness.test("single line uses the spacing fallback to spot a hard break") {
                let text = assemble([
                    line("first-", row: 0, spacing: 0.14),
                    line("rate service", row: 1, spacing: 0.14),
                ], .singleLine)
                Harness.expectEqual(text, "first- rate service")
            }

            Harness.test("never rejoins when preserving line breaks") {
                let text = assemble([
                    line("This docu-", row: 0, wrap: true),
                    line("ment continues.", row: 1),
                ], .preserveLines)
                Harness.expectEqual(text, "This docu-\nment continues.")
            }

            Harness.test("can be switched off") {
                let text = assemble([
                    line("This docu-", row: 0, wrap: true),
                    line("ment continues.", row: 1, wrap: false),
                ], .smartParagraphs, dehyphenate: false)
                Harness.expectEqual(text, "This docu- ment continues.")
            }

            Harness.test("handles the Unicode hyphen, not just ASCII") {
                let text = assemble([
                    line("This docu\u{2010}", row: 0, wrap: true),
                    line("ment continues.", row: 1, wrap: false),
                ], .smartParagraphs)
                Harness.expectEqual(text, "This document continues.")
            }
        }

        Harness.suite("TextAssembler — layout") {
            Harness.test("a gutter is measured across the page, whatever the image's shape") {
                // A wide strip, six times wider than tall. The gap between the columns is 60 px and
                // a line is 50 px tall, so this is a real gutter — but in Vision's per-axis fractions
                // the gap is 0.05 of the width and the line 0.25 of the height, and comparing those
                // directly missed the columns entirely.
                func cell(_ text: String, x: CGFloat, y: CGFloat) -> RecognizedLine {
                    RecognizedLine(text: text,
                                   boundingBox: CGRect(x: x, y: y, width: 0.45, height: 0.25),
                                   shouldWrapToNextLine: nil, isTitle: false, isRightToLeft: false)
                }
                let strip = [
                    cell("Left col line one", x: 0.02, y: 0.6),
                    cell("Right col line one", x: 0.52, y: 0.6),
                    cell("left col line two.", x: 0.02, y: 0.25),
                    cell("right col line two.", x: 0.52, y: 0.25),
                ]
                let text = TextAssembler.assemble(strip, options: TextAssemblyOptions(
                    mode: .preserveLines, imageAspectRatio: 6))
                Harness.expectEqual(text, "Left col line one\nleft col line two.\nRight col line one\nright col line two.")
            }

            Harness.test("merges side-by-side fragments into one row, left to right") {
                // Deliberately supplied out of order.
                let text = assemble([
                    line("World", row: 0, x: 0.5, width: 0.2),
                    line("Hello", row: 0, x: 0.1, width: 0.2),
                ], .preserveLines)
                Harness.expectEqual(text, "Hello World")
            }

            Harness.test("orders right-to-left rows from the right") {
                let text = assemble([
                    line("first", row: 0, x: 0.5, width: 0.2, rightToLeft: true),
                    line("second", row: 0, x: 0.1, width: 0.2, rightToLeft: true),
                ], .preserveLines)
                Harness.expectEqual(text, "first second")
            }

            Harness.test("sorts rows top to bottom regardless of input order") {
                let text = assemble([
                    line("third", row: 2),
                    line("first", row: 0),
                    line("second", row: 1),
                ], .preserveLines)
                Harness.expectEqual(text, "first\nsecond\nthird")
            }

            Harness.test("reads two columns one after the other, not across the gutter") {
                let text = assemble(columns(), .preserveLines)
                Harness.expectEqual(text,
                                    "Left col line one\nleft col line two.\nRight col line one\nright col line two.")
            }

            Harness.test("joins each column's wrapped lines on their own") {
                let text = assemble(columns(wraps: true), .smartParagraphs)
                Harness.expectEqual(text,
                                    "Left col line one left col line two.\nRight col line one right col line two.")
            }

            Harness.test("with no wrap signal, the move to the next column is a paragraph break") {
                let text = assemble(columns(), .smartParagraphs)
                Harness.expectEqual(text,
                                    "Left col line one left col line two.\n\nRight col line one right col line two.")
            }

            Harness.test("a full-width heading above two columns comes first") {
                let text = assemble([line("A Heading Across Both", row: 0, x: 0.05, width: 0.9)]
                                    + columns(firstRow: 1), .preserveLines)
                Harness.expectEqual(text,
                                    "A Heading Across Both\nLeft col line one\nleft col line two.\n"
                                        + "Right col line one\nright col line two.")
            }

            Harness.test("right-to-left columns read from the right") {
                let text = assemble(columns(rightToLeft: true), .preserveLines)
                Harness.expectEqual(text,
                                    "Right col line one\nright col line two.\nLeft col line one\nleft col line two.")
            }

            Harness.test("a table of short cells still reads a row at a time") {
                let text = assemble([
                    line("Name", row: 0, x: 0.05, width: 0.2),
                    line("Alice", row: 0, x: 0.5, width: 0.3),
                    line("Email", row: 1, x: 0.05, width: 0.2),
                    line("alice@example.com", row: 1, x: 0.5, width: 0.4),
                    line("Plan", row: 2, x: 0.05, width: 0.2),
                    line("Pro", row: 2, x: 0.5, width: 0.2),
                ], .preserveLines)
                Harness.expectEqual(text, "Name Alice\nEmail alice@example.com\nPlan Pro")
            }

            Harness.test("a tall heading beside body lines doesn't swallow a row") {
                // Spans rows 0 to 2, so by its middle it would sit level with "body two".
                let big = line("BIG", row: 2, height: 0.17, x: 0.05, width: 0.25)
                let body = [
                    line("body one", row: 0, x: 0.4, width: 0.5),
                    line("body two", row: 1, x: 0.4, width: 0.5),
                    line("body three", row: 2, x: 0.4, width: 0.5),
                ]
                Harness.expectEqual(assemble(body + [big], .preserveLines),
                                    "BIG\nbody one\nbody two\nbody three")

                var title = big
                title.isTitle = true
                Harness.expectEqual(assemble(body + [title], .smartParagraphs),
                                    "BIG\nbody one body two body three")
            }
        }

        Harness.suite("TextAssembler — edge cases") {
            Harness.test("empty input yields empty output") {
                Harness.expectEqual(assemble([], .smartParagraphs), "")
            }

            Harness.test("blank observations are discarded") {
                let text = assemble([
                    line("real text", row: 0),
                    line("   ", row: 1),
                ], .preserveLines)
                Harness.expectEqual(text, "real text")
            }

            Harness.test("a single line comes back trimmed") {
                Harness.expectEqual(assemble([line("  solo  ", row: 0)], .smartParagraphs), "solo")
            }

            Harness.test("collapses runs of whitespace inside a line") {
                let lines = [line("spaced     out", row: 0)]
                let collapsed = TextAssembler.assemble(
                    lines, options: TextAssemblyOptions(mode: .preserveLines, collapseWhitespace: true))
                Harness.expectEqual(collapsed, "spaced out")
            }

            Harness.test("leaves inner whitespace alone when asked to") {
                let lines = [line("spaced     out", row: 0)]
                let kept = TextAssembler.assemble(
                    lines, options: TextAssemblyOptions(mode: .preserveLines, collapseWhitespace: false))
                Harness.expectEqual(kept, "spaced     out")
            }
        }
    }
}
