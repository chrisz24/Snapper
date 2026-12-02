import AppKit
import SwiftUI

/// Hosts the markup editor.
@MainActor
public final class MarkupWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let settings: SettingsStore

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
        model.tool = MarkupTool(rawValue: settings.lastMarkupTool) ?? .arrow
        session = (model, result)
        let view = MarkupView(
            model: model,
            onCopy: { [weak self] image in
                self?.copy(image, scale: result.scale)
            },
            onSave: { [weak self] image in
                self?.save(image, basedOn: result)
            },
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
        window.minSize = NSSize(width: 620, height: 480)
        self.window = window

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
        settings.lastMarkupTool = model.tool.rawValue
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

    private func copy(_ image: CGImage, scale: CGFloat) {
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
        close()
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

    private func fittingSize(for result: CaptureResult) -> NSSize {
        let point = result.pointSize
        let maxWidth: CGFloat = 1100
        let maxHeight: CGFloat = 780
        let scale = min(maxWidth / max(point.width, 1), maxHeight / max(point.height, 1), 1)
        return NSSize(
            width: max(700, point.width * scale + 40),
            height: max(520, point.height * scale + 110)
        )
    }
}
