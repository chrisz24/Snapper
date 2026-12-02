import Foundation
import Carbon.HIToolbox

/// Translates between virtual key codes and the characters they type in the user's keyboard layout.
///
/// A key code names a physical key, not a letter: `kVK_ANSI_C` is wherever C sits on a US keyboard.
/// On Dvorak that key types J, so a shortcut stored as "key code 8 with ⌘" would both be labelled
/// wrongly and grab ⌘J instead of the ⌘C everyone means. Menus match key equivalents by the
/// character typed, so this resolves letters the same way they do.
///
/// Translation is done with ⌘ held, which is what makes "Dvorak – QWERTY ⌘" layouts come out right:
/// those type Dvorak letters but switch to QWERTY while ⌘ is down.
public enum KeyboardLayout {

    private struct Tables {
        let sourceID: String
        let characterForKeyCode: [UInt32: String]
        let keyCodeForCharacter: [String: UInt32]
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: Tables?

    /// Off in the test suite, so names and defaults are the US ones whatever keyboard the machine
    /// running the tests happens to have.
    nonisolated(unsafe) public static var followsSystemLayout = true

    /// The character a key types with ⌘ held, uppercased the way shortcuts are written. Nil when
    /// the layout cannot be read, or off the main thread where the input source APIs are unsafe.
    public static func character(for keyCode: UInt32) -> String? {
        tables()?.characterForKeyCode[keyCode]
    }

    /// The key that types `character` with ⌘ held in the current layout.
    public static func keyCode(for character: Character) -> UInt32? {
        tables()?.keyCodeForCharacter[String(character).uppercased()]
    }

    private static func tables() -> Tables? {
        guard followsSystemLayout else { return nil }
        // The Text Input Sources API asserts when called off the main thread.
        guard Thread.isMainThread else {
            lock.lock(); defer { lock.unlock() }
            return cached
        }

        // ASCII-capable rather than merely current: with an input method such as Japanese Kana
        // selected, the current source has no key layout at all, but shortcuts still follow the
        // ASCII layout behind it.
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
        else { return nil }
        let sourceID = property(kTISPropertyInputSourceID, of: source)
            .map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""

        lock.lock()
        if let cached, cached.sourceID == sourceID {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let layoutPointer = property(kTISPropertyUnicodeKeyLayoutData, of: source) else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue() as Data

        var characterForKeyCode: [UInt32: String] = [:]
        var keyCodeForCharacter: [String: UInt32] = [:]
        for keyCode in UInt16(0)..<UInt16(128) {
            guard let typed = translate(keyCode, layout: layoutData) else { continue }
            let label = typed.uppercased()
            characterForKeyCode[UInt32(keyCode)] = label
            // First key wins, so a keypad digit never displaces the main row's.
            if keyCodeForCharacter[label] == nil {
                keyCodeForCharacter[label] = UInt32(keyCode)
            }
        }

        let tables = Tables(sourceID: sourceID,
                            characterForKeyCode: characterForKeyCode,
                            keyCodeForCharacter: keyCodeForCharacter)
        lock.lock()
        cached = tables
        lock.unlock()
        return tables
    }

    private static func property(_ key: CFString, of source: TISInputSource) -> UnsafeMutableRawPointer? {
        TISGetInputSourceProperty(source, key)
    }

    private static func translate(_ keyCode: UInt16, layout: Data) -> String? {
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let commandState = UInt32(cmdKey >> 8) & 0xFF

        let status = layout.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(
                base.assumingMemoryBound(to: UCKeyboardLayout.self),
                keyCode,
                UInt16(kUCKeyActionDisplay),
                commandState,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }

        let string = String(utf16CodeUnits: characters, count: length)
        // Only printable, single-character results are useful as labels; control keys (Return,
        // Tab, arrows) have names of their own.
        guard string.count == 1, let scalar = string.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar),
              !CharacterSet.whitespaces.contains(scalar)
        else { return nil }
        return string
    }
}
