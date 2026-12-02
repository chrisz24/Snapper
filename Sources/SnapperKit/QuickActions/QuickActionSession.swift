import Foundation
import AppKit

/// Owns one capture's quick-action window: the deadline, and the hotkeys that are live during it.
///
/// The lifetime of this object *is* the "quick actions that last for a set amount of time"
/// behaviour. While it lives, ⌘C and friends are grabbed system-wide; when it dies they go back to
/// whatever app the user is in. Exactly one may be active at a time.
@MainActor
public final class QuickActionSession {
    public let result: CaptureResult
    private let bindings: HotkeyBindings
    private var tokens: [HotkeyToken] = []
    private var appSwitchObserver: NSObjectProtocol?
    private var clickMonitor: Any?

    public private(set) var isActive = true
    public private(set) var keysAreGrabbed = false

    public var onAction: ((QuickAction) -> Void)?
    /// Fired when the session ends for any reason other than an action being run.
    public var onExpire: (() -> Void)?

    // Defaulted to nil rather than `.shared`: a default argument is evaluated at the call site,
    // which is not guaranteed to be main-actor isolated.
    public init(result: CaptureResult, bindings: HotkeyBindings? = nil) {
        self.result = result
        self.bindings = bindings ?? .shared
    }

    // MARK: - Key grab

    /// Takes over the quick-action shortcuts system-wide.
    public func grabKeys() {
        guard isActive, !keysAreGrabbed else { return }
        keysAreGrabbed = true

        for action in QuickAction.allCases {
            guard bindings.isEnabled(action) else { continue }
            if action.requiresSavedFile && result.isTemporary { continue }

            let hotkey = bindings.hotkey(for: action)
            if let token = HotkeyManager.shared.register(hotkey, handler: { [weak self] in
                self?.fire(action)
            }) {
                tokens.append(token)
            }
        }
    }

    /// Hands the shortcuts back to whatever app the user is in.
    public func releaseKeys() {
        guard keysAreGrabbed else { return }
        keysAreGrabbed = false
        HotkeyManager.shared.unregister(tokens)
        tokens = []
    }

    /// How long after a capture an app activation is treated as the capture's own churn — the
    /// selection UI handing focus back — rather than the user switching away.
    nonisolated static let settleInterval: TimeInterval = 0.4

    /// Releases the keys the moment the user moves on: switches to another app, or clicks anywhere
    /// outside Snapper — including back into the app they captured from, which a switch alone never
    /// notices — so a ⌘C meant for their editor is never swallowed by a preview they have already
    /// mentally moved on from.
    public func releaseWhenUserMovesOn() {
        guard appSwitchObserver == nil, isActive else { return }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let startedAt = Date()
        // The app the capture was taken from. Its re-activation during the settle window is the
        // capture finishing, not the user leaving.
        //
        // If the capture tool is still frontmost when this runs — its exit can reach us before the
        // workspace has noticed — there is no baseline yet: the first app to come forward during
        // the settle window becomes it, instead of counting as the user leaving.
        let frontmost = NSWorkspace.shared.frontmostApplication
        var baselinePID = Self.isCaptureTool(frontmost) ? nil : frontmost?.processIdentifier

        // Installed straight away rather than after the settle delay: a switch made inside that
        // window used to go unseen, leaving the keys grabbed until the preview expired.
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // Our own activation (the Save panel, the editor) is not switching away.
            guard let app, app.processIdentifier != ownPID else { return }

            let settling = Date().timeIntervalSince(startedAt) < Self.settleInterval
            let isCaptureTool = Self.isCaptureTool(app)
            if settling && (isCaptureTool || app.processIdentifier == baselinePID || baselinePID == nil) {
                if !isCaptureTool { baselinePID = app.processIdentifier }
                return
            }
            MainActor.assumeIsolated {
                self?.invalidate()
            }
        }

        // A global monitor only ever sees events bound for other apps, so clicks on the preview
        // itself, or in Snapper's own windows, never end the session. Mouse events need no
        // Accessibility permission, unlike key events.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.invalidate()
            }
        }
    }

    private nonisolated static func isCaptureTool(_ app: NSRunningApplication?) -> Bool {
        app?.executableURL?.standardizedFileURL == ScreencaptureCLIEngine.executable
    }

    private func fire(_ action: QuickAction) {
        guard isActive else { return }
        onAction?(action)
    }

    public func invalidate() {
        guard isActive else { return }
        isActive = false
        releaseKeys()
        removeObservers()
        onExpire?()
    }

    private func removeObservers() {
        if let appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appSwitchObserver)
            self.appSwitchObserver = nil
        }
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    deinit {
        let captured = tokens
        let observer = appSwitchObserver
        let monitor = clickMonitor
        Task { @MainActor in
            HotkeyManager.shared.unregister(captured)
            if let observer {
                NSWorkspace.shared.notificationCenter.removeObserver(observer)
            }
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}
