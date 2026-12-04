import AppKit
import SwiftUI

/// Shows the thumbnail, runs its countdown, and owns the quick-action session that goes with it.
@MainActor
public final class PreviewController: NSObject, NSMenuDelegate {
    private let settings: SettingsStore
    private let bindings: HotkeyBindings

    private var panel: PreviewPanel?
    private var model: PreviewModel?
    private var session: QuickActionSession?
    private var ticker: Timer?
    private var remaining: TimeInterval = 0
    private var total: TimeInterval = 0
    private var currentResult: CaptureResult?
    /// Tracked here, not read from the model, so a menu closing or a drag ending can tell whether
    /// the pointer is still resting on the preview before restarting the clock.
    private var isHovering = false
    /// Polls for the end of a drag-out; SwiftUI's `onDrag` reports only the start.
    private var dragWatcher: Timer?
    /// The screen chosen when the preview was shown. Remembered rather than re-queried, so a
    /// pointer that wanders afterwards cannot move the goalposts.
    private var targetScreen: NSScreen?

    /// A quick action fired for the capture currently on screen.
    public var onAction: ((QuickAction, CaptureResult) -> Void)?
    /// The thumbnail was clicked.
    public var onOpen: ((CaptureResult) -> Void)?

    private let inset: CGFloat = 16

    public init(settings: SettingsStore, bindings: HotkeyBindings? = nil) {
        self.settings = settings
        self.bindings = bindings ?? .shared
        super.init()
    }

    public var isShowing: Bool { panel != nil }

    /// Test hooks, so the panel's placement and key grab can be asserted rather than eyeballed.
    public var debugPanelFrame: NSRect? { panel?.frame }
    public var debugTargetScreen: NSScreen? { targetScreen }
    public var debugKeysGrabbed: Bool { session?.keysAreGrabbed ?? false }
    public var debugProgress: Double { model?.progress ?? -1 }

    /// Test hook: the right-click menu as the panel would present it.
    public func debugContextMenu() -> NSMenu? { buildContextMenu() }

    // MARK: - Presentation

    /// With no thumbnail there is nothing to dismiss by hand, so "until dismissed" would leave the
    /// keys grabbed indefinitely. The quick-action window falls back to this instead.
    static let durationWithoutThumbnail: TimeInterval = 5

    /// Shows the preview. `grabsKeys` false shows it without taking any shortcuts — for when a
    /// Snapper window of its own (the text review panel) has the keyboard, where a grabbed ⌘C
    /// would copy the image instead of the selected text.
    public func show(_ result: CaptureResult, grabsKeys: Bool = true) {
        // A new capture supersedes whatever was on screen, releasing its keys first.
        dismiss(animated: false)

        guard settings.showPreview else {
            // Even with the thumbnail off, the quick-action window should still apply — and it
            // needs the capture to act on, or every grabbed key is swallowed for nothing.
            self.currentResult = result
            if grabsKeys { startSession(for: result) }
            scheduleExpiry(maximum: Self.durationWithoutThumbnail)
            return
        }

        let thumbnailSize = self.thumbnailSize(for: result)
        let model = PreviewModel(image: NSImage(cgImage: result.image, size: result.pointSize))
        model.isTextCapture = result.mode.isForOCR
        model.duration = result.duration
        model.canBeMarkedUp = QuickAction.markup.isAvailable(for: result)
        model.showsCountdown = settings.previewDuration > 0
        model.hints = grabsKeys ? hints(for: result) : []
        model.dragURL = result.fileURL
        model.onDragStart = { [weak self] in
            self?.pauseForDrag()
        }
        model.onClick = { [weak self] in
            guard let self, let current = self.currentResult else { return }
            self.onOpen?(current)
            self.dismiss()
        }
        model.onHoverChange = { [weak self] hovering in
            self?.handleHover(hovering)
        }
        model.onClose = { [weak self] in
            self?.dismiss()
        }

        let hosting = PreviewHostingView(
            rootView: PreviewView(model: model, thumbnailSize: thumbnailSize)
        )
        hosting.menuBuilder = { [weak self] in self?.buildContextMenu() }

        // Measured from the view rather than recomputed here. Keeping a second copy of the
        // padding and row heights in the controller meant a tweak to the layout silently pushed
        // the panel off its corner by the difference.
        hosting.layoutSubtreeIfNeeded()
        let contentSize = hosting.fittingSize

        let panel = PreviewPanel(size: contentSize)
        panel.contentView = hosting
        panel.setContentSize(contentSize)

        let panelSize = panel.frame.size
        let destination = origin(for: panelSize)
        // Slide in from just outside the resting position, matching the system's own preview.
        let entryOffset: CGFloat = settings.previewCorner == .bottomLeft || settings.previewCorner == .topLeft ? -40 : 40
        panel.setFrameOrigin(NSPoint(x: destination.x + entryOffset, y: destination.y))
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            // setFrame, not setFrameOrigin: NSWindow's animator proxy only animates the former,
            // and the latter silently leaves the window at its entry offset.
            panel.animator().setFrame(NSRect(origin: destination, size: panelSize), display: true)
        }

