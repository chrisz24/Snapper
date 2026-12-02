import SwiftUI
import AppKit

struct MarkupView: View {
    @ObservedObject var model: MarkupModel
    var onCopy: (CGImage) -> Void
    var onSave: (CGImage) -> Void
    var onClose: () -> Void

    @State private var rendered: CGImage?

    /// Where the current press started, once it has travelled far enough to count as a drag.
    /// Matched against each update's own start location, so a gesture the system cancels partway
    /// (and so never ends) cannot make the next click look like the tail of a drag.
    @State private var dragStart: CGPoint?

    /// How far, in points, the pointer may wander between press and release and still count as a
    /// click. A trackpad click seldom lands perfectly still, and with no allowance at all one
    /// pixel of wobble on the click that should finish a placed shape made it a drag instead,
    /// which cancelled the shape.
    private static let clickTolerance: CGFloat = 4

    /// While the text box is open, ⌘C, ⌘Z and ⇧⌘Z belong to it. As window-wide shortcuts they
    /// are handled before the text field sees the key, so ⌘C on a selected word flattened the
    /// image onto the clipboard and closed the editor instead. (Return needs no such care: a
    /// focused field submits rather than pressing the default button.)
    private var isTyping: Bool { model.pendingTextOrigin != nil }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            canvas
            Divider()
            footer
        }
        .onAppear { rerender() }
        .onChange(of: model.elements) { _, _ in rerender() }
        .onChange(of: model.inProgress) { _, _ in rerender() }
        .onChange(of: model.cropRect) { _, _ in rerender() }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 12) {
            ForEach(MarkupTool.allCases) { tool in
                Button {
                    model.tool = tool
                } label: {
                    Image(systemName: tool.symbol)
                        .frame(width: 26, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(model.tool == tool ? Color.accentColor.opacity(0.22) : .clear)
                        )
                }
                .buttonStyle(.plain)
                .help(tool.placesLastShape
                      ? "Place — clicks down \(model.lastShape.title.lowercased()) shapes, the last kind you drew"
                      : tool.title)
            }

            Divider().frame(height: 18)

            ForEach(Array(MarkupColor.palette.enumerated()), id: \.offset) { _, colour in
                Button {
                    model.color = colour
                } label: {
                    Circle()
                        .fill(Color(nsColor: colour.nsColor))
                        .frame(width: 15, height: 15)
                        .overlay(
                            Circle().strokeBorder(
                                model.color == colour ? Color.primary : Color.primary.opacity(0.25),
                                lineWidth: model.color == colour ? 2 : 0.5
                            )
                        )
                }
                .buttonStyle(.plain)
            }

            Divider().frame(height: 18)

            Slider(value: $model.lineWidth, in: 1...24).frame(width: 90)

            Spacer()

            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndo)
                .keyboardShortcut(isTyping ? nil : KeyboardShortcut("z", modifiers: .command))
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!model.canRedo)
                .keyboardShortcut(isTyping ? nil : KeyboardShortcut("z", modifiers: [.command, .shift]))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Canvas

    private var canvas: some View {
        GeometryReader { geometry in
            let fitted = fittedRect(in: geometry.size)
            ZStack(alignment: .topLeading) {
                Color(nsColor: .underPageBackgroundColor)

                if let rendered {
                    Image(nsImage: NSImage(cgImage: rendered, size: .zero))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.width, height: fitted.height)
                        .offset(x: fitted.minX, y: fitted.minY)
                }

                if let cropRect = model.displayedCrop {
                    cropOverlay(cropRect, fitted: fitted)
                }
            }
            .contentShape(Rectangle())
            .gesture(pointerGesture(fitted: fitted))
            // Between the two clicks the shape follows the pointer, so it is placed by eye rather
            // than by guessing where the second click will land.
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard model.anchor != nil, case .active(let location) = phase else { return }
                model.moveAnchoredEnd(to: imagePoint(from: location, fitted: fitted))
            }
            .overlay(alignment: .topLeading) {
                if let origin = model.pendingTextOrigin {
                    textEntry(at: origin, fitted: fitted)
                }
            }
            .overlay(alignment: .topLeading) {
                if let anchor = model.anchor {
                    anchorMarker(at: anchor, fitted: fitted)
                }
            }
        }
    }

    private func cropOverlay(_ rect: CGRect, fitted: CGRect) -> some View {
        let view = viewRect(from: rect, fitted: fitted)
        return Rectangle()
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            .frame(width: view.width, height: view.height)
            .offset(x: view.minX, y: view.minY)
            .allowsHitTesting(false)
    }

    /// Marks where a click-placed shape starts, so an armed anchor is never invisible.
    private func anchorMarker(at point: CGPoint, fitted: CGRect) -> some View {
        let view = viewPoint(from: point, fitted: fitted)
        return Circle()
            .fill(Color.white.opacity(0.75))
            .overlay(Circle().strokeBorder(Color(model.color.nsColor), lineWidth: 2))
            .frame(width: 10, height: 10)
            .offset(x: view.x - 5, y: view.y - 5)
            .allowsHitTesting(false)
    }

    private func textEntry(at origin: CGPoint, fitted: CGRect) -> some View {
        let view = viewPoint(from: origin, fitted: fitted)
        return TextField("Text", text: $model.pendingText)
            .textFieldStyle(.roundedBorder)
            .frame(width: 180)
            .offset(x: view.x, y: view.y - 12)
            .onSubmit { model.commitPendingText() }
    }

    /// Clicks and drags both come through this one gesture and are told apart by how far the
    /// pointer travelled, so `clickTolerance` is the whole rule. With a tap gesture beside a drag
    /// gesture, the line fell wherever the two happened to meet: at one pixel, the drag's minimum.
    private func pointerGesture(fitted: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard dragStart == value.startLocation || travel(value) >= Self.clickTolerance else { return }
                dragStart = value.startLocation
                drag(value, fitted: fitted)
            }
            .onEnded { value in
                let wasDrag = dragStart == value.startLocation || travel(value) >= Self.clickTolerance
                dragStart = nil
                guard wasDrag else {
                    click(at: value.startLocation, fitted: fitted)
                    return
                }
                // The release can land further on than the last update reported; finish there.
                drag(value, fitted: fitted)
                endDrag()
            }
    }

    private func travel(_ value: DragGesture.Value) -> CGFloat {
        hypot(value.translation.width, value.translation.height)
    }

    private func click(at location: CGPoint, fitted: CGRect) {
        let point = imagePoint(from: location, fitted: fitted)
        guard model.tool != .text else {
            model.beginText(at: point)
            return
        }
        model.handleClick(at: point)
    }

    private func drag(_ value: DragGesture.Value, fitted: CGRect) {
        guard model.tool != .text else { return }
        model.cancelAnchor()
        // `.place` is a stand-in, so everything below works on the resolved shape.
        let shape = model.effectiveTool
        let start = imagePoint(from: value.startLocation, fitted: fitted)
        let current = imagePoint(from: value.location, fitted: fitted)

        if shape == .crop {
            model.dragCrop(from: start, to: current)
            return
        }

        if shape == .freehand {
            var points = model.inProgress?.points ?? [start]
            points.append(current)
            model.inProgress = MarkupElement(
                tool: .freehand, points: points,
                color: model.color, lineWidth: model.lineWidth
            )
        } else {
            model.inProgress = MarkupElement(
                tool: shape, points: [start, current],
                color: model.color, lineWidth: model.lineWidth
            )
        }
    }

    private func endDrag() {
        if model.effectiveTool == .crop {
            model.endCropDrag()
            return
        }
        guard let element = model.inProgress else { return }
        let isDegenerate = element.tool.isDragDefined
            && element.rect.width < 3 && element.rect.height < 3
        if isDegenerate {
            model.inProgress = nil
        } else {
            model.commit(element)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button("Clear") { model.clearAll() }
                .disabled(model.elements.isEmpty && model.cropRect == nil)
            if model.cropRect != nil {
                Button("Remove Crop") { model.setCrop(nil) }
            }
            Spacer()
            // Click-to-place is not a gesture anyone guesses at, so it is spelled out — and once a
            // shape is armed, the way out of it is worth stating too.
            if model.anchor != nil {
                Text("Click again to finish the \(model.effectiveTool.title.lowercased()), or click the same spot to cancel")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if model.tool.placesLastShape {
                Text("Click to place \(model.lastShape.titleWithArticle) — the last shape you drew")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else if model.tool.supportsClickAnchor {
                Text("Drag, or click once to place the start point")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Text("\(model.elements.count) annotation\(model.elements.count == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Close") { onClose() }
                .keyboardShortcut(.cancelAction)
            Button("Copy") {
                if let image = flattened() { onCopy(image) }
            }
            .keyboardShortcut(isTyping ? nil : KeyboardShortcut("c", modifiers: .command))
            Button("Save…") {
                if let image = flattened() { onSave(image) }
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Rendering

    private func rerender() {
        rendered = MarkupRenderer.render(
            base: model.base,
            elements: model.elements,
            inProgress: model.inProgress,
            cropRect: nil, // the crop is previewed as a marquee, applied only on export
            pixelated: model.pixelated
        )
    }

    private func flattened() -> CGImage? { model.flattened() }

    // MARK: - Coordinate mapping

    /// The image is letterboxed inside the canvas; everything maps through this rect.
    private func fittedRect(in size: CGSize) -> CGRect {
        let image = model.imageSize
        guard image.width > 0, image.height > 0 else { return .zero }
        let scale = min(size.width / image.width, size.height / image.height, 1)
        let width = image.width * scale
        let height = image.height * scale
        return CGRect(
            x: (size.width - width) / 2,
            y: (size.height - height) / 2,
            width: width,
            height: height
        )
    }

    /// View coordinates are top-left origin; Core Graphics image space is bottom-left.
    private func imagePoint(from viewPoint: CGPoint, fitted: CGRect) -> CGPoint {
        guard fitted.width > 0, fitted.height > 0 else { return .zero }
        let relativeX = (viewPoint.x - fitted.minX) / fitted.width
        let relativeY = (viewPoint.y - fitted.minY) / fitted.height
        return CGPoint(
            x: relativeX * model.imageSize.width,
            y: (1 - relativeY) * model.imageSize.height
        )
    }

    private func viewPoint(from imagePoint: CGPoint, fitted: CGRect) -> CGPoint {
        CGPoint(
            x: fitted.minX + (imagePoint.x / model.imageSize.width) * fitted.width,
            y: fitted.minY + (1 - imagePoint.y / model.imageSize.height) * fitted.height
        )
    }

    private func viewRect(from imageRect: CGRect, fitted: CGRect) -> CGRect {
        let topLeft = viewPoint(from: CGPoint(x: imageRect.minX, y: imageRect.maxY), fitted: fitted)
        let bottomRight = viewPoint(from: CGPoint(x: imageRect.maxX, y: imageRect.minY), fitted: fitted)
        return CGRect(
            x: topLeft.x, y: topLeft.y,
            width: bottomRight.x - topLeft.x,
            height: bottomRight.y - topLeft.y
        )
    }
}
