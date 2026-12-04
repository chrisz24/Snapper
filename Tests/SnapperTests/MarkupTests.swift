import Foundation
import CoreGraphics
import SnapperKit

enum MarkupTests {

    /// A plain opaque bitmap, built without AppKit so the test needs no window server.
    private static func makeImage(width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(srgbRed: 0.6, green: 0.7, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// A plain white bitmap, so red annotation pixels stand out unambiguously.
    private static func makeWhiteImage(width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Red over the top half, blue over the bottom, so a crop that lands on the wrong half shows.
    /// "Top" is the top as the image is seen: the high end of drawing space, and row 0 as `pixel`
    /// reads it.
    private static func makeSplitImage(width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let half = CGFloat(height) / 2
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: half, width: CGFloat(width), height: half))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: half))
        return context.makeImage()
    }

    /// Opaque noise from a fixed seed, so no two neighbours match and a surviving original pixel
    /// cannot pass for part of a pixelated block. Columns left of `transparentColumns` are left
    /// fully transparent, standing in for a window capture's shadow margin. Built in sRGB, the
    /// renderer's own space, so a pixel that survives comes out byte for byte as it went in.
    private static func makeNoiseImage(width: Int, height: Int, transparentColumns: Int = 0) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = context.data else { return nil }

        let bytes = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
        var state: UInt32 = 0x2545F491
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * context.bytesPerRow + x * 4
                guard x >= transparentColumns else {
                    for channel in 0..<4 { bytes[offset + channel] = 0 }
                    continue
                }
                for channel in 0..<3 {
                    state = state &* 1_664_525 &+ 1_013_904_223
                    // Kept clear of black, which is what a transparent pixel reads back as.
                    bytes[offset + channel] = 16 + UInt8(truncatingIfNeeded: state >> 24) % 224
                }
                bytes[offset + 3] = 255
            }
        }
        return context.makeImage()
    }

    /// One pixel out of a rendered image, as (r, g, b). Nil if it could not be read.
    private static func pixel(_ image: CGImage, x: Int, y: Int) -> (Int, Int, Int)? {
        let width = image.width, height = image.height
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &buffer, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let offset = (y * width + x) * 4
        return (Int(buffer[offset]), Int(buffer[offset + 1]), Int(buffer[offset + 2]))
    }

    static func run() {
        Harness.suite("Markup") {
            Harness.test("a rect is normalised however the drag was made") {
                let downRight = MarkupElement(
                    tool: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 40)],
                    color: .red, lineWidth: 4)
                let upLeft = MarkupElement(
                    tool: .rectangle, points: [CGPoint(x: 60, y: 40), CGPoint(x: 10, y: 10)],
                    color: .red, lineWidth: 4)
                Harness.expectEqual(downRight.rect, CGRect(x: 10, y: 10, width: 50, height: 30))
                Harness.expectEqual(upLeft.rect, downRight.rect, "drag direction must not matter")
            }

            Harness.test("an empty element has a zero rect rather than crashing") {
                let empty = MarkupElement(tool: .arrow, points: [], color: .red, lineWidth: 3)
                Harness.expectEqual(empty.rect, .zero)
            }

            guard let base = makeImage(width: 200, height: 120) else {
                Harness.test("build a base image") { Harness.expect(false, "could not create bitmap") }
                return
            }

            Harness.test("rendering without a crop preserves the original size") {
                let elements = [
                    MarkupElement(tool: .arrow, points: [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 90)],
                                  color: .red, lineWidth: 4),
                    MarkupElement(tool: .rectangle, points: [CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 80)],
                                  color: .blue, lineWidth: 3),
                    MarkupElement(tool: .highlight, points: [CGPoint(x: 5, y: 5), CGPoint(x: 60, y: 30)],
                                  color: .yellow, lineWidth: 2),
                ]
                let output = MarkupRenderer.render(
                    base: base, elements: elements, inProgress: nil, cropRect: nil, pixelated: nil)
                Harness.expect(output != nil, "renderer returned nil")
                Harness.expectEqual(output?.width, 200)
                Harness.expectEqual(output?.height, 120)
            }

            Harness.test("a crop trims the exported image") {
                let output = MarkupRenderer.render(
                    base: base, elements: [], inProgress: nil,
                    cropRect: CGRect(x: 20, y: 10, width: 100, height: 60), pixelated: nil)
                Harness.expectEqual(output?.width, 100)
                Harness.expectEqual(output?.height, 60)
            }

            Harness.test("a crop reaching past the edge is clamped, not refused") {
                let output = MarkupRenderer.render(
                    base: base, elements: [], inProgress: nil,
                    cropRect: CGRect(x: 150, y: 80, width: 400, height: 400), pixelated: nil)
                Harness.expectEqual(output?.width, 50)
                Harness.expectEqual(output?.height, 40)
            }

            Harness.test("a degenerate crop falls back to the full image") {
                let output = MarkupRenderer.render(
                    base: base, elements: [], inProgress: nil,
                    cropRect: CGRect(x: 10, y: 10, width: 0, height: 0), pixelated: nil)
                Harness.expectEqual(output?.width, 200)
            }

            Harness.test("a crop exports the half it was drawn on, not its mirror image") {
                // The crop is held in drawing space, which counts up from the bottom, while
                // `CGImage.cropping(to:)` counts down from the top. Size-only checks passed while
                // every off-centre crop exported the wrong part of the image.
                let split = try Harness.require(makeSplitImage(width: 200, height: 120), "a split test image")
                let top = MarkupRenderer.render(
                    base: split, elements: [], inProgress: nil,
                    cropRect: CGRect(x: 0, y: 60, width: 200, height: 60), pixelated: nil)
                let bottom = MarkupRenderer.render(
                    base: split, elements: [], inProgress: nil,
                    cropRect: CGRect(x: 0, y: 0, width: 200, height: 60), pixelated: nil)
                guard let top, let bottom else {
                    Harness.expect(false, "nothing rendered")
                    return
                }
                for (x, y) in [(0, 0), (100, 30), (199, 59)] {
                    if let (r, _, b) = pixel(top, x: x, y: y) {
                        Harness.expect(r > 200 && b < 60, "top crop at (\(x), \(y)) is not red: r\(r) b\(b)")
                    }
                    if let (r, _, b) = pixel(bottom, x: x, y: y) {
                        Harness.expect(b > 200 && r < 60, "bottom crop at (\(x), \(y)) is not blue: r\(r) b\(b)")
                    }
                }
            }

            Harness.test("redaction without Core Image still covers the region") {
                // The fallback path must not silently leave the pixels readable.
                let output = MarkupRenderer.render(
                    base: base,
                    elements: [MarkupElement(tool: .redact, points: [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 60)],
                                             color: .black, lineWidth: 1)],
                    inProgress: nil, cropRect: nil, pixelated: nil)
                Harness.expect(output != nil)
                // Its middle, (50, 35) in drawing space, is row 85 from the top of a 120px image.
                if let output, let (r, g, b) = pixel(output, x: 50, y: 85) {
                    Harness.expect(r < 40 && g < 40 && b < 40, "the fallback block is not solid: rgb(\(r), \(g), \(b))")
                }
            }

            // Every edge pixel of the image once, as (x, y) for `pixel`. The far edges are the ones
            // that leaked — blocks there sampled outside the image — but all four are cheap to check.
            func edges(of image: CGImage) -> [(Int, Int)] {
                let w = image.width, h = image.height
                let columns = (0..<h).flatMap { [(0, $0), (w - 1, $0)] }
                let rows = (1..<(w - 1)).flatMap { [($0, 0), ($0, h - 1)] }
                return columns + rows
            }

            for (width, height) in [(100, 100), (101, 90)] {
                Harness.test("a redaction leaves no original pixel along the edges of a \(width)×\(height) image") {
                    // CIPixellate fills each block from a sample at its centre. Where the width or
                    // height does not divide by the block size, the last blocks' centres fall off
                    // the image, and those blocks came back empty — leaving a strip of the original
                    // as wide as the remainder, plainly readable beside the redaction.
                    guard let noise = makeNoiseImage(width: width, height: height),
                          let pixelated = MarkupRenderer.pixelate(noise),
                          let output = MarkupRenderer.render(
                            base: noise,
                            elements: [MarkupElement(tool: .redact,
                                                     points: [.zero, CGPoint(x: width, y: height)],
                                                     color: .black, lineWidth: 1)],
                            inProgress: nil, cropRect: nil, pixelated: pixelated)
                    else {
                        Harness.expect(false, "nothing rendered")
                        return
                    }
                    // One pixel may match, and it is not a leak: the far corner's block samples
                    // from beyond both edges, and clamping brings that sample back to exactly the
                    // corner pixel, so the block wears that pixel's colour — one colour per block,
                    // as everywhere else. Every other sample lands between pixels and blends them.
                    let farCorner = (width - 1, 0)
                    let survivors = edges(of: noise).filter { x, y in
                        guard (x, y) != farCorner,
                              let after = pixel(output, x: x, y: y),
                              let before = pixel(noise, x: x, y: y) else { return false }
                        return after == before
                    }
                    Harness.expect(survivors.isEmpty,
                                   "\(survivors.count) original pixels survived, first at \(survivors.first.map { "\($0)" } ?? "")")
                }
            }

            Harness.test("a redaction replaces pixels next to a transparent margin, not just covers them") {
                // A window capture's shadow margin is transparent, so blocks sampled from it are
                // transparent too. Drawn over the original, one reaching into the window beside it
                // showed the window through. Columns 0–24 are the margin here; the block spanning
                // 14–27 samples at 21, so columns 25–27 are window content under an empty block.
                guard let noise = makeNoiseImage(width: 100, height: 98, transparentColumns: 25),
                      let pixelated = MarkupRenderer.pixelate(noise),
                      let output = MarkupRenderer.render(
                        base: noise,
                        elements: [MarkupElement(tool: .redact, points: [.zero, CGPoint(x: 100, y: 98)],
                                                 color: .black, lineWidth: 1)],
                        inProgress: nil, cropRect: nil, pixelated: pixelated)
                else {
                    Harness.expect(false, "nothing rendered")
                    return
                }
                var survivors = 0
                for x in 25...27 {
                    for y in 0..<98 {
                        guard let after = pixel(output, x: x, y: y),
                              let before = pixel(noise, x: x, y: y) else { continue }
                        if after == before { survivors += 1 }
                    }
                }
                Harness.expectEqual(survivors, 0, "window pixels showed through the redaction")
            }

            Harness.test("pixelate produces an image of the same size") {
                let pixelated = MarkupRenderer.pixelate(base, blockSize: 10)
                Harness.expect(pixelated != nil, "pixelate returned nil")
                Harness.expectEqual(pixelated?.width, 200)
                Harness.expectEqual(pixelated?.height, 120)
            }

            Harness.test("a thick arrow has no hole where the shaft meets the head") {
                // The shaft and the head overlap. Filled as one path, their subpaths wind in
                // opposite directions there and the non-zero rule cancels the overlap out, leaving
                // a white notch straight across the arrow — visible at large line widths only,
                // which is exactly how it shipped unnoticed.
                //
                // A 100px-tall image with the arrow at y=50 is unaffected by the context's vertical
                // flip, so the sample points hold whichever way up it is drawn.
                let white = try Harness.require(makeWhiteImage(width: 200, height: 100), "a white test image")
                let arrow = MarkupElement(
                    tool: .arrow,
                    points: [CGPoint(x: 20, y: 50), CGPoint(x: 180, y: 50)],
                    color: .red, lineWidth: 14)
                guard let output = MarkupRenderer.render(
                    base: white, elements: [arrow], inProgress: nil,
                    cropRect: nil, pixelated: nil) else {
                    Harness.expect(false, "nothing rendered")
                    return
                }
                // headLength = max(12, 14 * 4) = 56; the join sits 0.62 of that back from the tip.
                for x in [143, 146, 150] {
                    guard let (r, g, b) = pixel(output, x: x, y: 50) else { continue }
                    Harness.expect(!(r > 240 && g > 240 && b > 240),
                                   "white gap at x=\(x): rgb(\(r), \(g), \(b))")
                }
            }

            Harness.test("an arrow is thinner at the tail than at the head") {
                // The taper itself: sample near the tail and near the head base.
                let white = try Harness.require(makeWhiteImage(width: 200, height: 100), "a white test image")
                let arrow = MarkupElement(
                    tool: .arrow,
                    points: [CGPoint(x: 20, y: 50), CGPoint(x: 180, y: 50)],
                    color: .red, lineWidth: 14)
                let output = try Harness.require(MarkupRenderer.render(
                    base: white, elements: [arrow], inProgress: nil,
                    cropRect: nil, pixelated: nil), "a rendered arrow")

                func thickness(atX x: Int) -> Int {
                    (0..<100).filter { y in
                        guard let (r, g, b) = pixel(output, x: x, y: y) else { return false }
                        return !(r > 240 && g > 240 && b > 240)
                    }.count
                }
                let tail = thickness(atX: 25)
                let base = thickness(atX: 140)
                Harness.expect(tail < base, "tail \(tail)px is not thinner than the head end \(base)px")
                Harness.expect(tail >= 1, "the tail vanished entirely")
            }

            Harness.test("in-progress elements are drawn alongside committed ones") {
                let output = MarkupRenderer.render(
                    base: base, elements: [],
                    inProgress: MarkupElement(tool: .freehand,
                                              points: [CGPoint(x: 1, y: 1), CGPoint(x: 50, y: 50)],
                                              color: .green, lineWidth: 5),
                    cropRect: nil, pixelated: nil)
                Harness.expect(output != nil)
            }
        }

        Harness.suite("Markup — placing a shape by clicking") {
            guard let base = makeImage(width: 200, height: 120) else {
                Harness.expect(false, "could not set up a test image")
                return
            }

            func model(_ tool: MarkupTool) -> MarkupModel {
                MainActor.assumeIsolated {
                    let m = MarkupModel(base: base, scale: 2)
                    m.tool = tool
                    return m
                }
            }

            Harness.test("the first click anchors the shape without committing it") {
                MainActor.assumeIsolated {
                    let m = model(.arrow)
                    m.handleClick(at: CGPoint(x: 20, y: 30))
                    Harness.expect(m.anchor == CGPoint(x: 20, y: 30), "anchor not set")
                    Harness.expect(m.elements.isEmpty, "committed too early")
                    Harness.expect(m.inProgress != nil, "nothing to see while it waits")
                }
            }

            Harness.test("the second click commits it from the anchor") {
                MainActor.assumeIsolated {
                    let m = model(.arrow)
                    m.handleClick(at: CGPoint(x: 20, y: 30))
                    m.handleClick(at: CGPoint(x: 90, y: 80))
                    Harness.expectEqual(m.elements.count, 1)
                    // The tail is where the first click landed — the whole point of the feature.
                    Harness.expect(m.elements.first?.points.first == CGPoint(x: 20, y: 30),
                                   "the shape does not start where it was anchored")
                    Harness.expect(m.elements.first?.points.last == CGPoint(x: 90, y: 80))
                    Harness.expect(m.anchor == nil, "anchor left armed after committing")
                    Harness.expect(m.inProgress == nil)
                }
            }

            Harness.test("the preview follows the pointer between the two clicks") {
                MainActor.assumeIsolated {
                    let m = model(.line)
                    m.handleClick(at: CGPoint(x: 10, y: 10))
                    m.moveAnchoredEnd(to: CGPoint(x: 60, y: 40))
                    Harness.expect(m.inProgress?.points.last == CGPoint(x: 60, y: 40))
                    Harness.expect(m.elements.isEmpty, "a preview is not a commitment")
                }
            }

            Harness.test("clicking the same spot again abandons it") {
                MainActor.assumeIsolated {
                    let m = model(.rectangle)
                    m.handleClick(at: CGPoint(x: 40, y: 40))
                    m.handleClick(at: CGPoint(x: 41, y: 41))
                    Harness.expect(m.anchor == nil, "still armed")
                    Harness.expect(m.elements.isEmpty, "committed a shape too small to see")
                }
            }

            Harness.test("changing tool abandons a half-placed shape") {
                MainActor.assumeIsolated {
                    let m = model(.arrow)
                    m.handleClick(at: CGPoint(x: 15, y: 15))
                    m.tool = .ellipse
                    Harness.expect(m.anchor == nil, "the anchor outlived its tool")
                    Harness.expect(m.inProgress == nil)
                }
            }

            Harness.test("freehand and text are not placed this way") {
                MainActor.assumeIsolated {
                    for tool in [MarkupTool.freehand, .text] {
                        let m = model(tool)
                        m.handleClick(at: CGPoint(x: 20, y: 20))
                        Harness.expect(m.anchor == nil, "\(tool.rawValue) should need a drag")
                    }
                }
            }

            Harness.test("crop is left to dragging") {
                // Its preview and its committed value are the same state, so a half-placed crop
                // would look exactly like a real one.
                Harness.expect(!MarkupTool.crop.supportsClickAnchor)
                Harness.expect(MarkupTool.arrow.supportsClickAnchor)
            }

            Harness.test("Place draws the shape last used, never itself") {
                MainActor.assumeIsolated {
                    let m = model(.rectangle)
                    m.handleClick(at: CGPoint(x: 10, y: 10))
                    m.handleClick(at: CGPoint(x: 70, y: 50))          // a rectangle is now the last shape
                    m.tool = .place
                    m.handleClick(at: CGPoint(x: 100, y: 20))
                    m.handleClick(at: CGPoint(x: 150, y: 90))
                    Harness.expectEqual(m.elements.count, 2)
                    // The invariant: an element carrying `.place` would be undrawable.
                    Harness.expect(!m.elements.contains { $0.tool == .place },
                                   "committed the stand-in instead of a real shape")
                    Harness.expectEqual(m.elements.last?.tool, .rectangle)
                }
            }

            Harness.test("Place follows the shape you switch to") {
                MainActor.assumeIsolated {
                    let m = model(.place)
                    Harness.expectEqual(m.effectiveTool, .arrow, "should start on the arrow")
                    m.tool = .ellipse
                    m.handleClick(at: CGPoint(x: 10, y: 10))
                    m.handleClick(at: CGPoint(x: 60, y: 60))
                    m.tool = .place
                    Harness.expectEqual(m.effectiveTool, .ellipse, "did not remember the ellipse")
                }
            }

            Harness.test("shape names read correctly mid-sentence") {
                Harness.expectEqual(MarkupTool.arrow.titleWithArticle, "an arrow")
                Harness.expectEqual(MarkupTool.ellipse.titleWithArticle, "an ellipse")
                Harness.expectEqual(MarkupTool.rectangle.titleWithArticle, "a rectangle")
                Harness.expectEqual(MarkupTool.line.titleWithArticle, "a line")
            }

            Harness.test("Place is offered for two-point shapes only") {
                for shape in MarkupTool.placeableShapes {
                    Harness.expect(shape.supportsClickAnchor, "\(shape.rawValue) cannot be clicked")
                    Harness.expect(!shape.placesLastShape, "the stand-in stands in for itself")
                }
                // Freehand needs a path, text needs typing, crop shares state with its preview.
                for excluded in [MarkupTool.freehand, .text, .crop] {
                    Harness.expect(!MarkupTool.placeableShapes.contains(excluded),
                                   "\(excluded.rawValue) should not be placeable")
                }
                Harness.expect(MarkupTool.allCases.contains(.place), "not in the palette")
            }

            Harness.test("an untouched image reports nothing to carry back") {
                MainActor.assumeIsolated {
                    let m = model(.arrow)
                    Harness.expect(!m.hasEdits)
                    m.handleClick(at: CGPoint(x: 10, y: 10))
                    Harness.expect(!m.hasEdits, "an unfinished shape is not an edit")
                    m.handleClick(at: CGPoint(x: 80, y: 60))
                    Harness.expect(m.hasEdits, "a committed shape should be carried back")
                }
            }

            let crop = CGRect(x: 20, y: 20, width: 100, height: 60)

            Harness.test("a crop can be undone and redone") {
                MainActor.assumeIsolated {
                    let m = model(.crop)
                    m.setCrop(crop)
                    m.undo()
                    Harness.expect(m.cropRect == nil, "⌘Z left the crop in place")
                    m.redo()
                    Harness.expect(m.cropRect == crop, "redo did not bring the crop back")
                }
            }

            Harness.test("undoing Clear brings back the crop along with the shapes") {
                MainActor.assumeIsolated {
                    let m = model(.arrow)
                    m.handleClick(at: CGPoint(x: 10, y: 10))
                    m.handleClick(at: CGPoint(x: 90, y: 70))
                    m.setCrop(crop)
                    m.clearAll()
                    m.undo()
                    Harness.expectEqual(m.elements.count, 1)
                    Harness.expect(m.cropRect == crop, "the crop was lost")
                    // And one more step goes back to before the crop, with the arrow still there.
                    m.undo()
                    Harness.expect(m.cropRect == nil)
                    Harness.expectEqual(m.elements.count, 1)
                }
            }

            Harness.test("a crop drag lands as one undo step") {
                MainActor.assumeIsolated {
                    let m = model(.crop)
                    m.setCrop(crop)
                    for x in stride(from: 50, through: 150, by: 10) {
                        m.dragCrop(from: CGPoint(x: 40, y: 30), to: CGPoint(x: CGFloat(x), y: 90))
                    }
                    Harness.expect(m.cropRect == crop, "the crop changed before the drag ended")
                    Harness.expect(m.displayedCrop == CGRect(x: 40, y: 30, width: 110, height: 60),
                                   "the marquee does not follow the drag")
                    m.endCropDrag()
                    Harness.expect(m.cropRect == CGRect(x: 40, y: 30, width: 110, height: 60))
                    Harness.expect(m.pendingCrop == nil)
                    m.undo()
                    Harness.expect(m.cropRect == crop, "one undo should restore the previous crop")
                }
            }

            Harness.test("a wobbly click with the crop tool leaves the crop alone") {
                MainActor.assumeIsolated {
                    let m = model(.crop)
                    m.setCrop(crop)
                    m.dragCrop(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 63, y: 61))
                    m.endCropDrag()
                    Harness.expect(m.cropRect == crop, "a 3px slip replaced the crop")
                    Harness.expect(m.displayedCrop == crop)
                    m.undo()
                    Harness.expect(m.cropRect == nil, "the slip left an undo step of its own")
                }
            }

            Harness.test("typed text counts before Return is pressed") {
                MainActor.assumeIsolated {
                    guard let white = makeWhiteImage(width: 200, height: 100) else {
                        Harness.expect(false, "could not set up a white test image")
                        return
                    }
                    let m = MarkupModel(base: white, scale: 2)
                    m.tool = .text
                    m.beginText(at: CGPoint(x: 20, y: 40))
                    Harness.expect(!m.hasEdits, "an empty text box is not an edit")
                    m.pendingText = "   "
                    Harness.expect(!m.hasEdits, "nor is one holding only spaces")
                    m.pendingText = "Hello"
                    Harness.expect(m.hasEdits, "closing now would drop the text")

                    // Drawn at y=40 in drawing space at 20pt, so it sits in rows ~40–60 from the
                    // top. Any ink there means the text made it into the export.
                    guard let flat = m.flattened() else {
                        Harness.expect(false, "nothing rendered")
                        return
                    }
                    let inked = stride(from: 20, to: 80, by: 2).contains { x in
                        stride(from: 34, to: 64, by: 2).contains { y in
                            guard let (r, g, b) = pixel(flat, x: x, y: y) else { return false }
                            return !(r > 240 && g > 240 && b > 240)
                        }
                    }
                    Harness.expect(inked, "the export left out the unconfirmed text")
                }
            }

            Harness.test("clicking elsewhere keeps the text rather than discarding it") {
                MainActor.assumeIsolated {
                    let m = model(.text)
                    m.beginText(at: CGPoint(x: 20, y: 40))
                    m.pendingText = "First"
                    m.beginText(at: CGPoint(x: 120, y: 80))
                    Harness.expectEqual(m.elements.count, 1)
                    Harness.expectEqual(m.elements.first?.text, "First")
                    Harness.expect(m.elements.first?.points.first == CGPoint(x: 20, y: 40),
                                   "kept at the wrong place")
                    Harness.expect(m.pendingTextOrigin == CGPoint(x: 120, y: 80), "no new box opened")
                    Harness.expectEqual(m.pendingText, "")

                    // Moving to another tool finishes the box too.
                    m.pendingText = "Second"
                    m.tool = .arrow
                    Harness.expectEqual(m.elements.count, 2)
                    Harness.expect(m.pendingTextOrigin == nil, "the box outlived its tool")

                    // And an empty box leaves nothing behind.
                    m.tool = .text
                    m.beginText(at: CGPoint(x: 50, y: 50))
                    m.commitPendingText()
                    Harness.expectEqual(m.elements.count, 2)
                }
            }
        }

        editing()
        styles()
        canvas()
    }

    private static func editing() {
        Harness.suite("Markup — selecting and changing annotations") {
            guard let base = makeWhiteImage(width: 400, height: 300) else { return }
            func model(_ tool: MarkupTool) -> MarkupModel {
                MainActor.assumeIsolated {
                    let m = MarkupModel(base: base, scale: 1)
                    m.tool = tool
                    return m
                }
            }
            @MainActor func drag(_ m: MarkupModel, _ a: CGPoint, _ b: CGPoint, _ modifiers: MarkupModifiers = []) {
                m.beginDrag(at: a, tolerance: 6, modifiers: modifiers)
                m.continueDrag(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), modifiers: modifiers)
                m.continueDrag(to: b, modifiers: modifiers)
                m.endDrag()
            }
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

            Harness.test("an annotation is moved by dragging it, as one undo step") {
                MainActor.assumeIsolated {
                    let m = model(.rectangle)
                    drag(m, p(50, 50), p(150, 120))
                    m.tool = .select
                    drag(m, p(50, 80), p(90, 100))
                    Harness.expectEqual(m.elements.first?.rect, CGRect(x: 90, y: 70, width: 100, height: 70))
                    m.undo()
                    Harness.expectEqual(m.elements.first?.rect, CGRect(x: 50, y: 50, width: 100, height: 70))
                }
            }

            Harness.test("a corner handle resizes, and the opposite corner stays put") {
                MainActor.assumeIsolated {
                    let m = model(.rectangle)
                    drag(m, p(50, 50), p(150, 120))
                    m.tool = .select
                    m.click(at: p(50, 80), tolerance: 6)
                    Harness.expect(m.selected != nil, "nothing selected")
                    drag(m, p(150, 120), p(200, 200))
                    Harness.expectEqual(m.elements.first?.rect, CGRect(x: 50, y: 50, width: 150, height: 150))
                }
            }

            Harness.test("⌥-drag leaves the original and moves a copy") {
                MainActor.assumeIsolated {
                    let m = model(.filledRectangle)
                    drag(m, p(50, 50), p(100, 100))
                    m.tool = .select
                    drag(m, p(75, 75), p(175, 75), .option)
                    Harness.expectEqual(m.elements.map(\.rect.minX), [50, 150])
                    Harness.expect(m.elements[0].id != m.elements[1].id, "the copy shares its original's identity")
                }
            }

            Harness.test("⌘ picks things up without leaving the drawing tool") {
                MainActor.assumeIsolated {
                    let m = model(.arrow)
                    drag(m, p(50, 50), p(150, 50))
                    m.click(at: p(100, 50), tolerance: 6, modifiers: .command)
                    Harness.expect(m.selected != nil)
                    Harness.expectEqual(m.tool, .arrow)
                    Harness.expect(m.anchor == nil, "it also started an arrow")
                }
            }

            Harness.test("restyling a selection leaves the next annotation alone") {
                MainActor.assumeIsolated {
                    let m = model(.rectangle)
                    drag(m, p(50, 50), p(150, 120))
                    m.select(m.elements[0].id)
                    m.setColor(.blue)
                    m.setColor(.green)
                    Harness.expectEqual(m.elements[0].color, .green)
                    Harness.expectEqual(m.color, .red)
                    m.undo()
                    Harness.expectEqual(m.elements.first?.color, .red, "trying two colours took two undos")
                }
            }

            Harness.test("keys pick tools, sizes and delete — but not while typing") {
                MainActor.assumeIsolated {
                    let m = model(.arrow)
                    for tool in MarkupTool.palette {
                        _ = m.handleKey(String(tool.key ?? "?"), keyCode: 0, modifiers: [])
                        Harness.expectEqual(m.tool, tool)
                    }
                    let keys = MarkupTool.palette.compactMap(\.key)
                    Harness.expectEqual(Set(keys).count, MarkupTool.palette.count, "two tools share a key")
                    Harness.expect(!keys.contains("g"), "G opens the background panel")

                    m.tool = .rectangle
                    _ = m.handleKey("3", keyCode: 20, modifiers: [])
                    Harness.expectEqual(m.lineWidth, MarkupStyle.sizes[2])
                    drag(m, p(50, 50), p(150, 120))
                    m.select(m.elements[0].id)
                    Harness.expect(m.handleKey("", keyCode: 51, modifiers: []))
                    Harness.expect(m.elements.isEmpty)
                    Harness.expect(!m.handleKey("", keyCode: 51, modifiers: []), "⌫ with nothing selected")

                    m.tool = .text
                    m.click(at: p(50, 100), tolerance: 6)
                    Harness.expect(!m.handleKey("r", keyCode: 15, modifiers: []), "a letter being typed changed the tool")
                    Harness.expectEqual(m.tool, .text)
                    Harness.expect(m.handleKey("", keyCode: 53, modifiers: []), "Esc should finish the text, not close")
                    Harness.expect(m.pendingTextOrigin == nil)
                    Harness.expect(!m.handleKey("", keyCode: 53, modifiers: []), "Esc should now close the editor")
                }
            }

            Harness.test("text can be edited again in place, and emptied to remove it") {
                MainActor.assumeIsolated {
                    let m = model(.text)
                    m.beginText(at: p(50, 100))
                    m.pendingText = "Frist"
                    m.commitPendingText()
                    m.editText(m.elements[0])
                    m.pendingText = "First"
                    Harness.expectEqual(m.elements.count, 1)
                    m.commitPendingText()
                    Harness.expectEqual(m.elements.map(\.text), ["First"])
                    m.undo()
                    Harness.expectEqual(m.elements.map(\.text), ["Frist"])
                    m.editText(m.elements[0])
                    m.pendingText = ""
                    m.commitPendingText()
                    Harness.expect(m.elements.isEmpty)
                }
            }

            Harness.test("a curved arrow keeps its bend when an end moves") {
                var style = MarkupStyle()
                style.arrow = .curved
                let arrow = MarkupElement(tool: .arrow, points: [p(0, 0), p(50, 30), p(100, 0)],
                                          color: .red, lineWidth: 4, style: style)
                let longer = arrow.resized(.end, to: p(200, 0), constrain: false)
                Harness.expectEqual(longer.points, [p(0, 0), p(100, 60), p(200, 0)])
            }

            Harness.test("Shift squares boxes and straightens lines") {
                MainActor.assumeIsolated {
                    let m = model(.rectangle)
                    drag(m, p(50, 50), p(150, 80), .shift)
                    Harness.expectEqual(m.elements[0].rect.size, CGSize(width: 100, height: 100))
                    m.tool = .line
                    drag(m, p(50, 50), p(150, 58), .shift)
                    Harness.expect(abs((m.elements[1].points.last?.y ?? 0) - 50) < 0.001)
                }
            }

            Harness.test("a crop is adjusted by its edges and moved by its middle") {
                MainActor.assumeIsolated {
                    let m = model(.crop)
                    drag(m, p(100, 100), p(200, 200))
                    drag(m, p(200, 150), p(250, 150))
                    Harness.expectEqual(m.cropRect, CGRect(x: 100, y: 100, width: 150, height: 100))
                    drag(m, p(150, 150), p(900, 150))
                    Harness.expectEqual(m.cropRect, CGRect(x: 250, y: 100, width: 150, height: 100), "left the image")
                    m.setCropRatio(.square)
                    Harness.expectEqual(m.cropRect?.size, CGSize(width: 100, height: 100))
                    m.setCrop(nil)
                    drag(m, p(300, 50), p(900, 100))
                    Harness.expectEqual(m.cropRect, CGRect(x: 300, y: 50, width: 100, height: 100),
                                        "a held shape should stop at the edge, still that shape")
                }
            }
        }
    }

    private static func styles() {
        Harness.suite("Markup — styles") {
            guard let white = makeWhiteImage(width: 200, height: 200) else { return }
            func render(_ elements: [MarkupElement], on image: CGImage? = nil) -> CGImage? {
                MarkupRenderer.render(base: image ?? white, elements: elements, inProgress: nil,
                                      cropRect: nil, pixelated: nil)
            }
            func isWhite(_ image: CGImage?, _ x: Int, _ y: Int) -> Bool {
                guard let image, let (r, g, b) = pixel(image, x: x, y: y) else { return false }
                return r > 240 && g > 240 && b > 240
            }

            Harness.test("every arrow style draws from its tail to its head") {
                for arrow in MarkupStyle.Arrow.allCases {
                    var style = MarkupStyle()
                    style.arrow = arrow
                    let bend = CGPoint(x: 100, y: 100)
                    let output = render([MarkupElement(
                        tool: .arrow,
                        points: [CGPoint(x: 20, y: 100)] + (arrow == .curved ? [bend] : []) + [CGPoint(x: 180, y: 100)],
                        color: .red, lineWidth: 8, style: style)])
                    for x in [26, 100, 174] {
                        Harness.expect(!isWhite(output, x, 100), "\(arrow.rawValue): nothing at x=\(x)")
                    }
                    // Only the double-headed one is wide at the tail.
                    Harness.expectEqual(!isWhite(output, 44, 109), arrow == .double, "\(arrow.rawValue) tail")
                }
            }

            Harness.test("a spotlight darkens everything but itself, overlaps included") {
                let output = render([
                    MarkupElement(tool: .spotlight, points: [CGPoint(x: 40, y: 40), CGPoint(x: 120, y: 120)],
                                  color: .red, lineWidth: 4),
                    MarkupElement(tool: .spotlight, points: [CGPoint(x: 80, y: 80), CGPoint(x: 160, y: 160)],
                                  color: .red, lineWidth: 4),
                ])
                Harness.expect(!isWhite(output, 10, 10), "outside is not dimmed")
                for (x, y) in [(60, 140), (100, 100), (140, 60)] {
                    Harness.expect(isWhite(output, x, y), "dimmed at (\(x), \(y))")
                }
            }

            Harness.test("every redaction style hides what is under it") {
                guard let noise = makeNoiseImage(width: 200, height: 200) else { return }
                for redaction in MarkupStyle.Redaction.allCases {
                    MainActor.assumeIsolated {
                        let m = MarkupModel(base: noise, scale: 1)
                        m.tool = .redact
                        m.style.redaction = redaction
                        m.handleClick(at: CGPoint(x: 0, y: 0))
                        m.handleClick(at: CGPoint(x: 200, y: 200))
                        guard let output = m.flattened() else {
                            Harness.expect(false, "nothing rendered")
                            return
                        }
                        var survivors = 0
                        for x in stride(from: 1, to: 200, by: 9) {
                            for y in stride(from: 1, to: 200, by: 9) {
                                guard let after = pixel(output, x: x, y: y), let before = pixel(noise, x: x, y: y) else { continue }
                                if after == before { survivors += 1 }
                            }
                        }
                        Harness.expect(survivors <= 1, "\(redaction.rawValue): \(survivors) pixels survived")
                    }
                }
            }

            Harness.test("a redaction covers an added picture too") {
                guard let noise = makeNoiseImage(width: 100, height: 100) else { return }
                MainActor.assumeIsolated {
                    let m = MarkupModel(base: white, scale: 1)
                    m.insert(noise, .onTop)
                    m.tool = .redact
                    m.handleClick(at: CGPoint(x: 0, y: 0))
                    m.handleClick(at: CGPoint(x: 200, y: 200))
                    guard let output = m.flattened(), let before = pixel(noise, x: 50, y: 50),
                          let after = pixel(output, x: 100, y: 100) else { return }
                    Harness.expect(after != before, "the picture shows through")
                    Harness.expect(after != (255, 255, 255), "the picture vanished instead of being pixelated")
                }
            }

            Harness.test("counters number themselves, from wherever they are told to") {
                MainActor.assumeIsolated {
                    let m = MarkupModel(base: white, scale: 1)
                    m.tool = .counter
                    for x in [40, 100, 160] { m.click(at: CGPoint(x: x, y: 100), tolerance: 4) }
                    Harness.expectEqual(m.elements.count, 3)
                    let before = m.flattened().flatMap { pixel($0, x: 100, y: 100) }
                    m.setCounterStart(0)
                    Harness.expectEqual(m.counterStart, 0)
                    m.undo()
                    Harness.expectEqual(m.counterStart, 1)
                    Harness.expect(before != nil)
                }
            }

            Harness.test("the highlighter takes in whole words, as tall as their line") {
                let lines = [
                    [CGRect(x: 10, y: 100, width: 40, height: 20), CGRect(x: 60, y: 102, width: 50, height: 16)],
                    [CGRect(x: 10, y: 60, width: 80, height: 20)],
                ]
                let hit = MarkupGeometry.highlight(from: CGPoint(x: 30, y: 110), to: CGPoint(x: 70, y: 140), lines: lines)
                Harness.expect((hit?.minX ?? 99) < 10 && (hit?.maxX ?? 0) > 110, "words were cut: \(String(describing: hit))")
                Harness.expect((hit?.minY ?? 0) > 80, "spilled onto the next line")
                Harness.expect(MarkupGeometry.highlight(from: CGPoint(x: 30, y: 200), to: CGPoint(x: 70, y: 110),
                                                        lines: lines) == nil, "started on no line at all")
            }

            Harness.test("preferences survive a round trip, and rubbish falls back to the defaults") {
                var preferences = MarkupPreferences()
                preferences.style.arrow = .curved
                preferences.background.fill = .image(path: "/tmp/a.png")
                preferences.presets = [.init(name: "Docs", background: MarkupBackground())]
                Harness.expectEqual(MarkupPreferences(data: preferences.data), preferences)
                Harness.expectEqual(MarkupPreferences(data: Data("x".utf8)).size, MarkupPreferences().size)
            }
        }
    }

    private static func canvas() {
        Harness.suite("Markup — canvas and background") {
            guard let split = makeSplitImage(width: 200, height: 120) else { return }
            func isRed(_ image: CGImage?, _ x: Int, _ y: Int) -> Bool {
                guard let image, let (r, _, b) = pixel(image, x: x, y: y) else { return false }
                return r > 200 && b < 60
            }

            Harness.test("turning right puts the top on the right, annotations with it") {
                MainActor.assumeIsolated {
                    let m = MarkupModel(base: split, scale: 1)
                    m.commit(MarkupElement(tool: .filledRectangle, points: [CGPoint(x: 0, y: 100), CGPoint(x: 20, y: 120)],
                                           color: .black, lineWidth: 1))
                    m.turn(.right)
                    let output = m.flattened()
                    Harness.expectEqual(output?.width, 120)
                    Harness.expectEqual(output?.height, 200)
                    Harness.expect(isRed(output, 110, 100) && !isRed(output, 10, 100), "the wrong way round")
                    // Drawn over the top left corner, which is now the top right.
                    Harness.expect(output.flatMap { pixel($0, x: 110, y: 10) }.map { $0.0 < 40 } ?? false, "left behind")
                    m.undo()
                    Harness.expectEqual(m.imageSize, CGSize(width: 200, height: 120))
                    m.turn(.right); m.turn(.left)
                    Harness.expectEqual(m.elements.first?.rect, CGRect(x: 0, y: 100, width: 20, height: 20))
                }
            }

            Harness.test("flipping and resizing") {
                MainActor.assumeIsolated {
                    let m = MarkupModel(base: split, scale: 1)
                    m.turn(.flipVertical)
                    Harness.expect(isRed(m.flattened(), 100, 110))
                    m.resize(toWidth: 100)
                    Harness.expectEqual(m.flattened()?.width, 100)
                    Harness.expectEqual(m.flattened()?.height, 60)
                    Harness.expect(m.hasEdits, "a resize on its own must be kept")
                }
            }

            Harness.test("a picture added beside another makes room for itself") {
                guard let white = makeWhiteImage(width: 50, height: 200) else { return }
                MainActor.assumeIsolated {
                    for (placement, width, height) in [
                        (MarkupModel.Placement.left, 250, 200), (.right, 250, 200), (.above, 200, 320), (.below, 200, 320),
                    ] {
                        let m = MarkupModel(base: split, scale: 1)
                        m.insert(white, placement)
                        let output = m.flattened()
                        Harness.expectEqual(output?.width, width)
                        Harness.expectEqual(output?.height, height)
                        let spot = switch placement {
                        case .left: (25, 100)
                        case .right: (225, 100)
                        case .above: (25, 100)
                        default: (25, 220)
                        }
                        Harness.expect(output.flatMap { pixel($0, x: spot.0, y: spot.1) }.map { $0 == (255, 255, 255) } ?? false,
                                       "not where it was put: \(placement)")
                        m.undo()
                        Harness.expectEqual(m.imageSize, CGSize(width: 200, height: 120))
                        Harness.expect(!m.hasEdits)
                    }
                }
            }

            Harness.test("a background adds padding, holds its shape and is undone in one step") {
                MainActor.assumeIsolated {
                    let m = MarkupModel(base: split, scale: 2)
                    var background = MarkupBackground()
                    background.fill = .solid(.white)
                    background.padding = 10
                    background.shadow = 0
                    m.setBackground(background)
                    let output = m.flattened()
                    Harness.expectEqual(output?.width, 240, "padding is in points, so it doubles at 2×")
                    Harness.expectEqual(output?.height, 160)
                    Harness.expect(isRed(output, 120, 40) && !isRed(output, 120, 10))
                    // The screenshot's corner is rounded off, so the background shows there.
                    Harness.expect(!isRed(output, 21, 21), "the corner is square")
                    background.ratio = .square
                    m.setBackground(background)
                    Harness.expectEqual(m.flattened()?.height, 240)
                    m.undo()
                    Harness.expect(m.background == nil)
                }
            }

            Harness.test("a background's shadow does not fill in a window's transparent margin") {
                guard let window = makeNoiseImage(width: 100, height: 100, transparentColumns: 50) else { return }
                var background = MarkupBackground()
                background.fill = .solid(.white)
                background.padding = 0
                background.cornerRadius = 0
                background.shadow = 0.2
                guard let output = background.compose(window, scale: 1), let (r, _, _) = pixel(output, x: 5, y: 50),
                      let (near, _, _) = pixel(output, x: 48, y: 50) else { return }
                Harness.expect(r > 250, "the empty margin was shaded: \(r)")
                Harness.expect(near < 250, "there is no shadow at all")
            }

            Harness.test("auto-balance evens out the margins") {
                guard let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(CGRect(x: 10, y: 30, width: 50, height: 40))
                guard let image = context.makeImage() else { return }
                MainActor.assumeIsolated {
                    let m = MarkupModel(base: image, scale: 1)
                    Harness.expect(m.autoBalance())
                    Harness.expectEqual(m.cropRect, CGRect(x: 0, y: 20, width: 70, height: 60))
                    Harness.expect(!m.autoBalance(), "already even")
                }
            }

            Harness.test("a point maps to the screen and back, zoomed, cropped and on a background") {
                MainActor.assumeIsolated {
                    let m = MarkupModel(base: split, scale: 1)
                    m.viewSize = CGSize(width: 500, height: 400)
                    m.setCrop(CGRect(x: 20, y: 10, width: 100, height: 60))
                    m.setBackground(MarkupBackground())
                    let pointer = CGPoint(x: 260, y: 190)
                    let under = m.mapping(in: m.viewSize).imagePoint(pointer)
                    m.setZoom(3, around: pointer)
                    let mapping = m.mapping(in: m.viewSize)
                    let after = mapping.imagePoint(pointer)
                    Harness.expect(hypot(after.x - under.x, after.y - under.y) < 0.01, "zooming moved what was under the pointer")
                    let back = mapping.viewPoint(mapping.imagePoint(CGPoint(x: 33, y: 44)))
                    Harness.expect(hypot(back.x - 33, back.y - 44) < 0.01)
                }
            }
        }
    }
}
