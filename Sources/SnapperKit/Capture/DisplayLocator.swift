import Foundation
import AppKit
import CoreGraphics

/// Maps between AppKit screens and the 1-based display indices `screencapture -D` expects.
public enum DisplayLocator {

    /// The screen the pointer is currently on, falling back to the main screen.
    public static var screenUnderPointer: NSScreen? {
        let screens = NSScreen.screens
        guard let index = indexOfFrame(containing: NSEvent.mouseLocation, in: screens.map(\.frame)) else {
            return NSScreen.main
        }
        return screens[index]
    }

    /// `NSEvent.mouseLocation` is a flipped pixel row, so on a display its y runs from just above
    /// `minY` up to and including `maxY` — the top row reports exactly `maxY`. `CGRect.contains`
    /// is half-open the other way, so that row matched no screen at all, or with displays stacked
    /// vertically the one above, whose `minY` is the same number. Rows are therefore matched as
    /// (minY, maxY] and columns as [minX, maxX); a fully inclusive match only catches the odd
    /// point that still falls on an outer edge.
    public static func indexOfFrame(containing location: CGPoint, in frames: [CGRect]) -> Int? {
        if let exact = frames.firstIndex(where: { f in
            location.x >= f.minX && location.x < f.maxX && location.y > f.minY && location.y <= f.maxY
        }) {
            return exact
        }
        return frames.firstIndex { f in
            location.x >= f.minX && location.x <= f.maxX && location.y >= f.minY && location.y <= f.maxY
        }
    }

    public static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// `screencapture -D` numbers displays from 1, in active-display-list order, where 1 is main.
    public static var displayIndexUnderPointer: Int {
        guard let screen = screenUnderPointer, let target = displayID(for: screen) else { return 1 }
        return index(of: target)
    }

    static func index(of displayID: CGDirectDisplayID) -> Int {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return 1 }

        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return 1 }

        guard let position = displays.firstIndex(of: displayID) else { return 1 }
        return position + 1
    }
}
