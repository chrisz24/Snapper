import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Hosts the markup editor.
@MainActor
public final class MarkupWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let settings: SettingsStore
    private var monitor: Any?

    /// The edited image was saved somewhere; callers update their copy of the capture.
    public var onSaved: ((URL) -> Void)?

    /// The editor closed with annotations on the image, so the working capture now *is* the edited
    /// one. Closing used to throw the edits away, which made markup a dead end unless you exported
    /// from inside it — the capture you carried on with was still the unmarked original.
    public var onEdited: ((CaptureResult) -> Void)?

    /// A session with edits that ended without the user closing it: `open` replaced it with a new
    /// one, or the app is quitting. The edits are kept exactly as for `onEdited`, but reported
    /// here instead, because `onEdited` puts the capture back in front of the user — wrong when a
    /// new editor is opening over it, and pointless when the app is on its way out.
    public var onSuperseded: ((CaptureResult) -> Void)?

    /// What is being edited, so closing by any route can finish the job.
    private var session: (model: MarkupModel, result: CaptureResult)?

    public init(settings: SettingsStore) {
        self.settings = settings
        super.init()
    }

    /// The live editor window. Exposed for `--markup-demo`, the only way to look at this window
    /// without first taking a real capture.
    public var debugWindow: NSWindow? { window }

    /// The live editor's model, so `--markup-demo --samples` can seed annotations.
    public var debugModel: MarkupModel? { session?.model }

    public func open(_ result: CaptureResult) {
        // An editor already open is finished first, its edits kept but reported as superseded.
        // Its window simply goes: the new one takes over the activation policy below, so there is
        // no dropping back to an accessory app in between.
        finishSession(superseded: true)
        window?.orderOut(nil)
        window = nil

        let model = MarkupModel(base: result.image, scale: result.scale)
        // Pick up where the last session left off. The shape is restored before the tool, so a
        // session reopening on Place already knows what Place draws.
        model.lastShape = MarkupTool(rawValue: settings.lastMarkupShape)
            .flatMap { MarkupTool.placeableShapes.contains($0) ? $0 : nil } ?? .arrow
        model.preferences = MarkupPreferences(data: settings.markupPreferences)
        model.tool = MarkupTool(rawValue: settings.lastMarkupTool)
            .flatMap { MarkupTool.palette.contains($0) ? $0 : nil } ?? .arrow
        session = (model, result)
        let view = MarkupView(
            model: model,
            onCopy: { [weak self] image, keepOpen in
                self?.copy(image, scale: result.scale, keepOpen: keepOpen)
            },
            onSave: { [weak self] image in
                self?.save(image, basedOn: result)
            },
            onShare: { [weak self] image in self?.share(image, basedOn: result) },
            onDragOut: { [weak self] image in self?.writeForSharing(image, basedOn: result) },
            onAddImage: { [weak model] placement in
                guard let url = Self.chooseImageFile(title: "Add an Image") else { return }
                guard let image = (try? Data(contentsOf: url)).flatMap(Self.decode) else {
                    HUD.shared.show("That is not an image Snapper can open", style: .failure)
                    return
                }
                model?.insert(image, placement)
            },
            onReleaseFocus: { [weak self] in self?.window?.makeFirstResponder(nil) },
            onClose: { [weak self] in self?.close() }
        )

        let size = fittingSize(for: result)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Markup — \(result.fileURL.lastPathComponent)"
        window.contentView = NSHostingView(rootView: view)
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        window.minSize = NSSize(width: 860, height: 520)
        self.window = window
        installMonitor()

        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    public func close() {
        finishSession(superseded: false)
        window?.orderOut(nil)
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }

    /// For quitting with the editor still open: keeps the edits and does nothing else. The window
    /// and the activation policy are left alone, as the process is going anyway, and the session
    /// is reported through `onSuperseded`, since there is nowhere left to show the edited capture —
    /// only somewhere to record it.
    public func finishForTermination() {
        finishSession(superseded: true)
    }

    /// Writes the annotations into the capture being edited and remembers the tool, whichever way
    /// the editor was closed — the button, the window's own close box, an export, or another
    /// capture being opened over it (`superseded`).
    private func finishSession(superseded: Bool) {
        guard let (model, result) = session else { return }
        session = nil
        removeMonitor()
        settings.lastMarkupTool = model.tool.rawValue
        settings.markupPreferences = model.preferences.data
        settings.lastMarkupShape = model.lastShape.rawValue

        guard model.hasEdits, let edited = model.flattened() else { return }

        // A capture still in scratch is a working copy, so the edits replace it. One the user has
        // already saved somewhere is theirs: that file is left exactly as it is and the edited
        // version becomes a new scratch capture instead — under a name of its own, so marking up
        // the same saved file twice cannot overwrite the first marked-up copy.
        //
        // Either way the file is written in the format scratch captures are always in, whatever
        // the save setting says. Saving one later moves it as it is when the formats agree, and
        // the preview, clipboard and OCR all read it back, so its bytes must be what its name says.
        let format = CaptureRequest.captureFormat
        let destination: URL
        if result.isTemporary, result.fileURL.pathExtension.lowercased() == format.fileExtension {
            destination = result.fileURL
        } else if result.isTemporary {
            // A working copy under another extension — left in scratch by an older version, which
            // wrote the save format here. Replaced by a PNG of the same name, so the bytes and the
            // name agree again.
            destination = FilenameTemplate.uniqueURL(
                directory: result.fileURL.deletingLastPathComponent(),
                basename: result.fileURL.deletingPathExtension().lastPathComponent,
                fileExtension: format.fileExtension
            )
        } else {
            destination = FilenameTemplate.uniqueURL(
                directory: AppInfo.scratchDirectory,
                basename: result.fileURL.deletingPathExtension().lastPathComponent + " marked up",
                fileExtension: format.fileExtension
            )
        }

        do {
            try ImageWriter.write(edited, to: destination, format: format, scale: result.scale)
        } catch {
            HUD.shared.show("Could not keep the markup: \(error.localizedDescription)",
                            style: .failure, duration: 3)
            return
        }
        if result.isTemporary, destination != result.fileURL {
            try? FileManager.default.removeItem(at: result.fileURL)
        }

        var updated = result
        updated.fileURL = destination
        updated.image = edited
        // Temporary either way: the edits either replaced a scratch file, or went into a new one
        // beside the saved original. Neither is a file the user has chosen a home for yet.
        updated.isTemporary = true
        if superseded {
            onSuperseded?(updated)
        } else {
            onEdited?(updated)
        }
    }

    public func windowWillClose(_ notification: Notification) {
        finishSession(superseded: false)
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: - Export

    private func copy(_ image: CGImage, scale: CGFloat, keepOpen: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if let data = ImageWriter.pngData(image, scale: scale) {
            let item = NSPasteboardItem()
            item.setData(data, forType: .png)
            if let tiff = NSImage(data: data)?.tiffRepresentation {
                item.setData(tiff, forType: .tiff)
            }
            pasteboard.writeObjects([item])
        }
        HUD.shared.show("Copied with markup")
        if !keepOpen { close() }
    }

    private func save(_ image: CGImage, basedOn result: CaptureResult) {
        let format = settings.imageFormat
        let panel = NSSavePanel()
        panel.title = "Save Marked-Up Screenshot"
        panel.directoryURL = settings.followMovedSaveDirectory()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true

        let stem = result.fileURL.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(stem) marked up.\(format.fileExtension)"

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try ImageWriter.write(image, to: url, format: format, scale: result.scale)
            onSaved?(url)
            HUD.shared.show("Saved to \(url.deletingLastPathComponent().lastPathComponent)")
            close()
        } catch {
            HUD.shared.show("Could not save: \(error.localizedDescription)", style: .failure, duration: 3)
        }
    }

    /// A file for another app to take. Kept in scratch like any other capture nobody has saved, and
    /// cleared out with them; the app it goes to may not read it until well after the drop.
    private func writeForSharing(_ image: CGImage, basedOn result: CaptureResult) -> URL? {
        let format = CaptureRequest.captureFormat
        let url = FilenameTemplate.uniqueURL(
            directory: AppInfo.scratchDirectory,
            basename: result.fileURL.deletingPathExtension().lastPathComponent + " marked up",
            fileExtension: format.fileExtension)
        do {
            try ImageWriter.write(image, to: url, format: format, scale: result.scale)
            return url
        } catch {
            HUD.shared.show("Could not prepare the image: \(error.localizedDescription)", style: .failure, duration: 3)
            return nil
        }
    }

    private func share(_ image: CGImage, basedOn result: CaptureResult) {
        guard let view = window?.contentView, let url = writeForSharing(image, basedOn: result) else { return }
        let point = view.convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        NSSharingServicePicker(items: [url])
            .show(relativeTo: NSRect(origin: point, size: CGSize(width: 1, height: 1)), of: view, preferredEdge: .maxY)
    }

    // MARK: - Images coming in

    static func chooseImageFile(title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Decodes at full size and the right way up: photos carry their rotation as a tag.
    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ] as CFDictionary)
    }

    private func paste(into model: MarkupModel) -> Bool {
        let pasteboard = NSPasteboard.general
        // A file copied in Finder also puts its icon on the pasteboard, so the file comes first.
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]) as? [URL]
        let data = files?.first.flatMap { try? Data(contentsOf: $0) }
            ?? pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
        guard let image = data.flatMap(Self.decode) else { return false }
        model.insert(image, .onTop)
        return true
    }

    // MARK: - Keys and scrolling

    /// Single-key shortcuts, zooming and panning are watched for here rather than in SwiftUI, which
    /// only delivers them to a view holding the keyboard focus — and nothing in the editor does.
    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .scrollWheel, .magnify]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.handles(event) ?? false } ? nil : event
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handles(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, window.attachedSheet == nil,
              let model = session?.model else { return false }
        let modifiers = MarkupModifiers(event.modifierFlags)

        switch event.type {
        case .magnify:
            guard let pointer = model.pointer else { return false }
            model.setZoom(model.zoom * (1 + event.magnification), around: pointer)
            return true

        case .scrollWheel:
            guard let pointer = model.pointer else { return false }
            // A wheel reports lines where a trackpad reports points.
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            if modifiers.contains(.command) {
                model.setZoom(model.zoom * exp(event.scrollingDeltaY * unit * 0.01), around: pointer)
            } else {
                model.panBy(dx: event.scrollingDeltaX * unit, dy: event.scrollingDeltaY * unit)
            }
            return true

        case .keyUp:
            guard event.keyCode == 49, model.isPanning else { return false }
            model.isPanning = false
            return true

        case .keyDown:
            // A field in the background panel has the keyboard: every key is its own. The text box on
            // the picture is the exception, as Esc finishes it.
            let isInField = window.firstResponder is NSText
            if isInField, model.pendingTextOrigin == nil {
                // Return and Esc are done with the field, not with the editor: left alone they press
                // Save and Close.
                guard [36, 53, 76].contains(event.keyCode) else { return false }
                window.makeFirstResponder(nil)
                return true
            }
            let characters = event.charactersIgnoringModifiers ?? ""
            if !isInField {
                if modifiers == .command, characters == "v" { return paste(into: model) }
                if event.keyCode == 49, modifiers.isEmpty {
                    if model.zoom > 1 { model.isPanning = true }
                    return true
                }
            }
            if modifiers == .command, characters == "s", let result = session?.result {
                if let image = model.flattened() { save(image, basedOn: result) }
                return true
            }
            return model.handleKey(characters, keyCode: event.keyCode, modifiers: modifiers)

        default:
            return false
        }
    }

    private func fittingSize(for result: CaptureResult) -> NSSize {
        let point = result.pointSize
        let maxWidth: CGFloat = 1100
        let maxHeight: CGFloat = 780
        let scale = min(maxWidth / max(point.width, 1), maxHeight / max(point.height, 1), 1)
        return NSSize(
            width: max(960, point.width * scale + 64),
            height: max(580, point.height * scale + 160)
        )
    }
}
