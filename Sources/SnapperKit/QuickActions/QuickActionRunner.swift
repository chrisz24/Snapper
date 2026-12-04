import Foundation
import AppKit
import UniformTypeIdentifiers

/// Executes a quick action against a capture.
@MainActor
public final class QuickActionRunner {
    private let settings: SettingsStore

    /// The preview of this capture should go away (the action is done with it). Carries the
    /// capture as it now is, so only its own preview is dismissed — an action chosen from a menu
    /// left open while another capture arrived must not take the newer preview down with it.
    public var onRequestDismiss: ((CaptureResult) -> Void)?
    public var onRequestOCR: ((CaptureResult) -> Void)?
    public var onRequestMarkup: ((CaptureResult) -> Void)?
    /// The capture changed on disk (saved, moved) and callers holding it should update. The second
    /// value is the capture as it was before, so a history entry can follow the file rather than
    /// being left pointing at where it used to be.
    public var onResultUpdated: ((_ updated: CaptureResult, _ previous: CaptureResult) -> Void)?
    /// The capture was deleted or moved to the Trash, so nothing should keep offering it.
    public var onDiscarded: ((CaptureResult) -> Void)?

    public init(settings: SettingsStore) {
        self.settings = settings
    }

    public func run(_ action: QuickAction, on result: CaptureResult) {
        switch action {
        case .copyImage:
            ClipboardWriter.write(result)
            HUD.shared.show("Copied to clipboard")
            onRequestDismiss?(result)

        case .saveAs:
            saveAs(result)

        case .saveToDefault:
            saveToDefaultFolder(result)

        case .ocr:
            onRequestOCR?(result)

        case .markup:
            onRequestMarkup?(result)

        case .revealInFinder:
            NSWorkspace.shared.activateFileViewerSelecting([result.fileURL])
            onRequestDismiss?(result)

        case .openInPreview:
            NSWorkspace.shared.open(result.fileURL)
            onRequestDismiss?(result)

        case .delete:
            discard(result)

        case .dismiss:
            onRequestDismiss?(result)
        }
    }

    // MARK: - Saving

    private func saveAs(_ result: CaptureResult) {
        // An accessory-policy app has to come forward for a modal panel to be usable, so remember
        // where focus was and hand it back afterwards.
        let previousApp = NSWorkspace.shared.frontmostApplication

        // The polite `activate()` declines when another app owns the front, which left the panel
        // up but not key — typing went to the app behind it.
        NSApp.activate(ignoringOtherApps: true)

        // Every Snapper shortcut stands down while the panel is up. The preview's are grabbed
        // system-wide, and Carbon takes them before any window sees them, so ⌘⌫ in the name field
        // discarded the very capture being saved and ⌘C copied the image instead of the text.
        HotkeyManager.shared.suspendAll()
        defer { HotkeyManager.shared.resumeAll() }

        let format = settings.imageFormat
        let panel = NSSavePanel()
        panel.title = result.isRecording ? "Save Recording" : "Save Screenshot"
        panel.directoryURL = settings.followMovedSaveDirectory()
        panel.nameFieldStringValue = suggestedName(for: result, format: format)
        panel.allowedContentTypes = [result.isRecording
            ? UTType(filenameExtension: result.fileURL.pathExtension) ?? .movie : format.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.level = .modalPanel

        let response = panel.runModal()
        defer { previousApp?.activate() }

        guard response == .OK, let destination = panel.url else {
            return // cancelled; the preview stays up so another action is still possible
        }

        do {
            try write(result, to: destination, format: format)
            var updated = result
            updated.fileURL = destination
            updated.isTemporary = false
            onResultUpdated?(updated, result)
            HUD.shared.show("Saved to \(destination.deletingLastPathComponent().lastPathComponent)")
            onRequestDismiss?(updated)
        } catch {
            HUD.shared.show("Could not save: \(error.localizedDescription)", style: .failure, duration: 3)
        }
    }

    private func saveToDefaultFolder(_ result: CaptureResult) {
        let format = settings.imageFormat
        let directory = settings.followMovedSaveDirectory()
        let destination = FilenameTemplate.uniqueURL(
            directory: directory,
            basename: (suggestedName(for: result, format: format) as NSString).deletingPathExtension,
            fileExtension: result.isRecording ? result.fileURL.pathExtension : format.fileExtension
        )
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try write(result, to: destination, format: format)
            var updated = result
            updated.fileURL = destination
            updated.isTemporary = false
            onResultUpdated?(updated, result)
            HUD.shared.show("Saved to \(directory.lastPathComponent)")
            onRequestDismiss?(updated)
        } catch {
            HUD.shared.show("Could not save: \(error.localizedDescription)", style: .failure, duration: 3)
        }
    }

    private func write(_ result: CaptureResult, to destination: URL, format: ImageFormat) throws {
        if result.isRecording, !result.isTemporary {
            // Already saved somewhere, so this is a second copy. Saving over itself changes nothing.
            guard destination.standardizedFileURL != result.fileURL.standardizedFileURL else { return }
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: result.fileURL, to: destination)
        } else if result.isTemporary, result.isRecording || format == CaptureRequest.captureFormat {
            // Same format and the source is scratch — a move preserves the exact bytes and DPI.
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: result.fileURL, to: destination)
        } else {
            try ImageWriter.write(result.image, to: destination, format: format, scale: result.scale)
        }
    }

    private func suggestedName(for result: CaptureResult, format: ImageFormat) -> String {
        let fileExtension = result.isRecording ? result.fileURL.pathExtension : format.fileExtension
        // A scratch capture was already given its templated name when it was taken, while the
        // frontmost app was still known. Re-rendering here would lose {app}, so a capture saved by
        // hand was named differently from the same capture saved automatically.
        if !result.isTemporary || !result.fileURL.lastPathComponent.hasPrefix(CaptureCoordinator.unnamedPrefix) {
            return result.fileURL.deletingPathExtension().lastPathComponent + "." + fileExtension
        }
        let context = FilenameContext(
            date: result.createdAt,
            pixelWidth: result.image.width,
            pixelHeight: result.image.height,
            modeName: CaptureCoordinator.modeName(for: result.mode)
        )
        let template = result.isRecording
            ? FilenameTemplate.forRecording(settings.filenameTemplate) : settings.filenameTemplate
        return FilenameTemplate.render(template, context: context) + "." + fileExtension
    }

    // MARK: - Deleting

    private func discard(_ result: CaptureResult) {
        if result.isTemporary {
            // Never saved anywhere the user can see — removing it outright is honest.
            try? FileManager.default.removeItem(at: result.fileURL)
            HUD.shared.show("Discarded", style: .info)
        } else {
            // It has a home the user chose, so it goes to the Trash where it can be recovered.
            NSWorkspace.shared.recycle([result.fileURL]) { _, _ in }
            HUD.shared.show("Moved to Trash", style: .info)
        }
        onDiscarded?(result)
        onRequestDismiss?(result)
    }
}
