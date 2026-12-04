import Foundation
import AppKit
import Carbon.HIToolbox

/// Shortcuts that are live for the whole session.
public enum GlobalAction: String, CaseIterable, Codable, Sendable {
    case captureRegion, captureWindow, captureFullScreen, recordScreen, ocrRegion, ocrLastCapture

    public var title: String {
        switch self {
        case .captureRegion: "Capture Selection"
        case .captureWindow: "Capture Window"
        case .captureFullScreen: "Capture Screen"
        case .recordScreen: "Record Screen"
        case .ocrRegion: "Copy Text from Selection"
        case .ocrLastCapture: "Copy Text from Last Capture"
        }
    }

    /// The three capture shortcuts take over ⌘⇧3, ⌘⇧4 and ⌘⇧5 — the combinations macOS uses for
    /// its own screenshots. That only works where the system's versions have been switched off in
    /// Keyboard Settings — where they are still active, macOS handles them first and Snapper never
    /// sees the keystroke. The Shortcuts pane checks the system's table and says so outright.
    public var defaultHotkey: Hotkey { defaultHotkey(followingLayout: true) }

    /// `followingLayout: false` is the shipped definition on a US keyboard, which is what a stored
    /// override is compared against to decide whether it is redundant. Comparing against the
    /// layout-resolved default instead deleted real choices: ⇧⌘S for text recognition, recorded on
    /// a US layout, matched "⇧⌘O" on Dvorak — where O sits on the S key — and was dropped.
    public func defaultHotkey(followingLayout: Bool) -> Hotkey {
        switch self {
        case .captureRegion:     Hotkey(keyCode: UInt32(kVK_ANSI_4), modifiers: [.command, .shift])
        case .captureWindow:     Hotkey(keyCode: UInt32(kVK_ANSI_5), modifiers: [.command, .shift])
        case .captureFullScreen: Hotkey(keyCode: UInt32(kVK_ANSI_3), modifiers: [.command, .shift])
        case .recordScreen:      Hotkey(keyCode: UInt32(kVK_ANSI_6), modifiers: [.command, .shift])
        case .ocrRegion:         Hotkey(character: "o", ansiKeyCode: kVK_ANSI_O, modifiers: [.command, .shift],
                                        followingLayout: followingLayout)
        case .ocrLastCapture:    Hotkey(character: "o", ansiKeyCode: kVK_ANSI_O, modifiers: [.command, .option],
                                        followingLayout: followingLayout)
        }
    }
}

/// Actions offered while a capture's preview is on screen.
public enum QuickAction: String, CaseIterable, Codable, Sendable {
    case copyImage, saveAs, saveToDefault, ocr, markup, revealInFinder, openInPreview, delete, dismiss

    public var title: String {
        switch self {
        case .copyImage: "Copy to Clipboard"
        case .saveAs: "Save As…"
        case .saveToDefault: "Save to Default Folder"
        case .ocr: "Copy Text (OCR)"
        case .markup: "Markup…"
        case .revealInFinder: "Reveal in Finder"
        case .openInPreview: "Open in Preview"
        case .delete: "Delete"
        case .dismiss: "Dismiss"
        }
    }

    /// The title as it reads for this capture.
    public func title(for result: CaptureResult) -> String {
        guard result.isRecording else { return title }
        return switch self {
        case .markup: "Trim…"
        case .openInPreview: "Open"
        default: title
        }
    }

    /// Whether the action means anything for this capture: a recording has no text to read, and a
    /// file still in scratch is nowhere worth revealing.
    public func isAvailable(for result: CaptureResult) -> Bool {
        switch self {
        case .revealInFinder: !result.isTemporary
        case .ocr: !result.isRecording
        case .markup: !result.isRecording || result.isMovie
        default: true
        }
    }

    public var defaultHotkey: Hotkey { defaultHotkey(followingLayout: true) }