        self.panel = panel
        self.model = model
        self.currentResult = result

        if grabsKeys { startSession(for: result) }
        scheduleExpiry()
    }

    public func dismiss(animated: Bool = true) {
        ticker?.invalidate()
        ticker = nil
        dragWatcher?.invalidate()
        dragWatcher = nil
        session?.invalidate()
        session = nil
        currentResult = nil
        isHovering = false

        // The outgoing panel keeps reporting hover while it slides away, and its hover-exit used
        // to start a ticker for whatever preview came next.
        model?.onHoverChange = nil
        model?.onClick = nil
        model?.onClose = nil
        model?.onDragStart = nil

        guard let panel else {
            model = nil
            return
        }
        self.panel = nil
        self.model = nil

        guard animated else {
            panel.orderOut(nil)
            return
        }

        let exitOffset: CGFloat = settings.previewCorner == .bottomLeft || settings.previewCorner == .topLeft ? -30 : 30
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(
                panel.frame.offsetBy(dx: exitOffset, dy: 0),
                display: true
            )
        } completionHandler: {
            panel.orderOut(nil)
        }
    }

    /// Keeps the on-screen thumbnail in step after an action moves or rewrites its file — but only
    /// if it is still showing that capture. An action run on an older capture (from a menu left
    /// open as a new one arrived) must not swap the newer preview's capture for the old one.
    public func update(with result: CaptureResult, replacing previous: URL) {
        guard currentResult?.fileURL == previous else { return }
        currentResult = result
        model?.dragURL = result.fileURL
    }

    /// Dismisses the preview only if it is showing this capture.
    public func dismiss(ifShowing url: URL) {
        guard currentResult?.fileURL == url else { return }
        dismiss()
    }

    // MARK: - Quick actions

    private func startSession(for result: CaptureResult) {
        let session = QuickActionSession(result: result, bindings: bindings)
        session.onAction = { [weak self] action in
            guard let self, let current = self.currentResult else { return }
            self.onAction?(action, current)
        }
        // Once the keys have been handed back the preview is still useful with the mouse, but it
        // must stop claiming shortcuts it no longer holds.
        session.onExpire = { [weak self] in
            self?.model?.hints = []
        }
        self.session = session

        switch settings.quickActionActivation {
        case .global:
            session.grabKeys()
            if settings.releaseOnAppSwitch {
                session.releaseWhenUserMovesOn()
            }
        case .hoverOnly:
            break // grabbed on hover instead
        }
    }

    /// A menu that is open counts as the user deciding, so the clock must not run out underneath
    /// them — the same reasoning as pausing on hover. Without this the preview could vanish
    /// mid-menu and take the menu's target with it.
    public func menuWillOpen(_ menu: NSMenu) {
        ticker?.invalidate()
        ticker = nil
    }

    public func menuDidClose(_ menu: NSMenu) {
        resumeCountdownIfIdle()
    }

    private func handleHover(_ hovering: Bool) {
        guard panel != nil else { return }
        isHovering = hovering

        // Hovering means the user is still deciding — stop the clock rather than yanking the
        // thumbnail out from under the pointer.
        if hovering {
            ticker?.invalidate()
            ticker = nil
        } else {
            resumeCountdownIfIdle()
        }

        if settings.quickActionActivation == .hoverOnly {
            hovering ? session?.grabKeys() : session?.releaseKeys()
        }
    }

    /// Restarts the clock only when nothing is holding it: not while the pointer rests on the
    /// preview (Esc out of the menu without moving), and not while a drag-out is in flight (the
    /// pointer leaves the panel the moment a drag starts, and expiring mid-drag released the
    /// panel the drag came from).
    private func resumeCountdownIfIdle() {
        guard panel != nil, !isHovering, dragWatcher == nil,
              remaining > 0, settings.previewDuration > 0 else { return }
        startTicker()
    }

    private func pauseForDrag() {
        ticker?.invalidate()
        ticker = nil
        dragWatcher?.invalidate()
        dragWatcher = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard NSEvent.pressedMouseButtons == 0 else { return }
                timer.invalidate()
                guard let self else { return }
                self.dragWatcher = nil
                self.resumeCountdownIfIdle()
            }
        }
        if let dragWatcher { RunLoop.main.add(dragWatcher, forMode: .common) }
    }

    // MARK: - Right-click menu

    /// Everything the quick-action shortcuts can do, reachable without remembering any of them.
    /// What a menu item was built for. The capture is captured with it: resolving it when the item
    /// is chosen meant a capture that landed while the menu was open — a full-screen grab, an OCR
    /// image — was the one deleted or copied.
    private final class MenuChoice: NSObject {
        let action: QuickAction
        let result: CaptureResult
        init(action: QuickAction, result: CaptureResult) {
            self.action = action
            self.result = result
        }
    }

    private func buildContextMenu() -> NSMenu? {
        guard let result = currentResult else { return nil }

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        // Every action is offered here whether or not its shortcut is switched on — the switch in
        // Settings governs the key grab, and the menu is the way in that needs no key at all.
        let primary: [QuickAction] = [.copyImage, .ocr, .saveAs, .saveToDefault,
                                      .markup, .openInPreview, .revealInFinder]
        for action in primary {
            guard action.isAvailable(for: result) else { continue }
            menu.addItem(item(for: action, result: result))
        }

        menu.addItem(.separator())
        menu.addItem(item(for: .delete, result: result))
        menu.addItem(item(for: .dismiss, result: result))
        return menu
    }

    private func item(for action: QuickAction, result: CaptureResult) -> NSMenuItem {
        let hotkey = bindings.hotkey(for: action)
        // Only a shortcut that is actually live is shown beside its item.
        let showsShortcut = bindings.isEnabled(action)
        let menuItem = NSMenuItem(
            title: action.title(for: result),
            action: #selector(contextMenuItemSelected(_:)),
            keyEquivalent: showsShortcut ? hotkey.keyEquivalentString : ""
        )
        menuItem.keyEquivalentModifierMask = showsShortcut ? hotkey.modifiers : []
        menuItem.target = self
        menuItem.representedObject = MenuChoice(action: action, result: result)
        menuItem.isEnabled = true
        return menuItem
    }

    @objc private func contextMenuItemSelected(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? MenuChoice else { return }

        // Dismiss first, so the preview gets out of the way the moment a choice is made rather
        // than lingering behind whatever the action opens — but only if it is still the preview
        // this menu belonged to.
        if currentResult?.fileURL == choice.result.fileURL {
            dismiss()
        }

        guard choice.action != .dismiss else { return }
        onAction?(choice.action, choice.result)
    }

    // MARK: - Countdown

    private func scheduleExpiry(maximum: TimeInterval? = nil) {
        total = settings.previewDuration
        if let maximum, total <= 0 || total > maximum { total = maximum }
        remaining = total
        model?.progress = 1

        guard total > 0 else {
            model?.showsCountdown = false
            return // "until dismissed"
        }
        startTicker()
    }

    private func startTicker() {
        ticker?.invalidate()
        let interval: TimeInterval = 1.0 / 30
        ticker = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.remaining -= interval
                self.model?.progress = self.total > 0 ? max(0, self.remaining / self.total) : 0
                if self.remaining <= 0 {
                    self.dismiss()
                }
            }
        }
        // Keep counting while menus or resize loops are running.
        if let ticker { RunLoop.main.add(ticker, forMode: .common) }
    }

    // MARK: - Geometry

    /// The advertised three by name, then a count of anything else that will be grabbed, with the
    /// full list on hover. Naming only three while grabbing eight was the opposite of honest.
    private func hints(for result: CaptureResult) -> [PreviewModel.Hint] {
        let grabbed = QuickAction.allCases.filter { action in
            bindings.isEnabled(action) && action.isAvailable(for: result)
        }

        var hints: [PreviewModel.Hint] = QuickAction.advertised.compactMap { action in
            guard grabbed.contains(action) else { return nil }
            let label: String = switch action {
            case .copyImage: "Copy"
            case .saveAs: "Save"
            case .delete: "Delete"
            default: action.title
            }
            return PreviewModel.Hint(shortcut: bindings.hotkey(for: action).displayString, label: label)
        }

        let others = grabbed.filter { !QuickAction.advertised.contains($0) }
        if !others.isEmpty {
            let list = others
                .map { "\(bindings.hotkey(for: $0).displayString)  \($0.title(for: result))" }
                .joined(separator: "\n")
            hints.append(PreviewModel.Hint(shortcut: "+\(others.count)", label: "more",
                                           detail: "Also taken while this preview is up:\n" + list))
        }
        return hints
    }

    private func thumbnailSize(for result: CaptureResult) -> CGSize {
        let maxEdge = max(120, settings.previewSize)
        let size = result.pointSize
        guard size.width > 0, size.height > 0 else {
            return CGSize(width: maxEdge, height: maxEdge * 0.66)
        }
        let scale = min(maxEdge / size.width, maxEdge / size.height, 1)
        // Very large captures shrink to fit; small ones are never blown up past their real size.
        let effective = scale == 1 ? min(1, maxEdge / max(size.width, size.height)) : scale
        return CGSize(
            width: max(64, (size.width * effective).rounded()),
            height: max(48, (size.height * effective).rounded())
        )
    }

    private func origin(for size: NSSize) -> NSPoint {
        // visibleFrame already excludes the menu bar and the Dock, wherever the user keeps them.
        guard let screen = DisplayLocator.screenUnderPointer ?? NSScreen.main else {
            return NSPoint(x: 100, y: 100)
        }
        targetScreen = screen
        let frame = screen.visibleFrame

        switch settings.previewCorner {
        case .bottomRight:
            return NSPoint(x: frame.maxX - size.width - inset, y: frame.minY + inset)
        case .bottomLeft:
            return NSPoint(x: frame.minX + inset, y: frame.minY + inset)
        case .topRight:
            return NSPoint(x: frame.maxX - size.width - inset, y: frame.maxY - size.height - inset)
        case .topLeft:
            return NSPoint(x: frame.minX + inset, y: frame.maxY - size.height - inset)
        }
    }
}
