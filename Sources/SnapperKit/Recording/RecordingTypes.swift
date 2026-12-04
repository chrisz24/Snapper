import AVFoundation
import CoreGraphics
import Foundation

/// What a finished recording is delivered as.
public enum RecordingFormat: String, CaseIterable, Codable, Sendable {
    case mp4, gif

    public var fileExtension: String { rawValue }

    public var displayName: String {
        switch self {
        case .mp4: "Video"
        case .gif: "GIF"
        }
    }
}

/// What is being recorded.
public enum RecordingTarget: Equatable, Sendable {
    /// Part or all of one display. `rect` is in global AppKit coordinates (origin bottom-left).
    case area(displayID: CGDirectDisplayID, rect: CGRect)
    /// One window, wherever it goes and whatever covers it.
    case window(id: CGWindowID, frame: CGRect)

    /// Where the target was on screen when it was chosen, in global AppKit coordinates.
    public var frame: CGRect {
        switch self {
        case .area(_, let rect): rect
        case .window(_, let frame): frame
        }
    }
}

public struct RecordingOptions: Equatable, Sendable {
    public var format: RecordingFormat = .mp4
    public var framesPerSecond: Int = 30
    /// Every pixel of a Retina display, rather than one per point.
    public var fullResolution = true
    public var showsPointer = true
    public var highlightsClicks = false
    public var systemAudio = false
    /// Nil for no microphone.
    public var microphoneID: String?

    public init() {}

    /// GIFs have no sound, so nothing is captured for one.
    public var capturesSystemAudio: Bool { systemAudio && format != .gif }
    public var capturesMicrophone: Bool { microphoneID != nil && format != .gif }
}

/// The sums behind a recording, kept apart from ScreenCaptureKit so they can be tested.
public enum RecordingGeometry {
    /// Below this a selection is a slip of the mouse rather than something to record.
    public static let minimumSide: CGFloat = 32

    /// A global AppKit rectangle in the top-left-origin coordinates of its own display, which is
    /// what ScreenCaptureKit crops by. Snapped to whole points and kept on the display.
    public static func sourceRect(for rect: CGRect, on screen: CGRect) -> CGRect {
        let clipped = rect.integral.intersection(screen)
        guard !clipped.isNull else { return CGRect(origin: .zero, size: screen.size) }
        return CGRect(x: clipped.minX - screen.minX, y: screen.maxY - clipped.maxY,
                      width: clipped.width, height: clipped.height)
    }

    /// Video encoders work on even dimensions only.
    public static func pixelSize(points: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        func even(_ value: CGFloat) -> Int { max(2, Int((value * scale / 2).rounded(.down)) * 2) }
        return (even(points.width), even(points.height))
    }

    /// H.264 plays everywhere but stops at 4096 × 2304. A whole 5K or 6K display has to be HEVC.
    public static func codec(width: Int, height: Int) -> AVVideoCodecType {
        max(width, height) <= 4096 && width * height <= 4096 * 2304 ? .h264 : .hevc
    }

    /// Generous enough to keep text crisp, without the size a camera video would need.
    public static func bitRate(width: Int, height: Int, framesPerSecond: Int) -> Int {
        let rate = Double(width * height) * Double(framesPerSecond) * 0.1
        return Int(min(50_000_000, max(2_500_000, rate)))
    }

    /// The part of a dragged rectangle that is on the display it started on.
    public static func selection(from start: CGPoint, to end: CGPoint, in screen: CGRect,
                                 square: Bool = false) -> CGRect {
        var width = end.x - start.x
        var height = end.y - start.y
        if square {
            let side = max(abs(width), abs(height))
            width = width < 0 ? -side : side
            height = height < 0 ? -side : side
        }
        let rect = CGRect(x: min(start.x, start.x + width), y: min(start.y, start.y + height),
                          width: abs(width), height: abs(height))
        let clipped = rect.intersection(screen)
        return clipped.isNull ? .zero : clipped.integral
    }

    /// Where a strip of controls goes: under the target, above it if there is no room, and inside
    /// its bottom edge if there is none there either.
    public static func controlsOrigin(size: CGSize, target: CGRect, visible: CGRect, gap: CGFloat = 12) -> CGPoint {
        let x = min(max(target.midX - size.width / 2, visible.minX + gap), visible.maxX - size.width - gap)
        if target.minY - gap - size.height >= visible.minY {
            return CGPoint(x: x, y: min(target.minY, visible.maxY) - gap - size.height)
        }
        if target.maxY + gap + size.height <= visible.maxY {
            return CGPoint(x: x, y: target.maxY + gap)
        }
        return CGPoint(x: x, y: max(target.minY, visible.minY) + gap * 2)
    }

    /// "0:07", "12:30", "1:02:03".
    public static func clockLabel(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Maps the host clock, which samples are stamped with, to the recording's own timeline, which
/// starts at zero and does not move while paused.
public struct RecordingClock: Sendable {
    private let start: CMTime
    private var pauses: [(from: CMTime, to: CMTime)] = []
    private var pausedAt: CMTime?

    public init(start: CMTime) { self.start = start }

    public var isPaused: Bool { pausedAt != nil }

    public mutating func pause(at time: CMTime) {
        guard pausedAt == nil else { return }
        pausedAt = max(time, start)
    }

    public mutating func resume(at time: CMTime) {
        guard let from = pausedAt else { return }
        pausedAt = nil
        if time > from { pauses.append((from, time)) }
    }

    /// Nil for a moment that is not in the recording: before it began, or during a pause.
    public func position(of time: CMTime) -> CMTime? {
        guard time >= start else { return nil }
        if let pausedAt, time >= pausedAt { return nil }
        if pauses.contains(where: { time >= $0.from && time < $0.to }) { return nil }
        return elapsed(at: time)
    }

    /// How much has been recorded by `time`. Holds still during a pause.
    public func elapsed(at time: CMTime) -> CMTime {
        var end = max(time, start)
        if let pausedAt { end = min(end, pausedAt) }
        var total = end - start
        for pause in pauses where pause.from < end {
            total = total - (min(pause.to, end) - pause.from)
        }
        return total
    }
}