    /// See `GlobalAction.defaultHotkey(followingLayout:)`.
    public func defaultHotkey(followingLayout: Bool) -> Hotkey {
        let l = followingLayout
        return switch self {
        case .copyImage:     Hotkey(character: "c", ansiKeyCode: kVK_ANSI_C, modifiers: [.command], followingLayout: l)
        case .saveAs:        Hotkey(character: "s", ansiKeyCode: kVK_ANSI_S, modifiers: [.command], followingLayout: l)
        case .saveToDefault: Hotkey(character: "s", ansiKeyCode: kVK_ANSI_S, modifiers: [.command, .shift], followingLayout: l)
        case .ocr:           Hotkey(character: "o", ansiKeyCode: kVK_ANSI_O, modifiers: [.command], followingLayout: l)
        case .markup:        Hotkey(character: "e", ansiKeyCode: kVK_ANSI_E, modifiers: [.command], followingLayout: l)
        case .revealInFinder: Hotkey(character: "r", ansiKeyCode: kVK_ANSI_R, modifiers: [.command], followingLayout: l)
        case .openInPreview: Hotkey(keyCode: UInt32(kVK_Return), modifiers: [.command])
        case .delete:        Hotkey(keyCode: UInt32(kVK_Delete), modifiers: [.command])
        case .dismiss:       Hotkey(keyCode: UInt32(kVK_Escape), modifiers: [.command])
        }
    }

    /// Whether the shortcut is taken over by default while a preview is up.
    ///
    /// Off for the three whose combinations other apps lean on hardest: ⌘↩ sends a message in Mail,
    /// Messages and Slack, ⌘R reloads a browser, and ⌘⇧S is Save As or Duplicate almost everywhere.
    /// Grabbing those for the few seconds after every capture swallowed real work. The actions
    /// themselves stay in the preview's right-click menu either way; this only governs the key.
    public var shortcutIsOnByDefault: Bool {
        switch self {
        case .openInPreview, .revealInFinder, .saveToDefault: false
        default: true
        }
    }

    /// The three named on the preview itself. Advertising them is what keeps the global key grab
    /// honest — you can see what has been taken over while it is taken over. Anything else that is
    /// grabbed is summarised beside them rather than left unmentioned.
    public static let advertised: [QuickAction] = [.copyImage, .saveAs, .delete]
}

/// Persists the user's shortcut choices, falling back to the defaults above.
@MainActor
public final class HotkeyBindings: ObservableObject {
    public static let shared = HotkeyBindings()

    private let defaults: UserDefaults
    private static let globalKey = "hotkeys.global"
    private static let quickKey = "hotkeys.quick"
    private static let disabledQuickKey = "hotkeys.quick.disabled"
    /// Shortcuts that are off by default and that the user has switched on.
    private static let enabledQuickKey = "hotkeys.quick.enabled"

