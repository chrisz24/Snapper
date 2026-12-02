import Foundation
import AppKit
import Carbon.HIToolbox
import SnapperKit

enum HotkeyTests {
    static func run() {
        Harness.suite("Hotkey") {
            Harness.test("round-trips through Codable") {
                let original = Hotkey(keyCode: 31, modifiers: [.command, .shift])
                let data = try JSONEncoder().encode(original)
                let decoded = try JSONDecoder().decode(Hotkey.self, from: data)
                Harness.expectEqual(decoded, original)
            }

            Harness.test("renders modifiers in conventional macOS order") {
                Harness.expectEqual(Hotkey(keyCode: 31, modifiers: [.command, .shift]).displayString, "⇧⌘O")
                Harness.expectEqual(Hotkey(keyCode: 8, modifiers: [.command]).displayString, "⌘C")
                Harness.expectEqual(
                    Hotkey(keyCode: 21, modifiers: [.command, .option, .control, .shift]).displayString,
                    "⌃⌥⇧⌘4"
                )
            }

            Harness.test("maps to Carbon modifier bits") {
                let hotkey = Hotkey(keyCode: 8, modifiers: [.command, .shift])
                Harness.expect(hotkey.carbonModifiers & 0x0100 != 0, "cmdKey")
                Harness.expect(hotkey.carbonModifiers & 0x0200 != 0, "shiftKey")
                Harness.expect(hotkey.carbonModifiers & 0x0800 == 0, "optionKey should be absent")
            }

            Harness.test("ignores device-dependent flag noise") {
                let withNoise = Hotkey(keyCode: 8, modifiers: [.command, .function, .numericPad])
                let plain = Hotkey(keyCode: 8, modifiers: [.command])
                Harness.expectEqual(withNoise.carbonModifiers, plain.carbonModifiers)
            }

            Harness.test("flags unmodified and system-reserved combinations") {
                Harness.expect(Hotkey(keyCode: 8, modifiers: []).isLikelyReserved, "bare keys")
                Harness.expect(Hotkey(keyCode: 49, modifiers: [.command]).isLikelyReserved, "⌘Space")
                Harness.expect(!Hotkey(keyCode: 31, modifiers: [.command, .shift]).isLikelyReserved, "⇧⌘O is free")
            }

            Harness.test("Caps Lock is not a modifier") {
                // Caps Lock + A used to be accepted as "modified" and registered as a bare A.
                let capsA = Hotkey(keyCode: UInt32(kVK_ANSI_A), modifiers: [.capsLock])
                Harness.expect(capsA.modifiers.isEmpty, "got \(capsA.modifiers)")
                Harness.expect(capsA.isLikelyReserved, "a bare key in disguise")
                Harness.expectEqual(Hotkey(keyCode: 8, modifiers: [.command, .capsLock]),
                                    Hotkey(keyCode: 8, modifiers: [.command]))
            }

            Harness.test("an arrow key's own flags do not make it a shortcut") {
                let arrow = Hotkey(keyCode: UInt32(kVK_LeftArrow), modifiers: [.numericPad, .function])
                Harness.expect(arrow.isLikelyReserved)
            }

            Harness.test("Shift alone is not enough, and ⌘Q is never taken") {
                Harness.expect(Hotkey(keyCode: UInt32(kVK_ANSI_A), modifiers: [.shift]).isLikelyReserved)
                Harness.expect(Hotkey(keyCode: UInt32(kVK_ANSI_Q), modifiers: [.command]).isLikelyReserved)
                Harness.expect(!Hotkey(keyCode: UInt32(kVK_ANSI_A), modifiers: [.control, .shift]).isLikelyReserved)
            }

            Harness.test("a function key alone is a usable shortcut") {
                // F13–F19 are a common screenshot binding precisely because they type nothing.
                Harness.expect(!Hotkey(keyCode: UInt32(kVK_F13), modifiers: []).isLikelyReserved)
                Harness.expectEqual(Hotkey(keyCode: UInt32(kVK_F13), modifiers: []).displayString, "F13")
            }

            Harness.test("a value saved with Caps Lock in it decodes without it") {
                let capsLockBit = NSEvent.ModifierFlags.capsLock.rawValue
                let commandBit = NSEvent.ModifierFlags.command.rawValue
                let json = #"{"keyCode":8,"modifierFlagsRawValue":\#(capsLockBit | commandBit)}"#
                let decoded = try JSONDecoder().decode(Hotkey.self, from: Data(json.utf8))
                Harness.expectEqual(decoded, Hotkey(keyCode: 8, modifiers: [.command]))
            }

            Harness.test("forward delete is drawn as ⌦ in menus, not ⌫") {
                let forward = Hotkey(keyCode: UInt32(kVK_ForwardDelete), modifiers: [.command])
                Harness.expectEqual(forward.keyEquivalentString, "\u{F728}")
                let back = Hotkey(keyCode: UInt32(kVK_Delete), modifiers: [.command])
                Harness.expectEqual(back.keyEquivalentString, "\u{8}")
            }
        }

        Harness.suite("Shortcut bindings") {
            Harness.test("the shortcuts other apps lean on are not grabbed by default") {
                let suite = "snapper.tests.bindings.\(UUID().uuidString)"
                let defaults = try Harness.require(UserDefaults(suiteName: suite), "a test defaults suite")
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
                MainActor.assumeIsolated {
                    let bindings = HotkeyBindings(defaults: defaults)
                    for action in [QuickAction.openInPreview, .revealInFinder, .saveToDefault] {
                        Harness.expect(!bindings.isEnabled(action), "\(action.rawValue) is grabbed")
                    }
                    for action in [QuickAction.copyImage, .saveAs, .ocr, .markup, .delete] {
                        Harness.expect(bindings.isEnabled(action), "\(action.rawValue) is not grabbed")
                    }
                }
            }

            Harness.test("switching a shortcut on or off survives a relaunch") {
                let suite = "snapper.tests.bindings.\(UUID().uuidString)"
                let defaults = try Harness.require(UserDefaults(suiteName: suite), "a test defaults suite")
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
                MainActor.assumeIsolated {
                    let first = HotkeyBindings(defaults: defaults)
                    first.setEnabled(true, for: .openInPreview)
                    first.setEnabled(false, for: .copyImage)
                    let second = HotkeyBindings(defaults: defaults)
                    Harness.expect(second.isEnabled(.openInPreview), "default-off action switched on")
                    Harness.expect(!second.isEnabled(.copyImage), "default-on action switched off")
                    second.setEnabled(false, for: .openInPreview)
                    Harness.expect(!HotkeyBindings(defaults: defaults).isEnabled(.openInPreview))
                }
            }

            Harness.test("a shortcut the user had rebound stays on after the upgrade") {
                let suite = "snapper.tests.bindings.\(UUID().uuidString)"
                let defaults = try Harness.require(UserDefaults(suiteName: suite), "a test defaults suite")
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
                MainActor.assumeIsolated {
                    // As an earlier version left it: an override, and no on/off choice recorded.
                    let mine = Hotkey(keyCode: UInt32(kVK_ANSI_S), modifiers: [.control, .option])
                    HotkeyBindings(defaults: defaults).setHotkey(mine, for: .saveToDefault)
                    defaults.removeObject(forKey: "hotkeys.quick.enabled")

                    let upgraded = HotkeyBindings(defaults: defaults)
                    Harness.expect(upgraded.isEnabled(.saveToDefault), "a rebound shortcut was switched off")

                    // And resetting the combination does not switch it off behind the user's back.
                    upgraded.setHotkey(nil, for: .saveToDefault)
                    Harness.expect(HotkeyBindings(defaults: defaults).isEnabled(.saveToDefault))
                }
            }

            Harness.test("an override is only dropped when it restates the shipped default") {
                let suite = "snapper.tests.bindings.\(UUID().uuidString)"
                let defaults = try Harness.require(UserDefaults(suiteName: suite), "a test defaults suite")
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
                MainActor.assumeIsolated {
                    let restated = GlobalAction.ocrRegion.defaultHotkey(followingLayout: false)
                    let chosen = Hotkey(keyCode: UInt32(kVK_ANSI_S), modifiers: [.command, .shift])
                    let data = try? JSONEncoder().encode([
                        GlobalAction.ocrRegion.rawValue: restated,
                        GlobalAction.ocrLastCapture.rawValue: chosen,
                    ])
                    defaults.set(data, forKey: "hotkeys.global")
                    let bindings = HotkeyBindings(defaults: defaults)
                    Harness.expectEqual(bindings.hotkey(for: .ocrLastCapture), chosen)
                    let stored = defaults.data(forKey: "hotkeys.global")
                        .flatMap { try? JSONDecoder().decode([String: Hotkey].self, from: $0) } ?? [:]
                    Harness.expectEqual(Set(stored.keys), [GlobalAction.ocrLastCapture.rawValue])
                }
            }

            Harness.test("a switched-off quick action is no conflict") {
                let suite = "snapper.tests.bindings.\(UUID().uuidString)"
                let defaults = try Harness.require(UserDefaults(suiteName: suite), "a test defaults suite")
                defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
                MainActor.assumeIsolated {
                    let bindings = HotkeyBindings(defaults: defaults)
                    let reveal = bindings.hotkey(for: .revealInFinder)
                    // Reveal in Finder's ⌘R is off by default, so taking ⌘R elsewhere is fine.
                    Harness.expectEqual(bindings.conflict(with: reveal, excludingGlobal: .captureRegion), nil)
                    bindings.setEnabled(true, for: .revealInFinder)
                    Harness.expectEqual(bindings.conflict(with: reveal, excludingGlobal: .captureRegion),
                                        QuickAction.revealInFinder.title)
                }
            }
        }

        Harness.suite("Display under the pointer") {
            let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
            let above = CGRect(x: 0, y: 982, width: 1920, height: 1080)

            Harness.test("the top row of pixels belongs to its own display") {
                // NSEvent.mouseLocation reports exactly maxY on the top row, which CGRect.contains
                // excludes — so a single display matched nothing.
                Harness.expectEqual(DisplayLocator.indexOfFrame(containing: CGPoint(x: 10, y: 982), in: [main]), 0)
            }

            Harness.test("a point inside a display still matches it strictly") {
                Harness.expectEqual(DisplayLocator.indexOfFrame(containing: CGPoint(x: 10, y: 1000),
                                                                in: [main, above]), 1)
                Harness.expectEqual(DisplayLocator.indexOfFrame(containing: CGPoint(x: 10, y: 500),
                                                                in: [main, above]), 0)
            }

            Harness.test("with displays stacked, a seam row belongs to the display below it") {
                // The lower display's top row reports y == 982, which is also the upper one's minY.
                Harness.expectEqual(DisplayLocator.indexOfFrame(containing: CGPoint(x: 10, y: 982),
                                                                in: [main, above]), 0)
                Harness.expectEqual(DisplayLocator.indexOfFrame(containing: CGPoint(x: 10, y: 983),
                                                                in: [main, above]), 1)
            }

            Harness.test("a point off every display matches none") {
                Harness.expectEqual(DisplayLocator.indexOfFrame(containing: CGPoint(x: -50, y: 10), in: [main]), nil)
            }
        }
    }
}
