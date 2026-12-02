import Foundation
import AppKit
import Carbon.HIToolbox

/// A key combination, stored independently of any windowing framework so it can round-trip
/// through UserDefaults.
public struct Hotkey: Codable, Equatable, Hashable, Sendable {
    /// Virtual key code (kVK_*).
    public var keyCode: UInt32
    /// Raw value of `NSEvent.ModifierFlags`, masked to the four modifiers a shortcut can use.
    public var modifierFlagsRawValue: UInt

    /// The only flags that mean anything to `RegisterEventHotKey`.
    ///
    /// `deviceIndependentFlagsMask` is not enough: it also carries Caps Lock, and the numeric-pad
    /// and function flags every arrow key reports. Keeping those made a combination look modified
    /// when it was not — Caps Lock plus A was accepted, then registered as a bare A that fired on
    /// every "a" typed anywhere — and made otherwise identical shortcuts compare unequal.
    public static let shortcutModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    public init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifierFlagsRawValue = modifiers.intersection(Self.shortcutModifiers).rawValue
    }

    /// Decoding masks too, so a value saved before the mask was narrowed cannot smuggle Caps Lock
    /// back in.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let keyCode = try container.decode(UInt32.self, forKey: .keyCode)
        let raw = try container.decode(UInt.self, forKey: .modifierFlagsRawValue)
        self.init(keyCode: keyCode, modifiers: NSEvent.ModifierFlags(rawValue: raw))
    }

    /// A shortcut for whichever key types `character` in the current layout, falling back to the
    /// US position — so the defaults mean ⌘C on Dvorak or AZERTY too, not "the key where C is on
    /// a US keyboard".
    ///
    /// `followingLayout: false` gives the US position regardless — the fixed form a default is
    /// compared against when deciding whether a stored override merely restates it.
    public init(character: Character, ansiKeyCode: Int, modifiers: NSEvent.ModifierFlags,
                followingLayout: Bool = true) {
        let keyCode = (followingLayout ? KeyboardLayout.keyCode(for: character) : nil) ?? UInt32(ansiKeyCode)
        self.init(keyCode: keyCode, modifiers: modifiers)
    }

    public var modifiers: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifierFlagsRawValue).intersection(Self.shortcutModifiers)
    }

    /// At least one of ⌘, ⌥ or ⌃. Shift alone does not count: ⇧A is just a capital A.
    public var hasCommandLikeModifier: Bool {
        !modifiers.intersection([.command, .option, .control]).isEmpty
    }

    /// F1–F20, which type nothing, so one alone makes a reasonable shortcut — F13 to F19 are a
    /// common choice for screenshots precisely because nothing else uses them.
    public var isFunctionKey: Bool {
        Self.functionKeyCodes.contains(keyCode)
    }

    private static let functionKeyCodes: Set<UInt32> = Set([
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ].map { UInt32($0) })

    /// Carbon modifier mask for `RegisterEventHotKey`.
    public var carbonModifiers: UInt32 {
        var result: UInt32 = 0
        let m = modifiers
        if m.contains(.command) { result |= UInt32(cmdKey) }
        if m.contains(.shift) { result |= UInt32(shiftKey) }
        if m.contains(.option) { result |= UInt32(optionKey) }
        if m.contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    /// Human-readable form in the conventional macOS order: ⌃⌥⇧⌘key.
    public var displayString: String {
        var s = ""
        let m = modifiers
        if m.contains(.control) { s += "⌃" }
        if m.contains(.option) { s += "⌥" }
        if m.contains(.shift) { s += "⇧" }
        if m.contains(.command) { s += "⌘" }
        s += Self.keyName(for: keyCode)
        return s
    }

    /// Combinations macOS reserves or that would be actively hostile to steal.
    public var isLikelyReserved: Bool {
        let m = modifiers
        // Bare keys, or Shift alone, would fire while typing anywhere else — except function keys,
        // which type nothing.
        if !hasCommandLikeModifier && !isFunctionKey { return true }
        // ⌘Tab and ⌘Space belong to the app switcher and Spotlight; taking ⌘Q, even only while a
        // preview is up, would stop the user quitting whatever app they are in.
        if m == [.command] && keyCode == UInt32(kVK_Tab) { return true }
        if m == [.command] && keyCode == UInt32(kVK_Space) { return true }
        if m == [.command] && keyCode == (KeyboardLayout.keyCode(for: "q") ?? UInt32(kVK_ANSI_Q)) { return true }
        return false
    }

    private static let names: [UInt32: String] = [
        UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C",
        UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F",
        UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I",
        UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
        UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
        UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R",
        UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U",
        UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
        UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
        UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2",
        UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5",
        UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8",
        UInt32(kVK_ANSI_9): "9",
        UInt32(kVK_Return): "↩", UInt32(kVK_Tab): "⇥", UInt32(kVK_Space): "Space",
        UInt32(kVK_Delete): "⌫", UInt32(kVK_ForwardDelete): "⌦", UInt32(kVK_Escape): "⎋",
        UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→",
        UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
        UInt32(kVK_ANSI_Minus): "-", UInt32(kVK_ANSI_Equal): "=",
        UInt32(kVK_ANSI_LeftBracket): "[", UInt32(kVK_ANSI_RightBracket): "]",
        UInt32(kVK_ANSI_Semicolon): ";", UInt32(kVK_ANSI_Quote): "'",
        UInt32(kVK_ANSI_Comma): ",", UInt32(kVK_ANSI_Period): ".",
        UInt32(kVK_ANSI_Slash): "/", UInt32(kVK_ANSI_Backslash): "\\",
        UInt32(kVK_ANSI_Grave): "`",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
        UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15", UInt32(kVK_F16): "F16",
        UInt32(kVK_F17): "F17", UInt32(kVK_F18): "F18", UInt32(kVK_F19): "F19", UInt32(kVK_F20): "F20",
    ]

    /// Keys that are named by what they do rather than by a character they type.
    private static let fixedNames: Set<UInt32> = Set([
        UInt32(kVK_Return), UInt32(kVK_Tab), UInt32(kVK_Space), UInt32(kVK_Delete),
        UInt32(kVK_ForwardDelete), UInt32(kVK_Escape), UInt32(kVK_LeftArrow),
        UInt32(kVK_RightArrow), UInt32(kVK_UpArrow), UInt32(kVK_DownArrow),
    ]).union(functionKeyCodes)

    /// The label for a key, read from the current keyboard layout where possible so a Dvorak or
    /// AZERTY user sees the letter their key actually types.
    public static func keyName(for keyCode: UInt32) -> String {
        if !fixedNames.contains(keyCode), let typed = KeyboardLayout.character(for: keyCode) {
            return typed
        }
        return names[keyCode] ?? "Key \(keyCode)"
    }

    /// The `NSMenuItem.keyEquivalent` form, so a menu renders the same shortcut the hotkey uses.
    public var keyEquivalentString: String {
        switch keyCode {
        case UInt32(kVK_Return): return "\r"
        case UInt32(kVK_Delete): return "\u{8}"
        // NSDeleteFunctionKey. U+007F is what AppKit draws as ⌫, which is the other delete key.
        case UInt32(kVK_ForwardDelete): return "\u{F728}"
        case UInt32(kVK_Escape): return "\u{1B}"
        case UInt32(kVK_Space): return " "
        case UInt32(kVK_Tab): return "\t"
        default:
            let name = Self.keyName(for: keyCode)
            return name.count == 1 ? name.lowercased() : ""
        }
    }
}
