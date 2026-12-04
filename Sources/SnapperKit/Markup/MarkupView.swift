import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MarkupView: View {
    @ObservedObject var model: MarkupModel
    /// `keepOpen` is Option held down: export and carry on editing.
    var onCopy: (_ image: CGImage, _ keepOpen: Bool) -> Void
    var onSave: (CGImage) -> Void
    var onShare: (CGImage) -> Void
    /// Writes the picture out for dragging into another app.
    var onDragOut: (CGImage) -> URL?
    var onAddImage: (MarkupModel.Placement) -> Void
    /// Takes the keyboard out of whichever field has it, back to the picture and its shortcuts.
    var onReleaseFocus: () -> Void
    var onClose: () -> Void

    @State private var rendered: CGImage?
    @State private var backdrop: CGImage?
    @State private var dropPlacement: MarkupModel.Placement?
    @State private var showsResize = false
    @FocusState private var textFocused: Bool

    /// Where the current press started, once it has travelled far enough to count as a drag.
    /// Matched against each update's own start location, so a gesture the system cancels partway
    /// (and so never ends) cannot make the next click look like the tail of a drag.
    @State private var dragStart: CGPoint?
    /// The last position of a drag that is moving the view rather than drawing.
    @State private var panStart: CGSize?

    /// How far, in points, the pointer may wander between press and release and still count as a
    /// click. A trackpad click seldom lands perfectly still, and with no allowance at all one
    /// pixel of wobble on the click that should finish a placed shape made it a drag instead,
    /// which cancelled the shape.
    private static let clickTolerance: CGFloat = 4
    /// How near an annotation, in points, counts as on it.
    private static let grabTolerance: CGFloat = 6

    /// While the text box is open, ⌘C, ⌘Z and ⇧⌘Z belong to it. As window-wide shortcuts they
    /// are handled before the text field sees the key, so ⌘C on a selected word flattened the
    /// image onto the clipboard and closed the editor instead. (Return needs no such care: a
    /// focused field submits rather than pressing the default button.)
    private var isTyping: Bool { model.pendingTextOrigin != nil }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            MarkupOptionsBar(model: model)
            Divider()
            HStack(spacing: 0) {
                canvas
                if model.showsBackgroundPanel {
                    Divider()
                    MarkupBackgroundPanel(model: model)
                }
            }
            Divider()
            footer
        }
        .onAppear { rerender() }
        .onChange(of: model.renderKey) { _, _ in rerender() }
        // The window gives the keyboard to the first field it can find: the padding box, as soon as
        // the panel opens or the text box closes. Keys meant for tools were then typed into it.
        .onChange(of: model.showsBackgroundPanel) { _, _ in releaseFocus() }
        .onChange(of: model.pendingTextOrigin) { _, origin in if origin == nil { releaseFocus() } }
    }

    private func releaseFocus() {
        // After the update that adds or removes the field, which is when the window moves the focus.
        DispatchQueue.main.async { if !isTyping { onReleaseFocus() } }
    }

    // MARK: - Toolbar

    /// Tools that belong together, with a gap between the groups.
    private static let groups: [[MarkupTool]] = [
        [.select, .crop],
        [.arrow, .line, .rectangle, .filledRectangle, .ellipse],
        [.freehand, .highlight, .text, .counter],
        [.redact, .spotlight],
        [.place],
    ]

    private var toolbar: some View {
        HStack(spacing: 3) {
            ForEach(Self.groups, id: \.self) { group in
                ForEach(group) { tool in toolButton(tool) }
                Divider().frame(height: 18).padding(.horizontal, 5)
            }

            Menu {
                Button("On Top…") { onAddImage(.onTop) }
                Divider()
                Button("To the Right…") { onAddImage(.right) }
                Button("To the Left…") { onAddImage(.left) }
                Button("Above…") { onAddImage(.above) }
                Button("Below…") { onAddImage(.below) }
            } label: {
                Image(systemName: "photo.badge.plus")
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .frame(width: 28, height: 24)
            .help("Add another image — or drop one on the picture, or paste it")
            .accessibilityLabel("Add image")

            Menu {
                Button("Rotate Left", systemImage: "rotate.left") { model.turn(.left) }
                Button("Rotate Right", systemImage: "rotate.right") { model.turn(.right) }
                Divider()
                Button("Flip Horizontally") { model.turn(.flipHorizontal) }
                Button("Flip Vertically") { model.turn(.flipVertical) }
                Divider()
                Button("Resize…") { showsResize = true }
            } label: {
                Image(systemName: "rotate.right")
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .frame(width: 28, height: 24)
            .help("Rotate, flip or resize")
            .accessibilityLabel("Rotate, flip or resize")
            .popover(isPresented: $showsResize, arrowEdge: .bottom) {
                MarkupResizeView(model: model, isPresented: $showsResize)
            }

            paletteButton("Background", symbol: "photo.artframe", isOn: model.showsBackgroundPanel,
                          help: "Background (G)") { model.toggleBackgroundPanel() }

            Spacer(minLength: 8)

            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndo)
                .keyboardShortcut(isTyping ? nil : KeyboardShortcut("z", modifiers: .command))
                .help("Undo")
                .accessibilityLabel("Undo")
            Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!model.canRedo)
                .keyboardShortcut(isTyping ? nil : KeyboardShortcut("z", modifiers: [.command, .shift]))
                .help("Redo")
                .accessibilityLabel("Redo")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func toolButton(_ tool: MarkupTool) -> some View {
        let key = tool.key.map { " (\(String($0).uppercased()))" } ?? ""
        let help = tool.placesLastShape
            ? "Place\(key) — clicks down \(model.lastShape.title.lowercased()) shapes, the last kind you drew"
            : tool.title + key
        return paletteButton(tool.title, symbol: tool.symbol, isOn: model.tool == tool, help: help) {
            model.tool = tool
        }
    }

    private func paletteButton(_ title: String, symbol: String, isOn: Bool, help: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 28, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isOn ? Color.accentColor.opacity(0.22) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: - Canvas

    private var canvas: some View {
        GeometryReader { geometry in
            let mapping = model.mapping(in: geometry.size)
            ZStack(alignment: .topLeading) {
                Color(nsColor: .underPageBackgroundColor)

                if let backdrop, model.shownBackground != nil {
                    picture(backdrop, in: mapping.canvas)
                }
                if let rendered {
                    picture(rendered, in: mapping.content, radius: cornerRadius(mapping))
                }
                if model.tool == .crop {
                    cropOverlay(mapping)
                }
                if let selected = model.selected {
                    selectionOverlay(selected, mapping)
                }
                if let box = model.textBoxElement {
                    textEntry(box, mapping)
                }
                if let anchor = model.anchor {
                    anchorMarker(at: anchor, mapping)
                }
                if let dropPlacement {
                    dropOverlay(dropPlacement, mapping)
                }
            }
            // Pinned to the space there is: zoomed in, the picture is bigger than that, and the stack
            // grew with it and spilled over the panel beside it.
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(pointerGesture(mapping))
            // Between the two clicks the shape follows the pointer, so it is placed by eye rather
            // than by guessing where the second click will land.
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard case .active(let location) = phase else {
                    model.pointer = nil
                    return
                }
                model.pointer = location
                guard model.anchor != nil else { return }
                model.moveAnchoredEnd(to: mapping.imagePoint(location), modifiers: currentModifiers)
            }
            .pointerStyle(model.isPanning ? .grabIdle : model.tool == .select ? .default : .rectSelection)
            .onDrop(of: [.fileURL, .image], delegate: MarkupDropDelegate(
                model: model, mapping: mapping, placement: $dropPlacement))
            .onChange(of: geometry.size, initial: true) { _, size in model.viewSize = size }
        }
        .frame(minWidth: 300, minHeight: 200)
    }

    private func picture(_ image: CGImage, in rect: CGRect, radius: CGFloat = 0) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(model.zoom >= 4 ? .none : .high)
            .frame(width: rect.width, height: rect.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .circular))
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
    }

    private func cornerRadius(_ mapping: MarkupMapping) -> CGFloat {
        guard let background = model.shownBackground else { return 0 }
        return background.layout(content: mapping.visible.size, scale: model.scale).cornerRadius * mapping.zoom
    }

    private func cropOverlay(_ mapping: MarkupMapping) -> some View {
        let crop = model.displayedCrop
        let view = crop.map(mapping.viewRect)
        return Canvas { context, size in
            guard let view else { return }
            // What will be cut away, dimmed rather than hidden: it is still there to be put back.
            var outside = Path(mapping.content)
            outside.addRect(view)
            context.fill(outside, with: .color(.black.opacity(0.5)), style: FillStyle(eoFill: true))
            var thirds = Path()
            for step in [1.0 / 3, 2.0 / 3] {
                thirds.move(to: CGPoint(x: view.minX + view.width * step, y: view.minY))
                thirds.addLine(to: CGPoint(x: view.minX + view.width * step, y: view.maxY))
                thirds.move(to: CGPoint(x: view.minX, y: view.minY + view.height * step))
                thirds.addLine(to: CGPoint(x: view.maxX, y: view.minY + view.height * step))
            }
            context.stroke(thirds, with: .color(.white.opacity(0.35)), lineWidth: 0.5)
            context.stroke(Path(view), with: .color(.white), lineWidth: 1.5)
            guard let crop else { return }
            for (_, point) in MarkupGeometry.handles(of: crop) {
                drawHandle(at: mapping.viewPoint(point), in: context)
            }
        }
        .allowsHitTesting(false)
    }

    private func selectionOverlay(_ element: MarkupElement, _ mapping: MarkupMapping) -> some View {
        Canvas { context, _ in
            if element.tool != .arrow, element.tool != .line {
                let frame = mapping.viewRect(element.bounds).insetBy(dx: -1, dy: -1)
                context.stroke(Path(frame), with: .color(.accentColor),
                               style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            for (_, point) in element.handles {
                drawHandle(at: mapping.viewPoint(point), in: context)
            }
        }
        .allowsHitTesting(false)
    }

    private func drawHandle(at point: CGPoint, in context: GraphicsContext) {
        let circle = Path(ellipseIn: CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9))
        context.fill(circle, with: .color(.white))
        context.stroke(circle, with: .color(.accentColor), lineWidth: 1.5)
    }

    /// Marks where a click-placed shape starts, so an armed anchor is never invisible.
    private func anchorMarker(at point: CGPoint, _ mapping: MarkupMapping) -> some View {
        let view = mapping.viewPoint(point)
        return Circle()
            .fill(Color.white.opacity(0.75))
            .overlay(Circle().strokeBorder(Color(model.shownColor.nsColor), lineWidth: 2))
            .frame(width: 10, height: 10)
            .offset(x: view.x - 5, y: view.y - 5)
            .allowsHitTesting(false)
    }

    /// Typed straight onto the picture, in the font, size and colour it will have there.
    private func textEntry(_ element: MarkupElement, _ mapping: MarkupMapping) -> some View {
        let layout = element.textLayout
        let text = mapping.viewRect(layout.text)
        let box = mapping.viewRect(layout.box)
        let width = max(text.width + 24, 60)
        let limit = element.wrapWidth.map { $0 * mapping.zoom + 4 } ?? .infinity
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(element.boxColor.map { Color(nsColor: $0.nsColor) } ?? Color.white.opacity(0.001))
                .overlay(RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .frame(width: max(box.width, min(width, limit)) + 8, height: box.height + 4)
                .offset(x: box.minX - 4, y: box.minY - 2)
            TextField("", text: $model.pendingText, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Font(element.font.withSize(element.fontSize * mapping.zoom) as CTFont))
                .foregroundStyle(Color(nsColor: element.textColor.nsColor))
                .focused($textFocused)
                .frame(width: min(width, limit), alignment: .leading)
                .offset(x: text.minX, y: text.minY)
                .onSubmit { model.commitPendingText() }
                .onAppear { DispatchQueue.main.async { textFocused = true } }
                .accessibilityLabel("Annotation text")
        }
        // A second box opened by clicking elsewhere is a new one, and takes the keyboard afresh.
        .id(element.id)
    }

    private func dropOverlay(_ placement: MarkupModel.Placement, _ mapping: MarkupMapping) -> some View {
        let full = mapping.content
        let rect: CGRect = switch placement {
        case .onTop: full.insetBy(dx: full.width * 0.2, dy: full.height * 0.2)
        case .left: CGRect(x: full.minX, y: full.minY, width: full.width * 0.2, height: full.height)
        case .right: CGRect(x: full.maxX - full.width * 0.2, y: full.minY, width: full.width * 0.2, height: full.height)
        case .above: CGRect(x: full.minX, y: full.minY, width: full.width, height: full.height * 0.2)
        case .below: CGRect(x: full.minX, y: full.maxY - full.height * 0.2, width: full.width, height: full.height * 0.2)
        }
        return RoundedRectangle(cornerRadius: 6)
            .fill(Color.accentColor.opacity(0.25))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2))
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
    }

    // MARK: - Pointer

    private var currentModifiers: MarkupModifiers { MarkupModifiers(NSEvent.modifierFlags) }

    /// Clicks and drags both come through this one gesture and are told apart by how far the
    /// pointer travelled, so `clickTolerance` is the whole rule. With a tap gesture beside a drag
    /// gesture, the line fell wherever the two happened to meet: at one pixel, the drag's minimum.
    private func pointerGesture(_ mapping: MarkupMapping) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if model.isPanning || panStart != nil {
                    let last = panStart ?? .zero
                    model.panBy(dx: value.translation.width - last.width, dy: value.translation.height - last.height)
                    panStart = value.translation
                    return
                }
                guard dragStart == value.startLocation || travel(value) >= Self.clickTolerance else { return }
                drag(value, mapping)
            }
            .onEnded { value in
                guard panStart == nil else {
                    panStart = nil
                    return
                }
                let wasDrag = dragStart == value.startLocation || travel(value) >= Self.clickTolerance
                guard wasDrag else {
                    onReleaseFocus()
                    model.click(at: mapping.imagePoint(value.startLocation),
                                tolerance: Self.grabTolerance / max(mapping.zoom, 0.001),
                                isDouble: NSApp.currentEvent?.clickCount == 2,
                                modifiers: currentModifiers)
                    return
                }
                // The release can land further on than the last update reported; finish there.
                drag(value, mapping)
                dragStart = nil
                model.endDrag()
            }
    }

    private func travel(_ value: DragGesture.Value) -> CGFloat {
        hypot(value.translation.width, value.translation.height)
    }

    private func drag(_ value: DragGesture.Value, _ mapping: MarkupMapping) {
        let tolerance = Self.grabTolerance / max(mapping.zoom, 0.001)
        if dragStart != value.startLocation {
            dragStart = value.startLocation
            onReleaseFocus()
            model.beginDrag(at: mapping.imagePoint(value.startLocation), tolerance: tolerance,
                            modifiers: currentModifiers)
        }
        model.continueDrag(to: mapping.imagePoint(value.location), snap: tolerance, modifiers: currentModifiers)
    }

    // MARK: - Footer

    private var hint: String? {
        // Click-to-place is not a gesture anyone guesses at, so it is spelled out — and once a
        // shape is armed, the way out of it is worth stating too.
        if model.anchor != nil {
            return "Click again to finish the \(model.effectiveTool.title.lowercased()), or press Esc to cancel"
        }
        if isTyping { return "Return to finish, ⌥Return for a new line" }
        if model.selected != nil { return "Drag to move, ⌥-drag to copy, ⌫ to delete" }
        switch model.tool {
        case .select: return "Click an annotation to change it, or double-click text to edit it"
        case .crop: return "Drag out a crop, then adjust its edges. ⇧ for a square"
        case .text: return "Click where the text should go"
        case .counter: return "Click to place the next number"
        case .freehand: return "Drag to draw. ⇧ for a straight line"
        case .highlight where model.style.highlight == .smart: return "Drag across text. Hold ⌘ to highlight freely"
        case .place: return "Click to place \(model.lastShape.titleWithArticle) — the last shape you drew"
        default: return "Drag, or click once to place the start point. ⌘-click picks something up"
        }
    }

    private var footer: some View {
        HStack {
            Button("Clear") { model.clearAll() }
                .disabled(model.elements.isEmpty && model.cropRect == nil && model.background == nil)
            Spacer()
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Menu("\(Int((model.zoom * 100).rounded()))%") {
                Button("Zoom In (⌘+)") { model.setZoom(model.zoom * 1.5) }
                Button("Zoom Out (⌘−)") { model.setZoom(model.zoom / 1.5) }
                Button("Fit (⌘0)") { model.setZoom(1) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Zoom — pinch, or ⌘-scroll. Hold Space and drag to move around")

            Label("Drag me", systemImage: "hand.draw")
                .font(.callout)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.5),
                                                                          style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                .contentShape(Rectangle())
                .onDrag {
                    guard let image = model.flattened(), let url = onDragOut(image) else { return NSItemProvider() }
                    return NSItemProvider(contentsOf: url) ?? NSItemProvider()
                }
                .help("Drag the picture straight into another app")
            Button {
                if let image = model.flattened() { onShare(image) }
            } label: { Image(systemName: "square.and.arrow.up") }
                .help("Share")
                .accessibilityLabel("Share")

            Button("Close") { onClose() }
                .keyboardShortcut(.cancelAction)
            Button("Copy") {
                if let image = model.flattened() { onCopy(image, NSEvent.modifierFlags.contains(.option)) }
            }
            .keyboardShortcut(isTyping ? nil : KeyboardShortcut("c", modifiers: .command))
            .help("Copy and close — hold ⌥ to keep the editor open")
            Button("Save…") {
                if let image = model.flattened() { onSave(image) }
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Rendering

    private func rerender() {
        rendered = model.renderForDisplay()
        backdrop = model.backdropForDisplay()
    }
}

/// Dropping a picture near an edge puts it beside the screenshot; anywhere else, on top of it.
private struct MarkupDropDelegate: DropDelegate {
    let model: MarkupModel
    let mapping: MarkupMapping
    @Binding var placement: MarkupModel.Placement?

    private func placement(at point: CGPoint) -> MarkupModel.Placement {
        let rect = mapping.content
        guard rect.width > 0, rect.height > 0 else { return .onTop }
        let x = (point.x - rect.minX) / rect.width, y = (point.y - rect.minY) / rect.height
        let edges: [(CGFloat, MarkupModel.Placement)] = [(x, .left), (1 - x, .right), (y, .above), (1 - y, .below)]
        guard let nearest = edges.min(by: { $0.0 < $1.0 }), nearest.0 < 0.2 else { return .onTop }
        return nearest.1
    }

    func dropEntered(info: DropInfo) { placement = placement(at: info.location) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        placement = placement(at: info.location)
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) { placement = nil }

    func performDrop(info: DropInfo) -> Bool {
        let target = placement(at: info.location)
        let point = mapping.imagePoint(info.location)
        placement = nil
        let model = model

        func insert(_ data: Data?) {
            guard let data, let image = MarkupWindowController.decode(data) else {
                HUD.shared.show("That is not an image Snapper can open", style: .failure)
                return
            }
            model.insert(image, target, at: target == .onTop ? point : nil)
        }

        if let provider = info.itemProviders(for: [.fileURL]).first {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                let data = url.flatMap { try? Data(contentsOf: $0) }
                DispatchQueue.main.async { insert(data) }
            }
            return true
        }
        if let provider = info.itemProviders(for: [.image]).first {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                DispatchQueue.main.async { insert(data) }
            }
            return true
        }
        return false
    }
}