    @Published private var globalOverrides: [String: Hotkey] = [:]
    @Published private var quickOverrides: [String: Hotkey] = [:]
    @Published private var disabledQuickActions: Set<String> = []
    @Published private var enabledQuickActions: Set<String> = []

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        globalOverrides = Self.load(Self.globalKey, from: defaults)
        quickOverrides = Self.load(Self.quickKey, from: defaults)
        disabledQuickActions = Set(defaults.stringArray(forKey: Self.disabledQuickKey) ?? [])
        enabledQuickActions = Set(defaults.stringArray(forKey: Self.enabledQuickKey) ?? [])
        normalise()
    }

    /// Drops overrides that merely restate the current default, which happens when a default
    /// changes to match what someone had already chosen.
    private func normalise() {
        let globalBefore = globalOverrides.count
        let quickBefore = quickOverrides.count

        globalOverrides = globalOverrides.filter { key, value in
            guard let action = GlobalAction(rawValue: key) else { return false }
            return value != action.defaultHotkey(followingLayout: false)
        }
        quickOverrides = quickOverrides.filter { key, value in
            guard let action = QuickAction(rawValue: key) else { return false }
            return value != action.defaultHotkey(followingLayout: false)
        }

        if globalOverrides.count != globalBefore { Self.save(globalOverrides, Self.globalKey, to: defaults) }
        if quickOverrides.count != quickBefore { Self.save(quickOverrides, Self.quickKey, to: defaults) }
    }

    public func hotkey(for action: GlobalAction) -> Hotkey {
        globalOverrides[action.rawValue] ?? action.defaultHotkey
    }

    public func hotkey(for action: QuickAction) -> Hotkey {
        quickOverrides[action.rawValue] ?? action.defaultHotkey
    }

    public func setHotkey(_ hotkey: Hotkey?, for action: GlobalAction) {
        // Storing a value identical to the default would only leave stale clutter behind, and
        // would stop the binding tracking the default if it ever changes.
        if let hotkey, hotkey != action.defaultHotkey {
            globalOverrides[action.rawValue] = hotkey
        } else {
            globalOverrides.removeValue(forKey: action.rawValue)
        }
        Self.save(globalOverrides, Self.globalKey, to: defaults)
    }

    public func setHotkey(_ hotkey: Hotkey?, for action: QuickAction) {
        // An off-by-default shortcut that is on only because it had a combination of its own would
        // switch itself off when that combination is reset. Pinning the choice first keeps it on.
        if !action.shortcutIsOnByDefault, isEnabled(action), !enabledQuickActions.contains(action.rawValue) {
            enabledQuickActions.insert(action.rawValue)
            defaults.set(Array(enabledQuickActions), forKey: Self.enabledQuickKey)
        }
        if let hotkey, hotkey != action.defaultHotkey {
            quickOverrides[action.rawValue] = hotkey
        } else {
            quickOverrides.removeValue(forKey: action.rawValue)
        }
        Self.save(quickOverrides, Self.quickKey, to: defaults)
    }

    /// Whether the action's shortcut is taken over while a preview is up.
    public func isEnabled(_ action: QuickAction) -> Bool {
        if disabledQuickActions.contains(action.rawValue) { return false }
        if enabledQuickActions.contains(action.rawValue) { return true }
        return isOnWithoutExplicitChoice(action)
    }

    /// Off-by-default shortcuts stay on for anyone who had already given one a combination of
    /// their own: rebinding it was a clear statement that they use it, and an upgrade should not
    /// quietly take it away.
    private func isOnWithoutExplicitChoice(_ action: QuickAction) -> Bool {
        action.shortcutIsOnByDefault || quickOverrides[action.rawValue] != nil
    }

    public func setEnabled(_ enabled: Bool, for action: QuickAction) {
        // Recorded explicitly either way, so the choice holds whatever later happens to the
        // combination itself.
        disabledQuickActions.remove(action.rawValue)
        enabledQuickActions.remove(action.rawValue)
        if enabled != isOnWithoutExplicitChoice(action) || !action.shortcutIsOnByDefault {
            if enabled { enabledQuickActions.insert(action.rawValue) }
            else { disabledQuickActions.insert(action.rawValue) }
        }
        defaults.set(Array(disabledQuickActions), forKey: Self.disabledQuickKey)
        defaults.set(Array(enabledQuickActions), forKey: Self.enabledQuickKey)
    }

    public func resetToDefaults() {
        globalOverrides = [:]
        quickOverrides = [:]
        disabledQuickActions = []
        enabledQuickActions = []
        defaults.removeObject(forKey: Self.globalKey)
        defaults.removeObject(forKey: Self.quickKey)
        defaults.removeObject(forKey: Self.disabledQuickKey)
        defaults.removeObject(forKey: Self.enabledQuickKey)
    }

    /// Any other action already using this combination — surfaced by the recorder as a warning.
    ///
    /// A quick action whose shortcut is switched off is not using its combination, so it is no
    /// conflict.
    public func conflict(with hotkey: Hotkey, excludingGlobal: GlobalAction? = nil, excludingQuick: QuickAction? = nil) -> String? {
        for action in GlobalAction.allCases where action != excludingGlobal {
            if self.hotkey(for: action) == hotkey { return action.title }
        }
        for action in QuickAction.allCases where action != excludingQuick && isEnabled(action) {
            if self.hotkey(for: action) == hotkey { return action.title }
        }
        return nil
    }

    private static func load(_ key: String, from defaults: UserDefaults) -> [String: Hotkey] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: Hotkey].self, from: data)
        else { return [:] }
        return decoded
    }

    private static func save(_ value: [String: Hotkey], _ key: String, to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}
