import SwiftUI
import AppKit

/// The second row of the toolbar: colour, size and style for whatever is selected, or for the tool
/// in hand when nothing is.
struct MarkupOptionsBar: View {
    @ObservedObject var model: MarkupModel

    private var tool: MarkupTool { model.shownTool }

    var body: some View {
        HStack(spacing: 12) {
            if tool.usesColor { colors }
            if tool.usesSize { size }
            styles
            if tool.usesShadow {
                Toggle("Shadow", isOn: Binding(
                    get: { model.shownStyle.shadow },
                    set: { on in model.setStyle { $0.shadow = on } }))
                    .toggleStyle(.checkbox)
            }
            if tool == .select {
                Text("Nothing selected").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if model.selected != nil { arrange }
        }
        .controlSize(.small)
        .font(.callout)
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private var colors: some View {
        HStack(spacing: 7) {
            ForEach(Array(MarkupColor.palette.enumerated()), id: \.offset) { index, color in
                let isOn = model.shownColor == color
                Button { model.setColor(color) } label: {
                    Circle()
                        .fill(Color(nsColor: color.nsColor))
                        .frame(width: 15, height: 15)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(isOn ? 1 : 0.25), lineWidth: isOn ? 2 : 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.colorNames[index])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
            // The system's panel brings the eyedropper, opacity and saved colours with it.
            ColorPicker("", selection: Binding(
                get: { Color(nsColor: model.shownColor.nsColor) },
                set: { model.setColor(MarkupColor(NSColor($0))) }), supportsOpacity: true)
                .labelsHidden()
                .help("Another color — pick one from the screen, or change its opacity")
                .accessibilityLabel("Custom color")
        }
    }

    private static let colorNames = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Pink", "Black", "White"]

    private var size: some View {
        HStack(spacing: 5) {
            Image(systemName: "lineweight").foregroundStyle(.secondary)
            Slider(value: Binding(
                get: { min(max(model.shownLineWidth / model.scale, 1), 16) },
                set: { model.setLineWidth($0 * model.scale) }), in: 1...16)
                .frame(width: 90)
                .accessibilityLabel("Size")
        }
        .help("Size — or press 1 to 6")
    }

    @ViewBuilder private var styles: some View {
        switch tool {
        case .arrow:
            picker("Arrow style", MarkupStyle.Arrow.allCases, \.arrow, title: \.title)
        case .text:
            picker("Text style", MarkupStyle.Text.allCases, \.text, title: \.title)
        case .highlight:
            picker("Highlighter", MarkupStyle.Highlight.allCases, \.highlight, title: \.title)
        case .spotlight:
            picker("Spotlight shape", MarkupStyle.Spotlight.allCases, \.spotlight, title: \.title)
        case .counter:
            picker("Counter style", MarkupStyle.Counter.allCases, \.counter, title: \.title)
            Stepper("Start at \(model.counterStart)", value: Binding(
                get: { model.counterStart }, set: { model.setCounterStart($0) }), in: 0...999)
        case .redact:
            picker("Redaction", MarkupStyle.Redaction.allCases, \.redaction, title: \.title)
            if model.shownStyle.redaction != .blackOut {
                Text("Strength").foregroundStyle(.secondary)
                Slider(value: Binding(
                    get: { Double(model.shownStyle.redactionLevel) },
                    set: { level in model.setStyle { $0.redactionLevel = Int(level.rounded()) } }),
                       in: 0...Double(MarkupStyle.redactionBlocks.count - 1), step: 1)
                    .frame(width: 110)
                    .accessibilityLabel("Redaction strength")
                    .help("Strength — or press 1 to 6")
            }
            if model.shownStyle.redaction == .smoothBlur {
                Label("Can sometimes be undone. Not for secrets.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        case .crop:
            Picker("Shape", selection: Binding(get: { model.cropRatio }, set: { model.setCropRatio($0) })) {
                ForEach(MarkupBackground.Ratio.allCases, id: \.self) {
                    Text($0 == .auto ? "Free" : $0.title).tag($0)
                }
            }
            .fixedSize()
            AutoBalanceButton(model: model)
            if let crop = model.displayedCrop {
                Text("\(Int(crop.width.rounded())) × \(Int(crop.height.rounded()))")
                    .monospacedDigit().foregroundStyle(.secondary)
                Button("Remove Crop") { model.setCrop(nil) }
            }
        default:
            EmptyView()
        }
    }

    private func picker<Value: Hashable>(_ label: String, _ values: [Value],
                                         _ path: WritableKeyPath<MarkupStyle, Value>,
                                         title: KeyPath<Value, String>) -> some View {
        Picker(label, selection: Binding(
            get: { model.shownStyle[keyPath: path] },
            set: { value in model.setStyle { $0[keyPath: path] = value } })) {
                ForEach(values, id: \.self) { Text($0[keyPath: title]).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .help(label)
            .accessibilityLabel(label)
    }

    private var arrange: some View {
        HStack(spacing: 8) {
            iconButton("Duplicate", "plus.square.on.square", key: "⌘D") { model.duplicateSelected() }
            iconButton("Bring to Front", "square.3.layers.3d.top.filled", key: "]") { model.reorderSelected(toFront: true) }
            iconButton("Send to Back", "square.3.layers.3d.bottom.filled", key: "[") { model.reorderSelected(toFront: false) }
            iconButton("Delete", "trash", key: "⌫") { model.deleteSelected() }
        }
    }

    private func iconButton(_ title: String, _ symbol: String, key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help("\(title) (\(key))")
            .accessibilityLabel(title)
    }
}

private struct AutoBalanceButton: View {
    let model: MarkupModel

    var body: some View {
        Button("Auto-Balance") {
            if !model.autoBalance() { HUD.shared.show("The margins are already even") }
        }
        .help("Trims the empty margins so they are the same on every side")
    }
}

/// New dimensions for the picture, one following the other.
struct MarkupResizeView: View {
    @ObservedObject var model: MarkupModel
    @Binding var isPresented: Bool
    @State private var width = 0
    @State private var height = 0

    private var size: CGSize { model.visibleRect.size }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Width", value: $width, format: .number.grouping(.never))
                    .frame(width: 70)
                    .onChange(of: width) { _, new in
                        let matching = Int((CGFloat(new) * size.height / size.width).rounded())
                        // Only when it is really off: each field follows the other, and chasing a
                        // rounded value back and forth would change what was just typed.
                        if abs(matching - height) > 1 { height = matching }
                    }
                Text("×").foregroundStyle(.secondary)
                TextField("Height", value: $height, format: .number.grouping(.never))
                    .frame(width: 70)
                    .onChange(of: height) { _, new in
                        let matching = Int((CGFloat(new) * size.width / size.height).rounded())
                        if abs(matching - width) > Int((size.width / size.height).rounded(.up)) { width = matching }
                    }
                Text("px").foregroundStyle(.secondary)
            }
            HStack {
                ForEach([25, 50, 75, 200], id: \.self) { percent in
                    Button("\(percent)%") {
                        width = Int((size.width * CGFloat(percent) / 100).rounded())
                        height = Int((size.height * CGFloat(percent) / 100).rounded())
                    }
                }
            }
            .controlSize(.small)
            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }.keyboardShortcut(.cancelAction)
                Button("Resize") {
                    model.resize(toWidth: CGFloat(width))
                    isPresented = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(width < 1 || height < 1 || max(width, height) > 20_000)
            }
        }
        .padding(14)
        .onAppear {
            width = Int(size.width)
            height = Int(size.height)
        }
    }
}

/// What the screenshot is set on, beside the picture so every change shows as it is made.
struct MarkupBackgroundPanel: View {
    @ObservedObject var model: MarkupModel
    @State private var presetName = ""
    @State private var isNamingPreset = false

    private var current: MarkupBackground { model.background ?? model.lastBackground }

    private func set(_ edit: (inout MarkupBackground) -> Void) {
        var new = current
        edit(&new)
        model.setBackground(new)
    }

    private let columns = Array(repeating: GridItem(.fixed(34), spacing: 6), count: 5)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Background").font(.headline)
                    Spacer()
                    Button("None") { model.setBackground(nil) }
                        .disabled(model.background == nil)
                }

                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(MarkupBackground.gradients.indices, id: \.self) { index in
                        swatch(.gradient(index), name: "Gradient \(index + 1)", LinearGradient(
                            colors: MarkupBackground.gradients[index].map { Color(nsColor: $0.nsColor) },
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                    // Offset, because a grid tells its cells apart by id and the gradients have the low ones.
                    ForEach(MarkupBackground.solids.indices.map { $0 + 100 }, id: \.self) { id in
                        let index = id - 100
                        let color = MarkupBackground.solids[index]
                        swatch(.solid(color), name: "Solid \(index + 1)", Color(nsColor: color.nsColor))
                    }
                }

                HStack {
                    ColorPicker("Color", selection: Binding(
                        get: {
                            if case .solid(let color) = current.fill { return Color(nsColor: color.nsColor) }
                            return .white
                        },
                        set: { color in set { $0.fill = .solid(MarkupColor(NSColor(color))) } }))
                    Spacer()
                    Button("Image…") { chooseImage() }
                }

                slider("Padding", \.padding, 0...200, unit: "pt")
                slider("Corners", \.cornerRadius, 0...60, unit: "pt")
                slider("Shadow", \.shadow, 0...1, unit: "%", factor: 100)

                Picker("Shape", selection: Binding(get: { current.ratio }, set: { v in set { $0.ratio = v } })) {
                    ForEach(MarkupBackground.Ratio.allCases, id: \.self) { Text($0.title).tag($0) }
                }

                HStack(alignment: .top) {
                    Text("Position")
                    Spacer()
                    alignment
                }
                AutoBalanceButton(model: model)

                Divider()
                presets
            }
            .controlSize(.small)
            .padding(12)
        }
        .frame(width: 222)
    }

    private func swatch(_ fill: MarkupBackground.Fill, name: String, _ style: some ShapeStyle) -> some View {
        let isOn = model.background?.fill == fill
        return Button { set { $0.fill = fill } } label: {
            RoundedRectangle(cornerRadius: 6)
                .fill(style)
                .frame(width: 34, height: 26)
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isOn ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: isOn ? 2.5 : 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func slider(_ title: String, _ path: WritableKeyPath<MarkupBackground, CGFloat>,
                        _ range: ClosedRange<CGFloat>, unit: String, factor: CGFloat = 1) -> some View {
        let value = Binding(get: { current[keyPath: path] }, set: { v in set { $0[keyPath: path] = v } })
        // A number to type as well as a slider to drag, for matching one picture to another.
        let typed = Binding(
            get: { Int((value.wrappedValue * factor).rounded()) },
            set: { value.wrappedValue = min(max(CGFloat($0) / factor, range.lowerBound), range.upperBound) })
        return HStack(spacing: 6) {
            Text(title).frame(width: 52, alignment: .leading)
            Slider(value: value, in: range).accessibilityLabel(title)
            TextField(title, value: typed, format: .number).labelsHidden()
                .multilineTextAlignment(.trailing).frame(width: 36)
            Text(unit).foregroundStyle(.secondary).frame(width: 14, alignment: .leading)
        }
    }

    private var alignment: some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            ForEach([1, 0, -1], id: \.self) { y in
                GridRow {
                    ForEach([-1, 0, 1], id: \.self) { x in
                        let isOn = current.alignX == x && current.alignY == y
                        Button {
                            set { $0.alignX = x; $0.alignY = y }
                        } label: {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(isOn ? Color.accentColor : Color.primary.opacity(0.12))
                                .frame(width: 22, height: 16)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Self.positionName(x: x, y: y))
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
            }
        }
    }

    private static func positionName(x: Int, y: Int) -> String {
        let vertical = y > 0 ? "Top" : y < 0 ? "Bottom" : "Middle"
        return vertical + (x < 0 ? " left" : x > 0 ? " right" : " center")
    }

    @ViewBuilder private var presets: some View {
        HStack {
            Text("Presets").font(.subheadline.weight(.medium))
            Spacer()
            Button("Save…") {
                presetName = ""
                isNamingPreset = true
            }
            .disabled(model.background == nil)
            .popover(isPresented: $isNamingPreset) {
                HStack {
                    TextField("Name", text: $presetName).frame(width: 140).onSubmit(savePreset)
                    Button("Save", action: savePreset)
                        .disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(12)
            }
        }
        ForEach(model.backgroundPresets) { preset in
            HStack {
                Button(preset.name) { model.setBackground(preset.background) }
                    .buttonStyle(.link)
                    .lineLimit(1)
                Spacer()
                Button { model.backgroundPresets.removeAll { $0.id == preset.id } } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete \(preset.name)")
            }
        }
    }

    private func savePreset() {
        let name = presetName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let background = model.background else { return }
        model.backgroundPresets.removeAll { $0.name == name }
        model.backgroundPresets.append(.init(name: name, background: background))
        isNamingPreset = false
    }

    private func chooseImage() {
        guard let url = MarkupWindowController.chooseImageFile(title: "Choose a Background") else { return }
        set { $0.fill = .image(path: url.path) }
    }
}
