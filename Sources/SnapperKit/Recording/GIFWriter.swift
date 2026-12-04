import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Writes an animated GIF a frame at a time.
///
/// ImageIO can write one too, but keeps every frame in memory until the last: six gigabytes for a
/// minute of video. So it is only asked to compress single pictures, and they are put together here.
final class GIFWriter {
    private let file: FileHandle
    private let width: Int
    private let height: Int
    private var isEmpty = true
    /// The last frame, compressed but not written: how long it stays up depends on the next.
    private var held: (picture: Picture, time: TimeInterval)?

    private struct Picture {
        var block: Data
        /// The color that stands for "as before", if the picture uses one.
        var clear: UInt8?
    }

    init(url: URL, width: Int, height: Int) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        file = try FileHandle(forWritingTo: url)
        self.width = width
        self.height = height
        var header = Data("GIF89a".utf8)
        header += Self.word(width) + Self.word(height)
        header += [0x70, 0, 0]                                             // no colors shared by all frames
        header += [0x21, 0xFF, 11] + Data("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 0] // loop forever
        try file.write(contentsOf: header)
    }

    /// - Parameter area: the part of the picture that changed, measured from its top left. The rest
    ///   of the frame before stays where it is.
    func add(_ image: CGImage, changed area: CGRect, at time: TimeInterval) throws {
        guard let part = image.cropping(to: area), let picture = Self.compress(part, at: area.origin) else {
            throw RecordingFinisher.Failure.failed(nil)
        }
        try writeHeld(until: time)
        held = (picture, time)
    }

    func finish(at end: TimeInterval) throws {
        try writeHeld(until: end)
        guard !isEmpty else { throw RecordingFinisher.Failure.unreadable }
        try file.write(contentsOf: [0x3B])
        try file.close()
    }

    private func writeHeld(until next: TimeInterval) throws {
        guard let frame = held else { return }
        held = nil
        isEmpty = false
        let delay = Self.delay(from: frame.time, to: next)
        // 0x04: the frame stays in place, for the next one to be drawn over. 0x01: it has a clear color.
        let flags: UInt8 = frame.picture.clear == nil ? 0x04 : 0x05
        try file.write(contentsOf: Data([0x21, 0xF9, 4, flags]) + Self.word(delay)
                       + [frame.picture.clear ?? 0, 0] + frame.picture.block)
    }

    /// In hundredths of a second, the only unit a GIF has. Rounding the moments rather than the gap
    /// between them keeps a long one from drifting. Below 2, browsers slow it down to 10.
    static func delay(from start: TimeInterval, to end: TimeInterval) -> Int {
        min(65_535, max(2, Int((end * 100).rounded()) - Int((start * 100).rounded())))
    }

    private static func word(_ value: Int) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)]) }

    /// One picture as a GIF image block with its own colors, placed at `origin`.
    private static func compress(_ image: CGImage, at origin: CGPoint) -> Picture? {
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            encoded, UTType.gif.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let bytes = [UInt8](encoded as Data)
        guard bytes.count > 13 else { return nil }

        func colorTableLength(_ flags: UInt8) -> Int { flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 7) + 1) }
        /// The end of a run of length-prefixed blocks, or nil if the data stops short.
        func skipBlocks(_ start: Int) -> Int? {
            var i = start
            while i < bytes.count, bytes[i] != 0 { i += Int(bytes[i]) + 1 }
            return i < bytes.count ? i + 1 : nil
        }

        let shared = 13..<13 + colorTableLength(bytes[10])
        var i = shared.upperBound
        var clear: UInt8?
        while i + 10 < bytes.count {
            switch bytes[i] {
            case 0x21: // Extensions. Only the one naming the clear color matters for a single picture.
                if bytes[i + 1] == 0xF9, bytes[i + 3] & 1 == 1 { clear = bytes[i + 6] }
                guard let next = skipBlocks(i + 2) else { return nil }
                i = next
            case 0x2C:
                let flags = bytes[i + 9]
                let own = i + 10..<i + 10 + colorTableLength(flags)
                guard own.upperBound < bytes.count, let end = skipBlocks(own.upperBound + 1) else { return nil }
                let colors = own.isEmpty ? shared : own
                guard !colors.isEmpty else { return nil }
                let size = own.isEmpty ? bytes[10] & 7 : flags & 7
                var block = Data([0x2C])
                block += word(Int(origin.x)) + word(Int(origin.y)) + word(image.width) + word(image.height)
                block += [0x80 | flags & 0x40 | size]
                block += bytes[colors]
                block += bytes[own.upperBound..<end]
                return Picture(block: block, clear: clear)
            default: return nil
            }
        }
        return nil
    }

    /// How far a color may be off, in any channel, before it counts as changed. Video compression
    /// leaves every frame faintly different from the last, which is invisible but makes a GIF of a
    /// nearly still screen many times larger.
    static let tolerance: Int32 = 10

    /// Works out what to draw over `shown` to get `frame`: the changed pixels go into `changes`, with
    /// the rest clear, and into `shown`. Returns the smallest rectangle holding them, measured from
    /// the top left, or nil if nothing changed. Pixels are BGRA, `stride` to a row.
    static func difference(frame: UnsafePointer<UInt32>, shown: UnsafeMutablePointer<UInt32>,
                           changes: UnsafeMutablePointer<UInt32>,
                           width: Int, height: Int, stride: Int) -> CGRect? {
        var (left, right, top, bottom) = (width, -1, height, -1)
        for y in 0..<height {
            let row = y * stride
            for x in 0..<width {
                let new = frame[row + x] | 0xFF00_0000, old = shown[row + x]
                var isChanged = false
                if new != old {
                    for shift in [UInt32(0), 8, 16] {
                        let gap = Int32(new >> shift & 0xFF) - Int32(old >> shift & 0xFF)
                        if abs(gap) > tolerance { isChanged = true }
                    }
                }
                guard isChanged else { changes[row + x] = 0; continue }
                changes[row + x] = new
                shown[row + x] = new
                left = min(left, x); right = max(right, x)
                top = min(top, y); bottom = y
            }
        }
        return right < 0 ? nil : CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }
}
