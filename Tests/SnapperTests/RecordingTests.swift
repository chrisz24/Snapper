import AVFoundation
import Foundation
import ImageIO
import SnapperKit

/// Recording, short of the screen itself: the sums, the clock, and the files that come out.
enum RecordingTests {

    private final class Outcome<T>: @unchecked Sendable { var value: Result<T, Error>? }

    /// The harness is synchronous; none of this needs the main thread, so waiting on it is safe.
    private static func wait<T>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        let outcome = Outcome<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do { outcome.value = .success(try await body()) } catch { outcome.value = .failure(error) }
            done.signal()
        }
        done.wait()
        return try outcome.value!.get()
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 48_000) }

    private static func frame(_ gray: UInt8, at seconds: Double, width: Int = 320, height: Int = 200) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let pixels = try Harness.require(buffer, "a pixel buffer")
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), Int32(gray), CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        let format = try CMVideoFormatDescription(imageBuffer: pixels)
        return try CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: time(seconds), decodeTimeStamp: .invalid))
    }

    /// A tone on the first channel, and silence on any others.
    private static func sound(at seconds: Double, frames: Int = 4800, rate: Double = 48_000,
                              channels: UInt32 = 2) throws -> CMSampleBuffer {
        let layout = try Harness.require(
            AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels), "a layout")
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, interleaved: true, channelLayout: layout)
        var samples = [Int16](repeating: 0, count: frames * Int(channels))
        for i in 0..<frames { samples[i * Int(channels)] = Int16(16_000 * sin(Double(i) * 2 * .pi * 440 / rate)) }
        let bytes = samples.count * 2
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        let data = try Harness.require(block, "a block buffer")
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: data, offsetIntoDestination: 0, dataLength: bytes)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: data, formatDescription: format.formatDescription, sampleCount: frames,
            presentationTimeStamp: time(seconds), packetDescriptions: nil, sampleBufferOut: &sample)
        return try Harness.require(sample, "an audio sample")
    }

    private static func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapper-recording-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    /// Three seconds, dark then light then dark, a frame every tenth of a second.
    private static func movie(in folder: URL, audio: [RecordingWriter.AudioSource] = []) throws -> URL {
        let url = folder.appendingPathComponent("movie.mp4")
        let writer = try RecordingWriter(url: url, width: 320, height: 200, framesPerSecond: 30, audio: audio)
        for i in 0..<30 {
            let now = 100 + Double(i) / 10
            try writer.append(video: frame(i / 10 == 1 ? 220 : 30, at: now))
            for source in audio {
                try writer.append(audio: source == .microphone ? sound(at: now, channels: 9) : sound(at: now), from: source)
            }
            // The encoder takes what it is given in real time, and refuses it when hurried.
            Thread.sleep(forTimeInterval: 0.01)
        }
        _ = try wait { try await writer.finish(at: time(103)) }
        return url
    }

    private static func seconds(_ url: URL) throws -> Double {
        try wait { try await AVURLAsset(url: url).load(.duration).seconds }
    }

    private static func tracks(_ url: URL, _ type: AVMediaType) throws -> Int {
        try wait { try await AVURLAsset(url: url).loadTracks(withMediaType: type).count }
    }

    static func run() {
        Harness.suite("Recording geometry") {
            let screen = CGRect(x: 1000, y: -200, width: 1920, height: 1080)
            Harness.test("an area is measured from its own display's top left") {
                Harness.expectEqual(
                    RecordingGeometry.sourceRect(for: CGRect(x: 1100, y: 700, width: 400, height: 80), on: screen),
                    CGRect(x: 100, y: 100, width: 400, height: 80))
            }
            Harness.test("an area hanging off the display is cut to it") {
                Harness.expectEqual(
                    RecordingGeometry.sourceRect(for: CGRect(x: 900, y: -300, width: 400, height: 200), on: screen),
                    CGRect(x: 0, y: 980, width: 300, height: 100))
            }
            Harness.test("frames have even sides") {
                let size = RecordingGeometry.pixelSize(points: CGSize(width: 333, height: 201), scale: 1)
                Harness.expectEqual(size.width, 332)
                Harness.expectEqual(size.height, 200)
            }
            Harness.test("only what H.264 cannot hold is HEVC") {
                Harness.expectEqual(RecordingGeometry.codec(width: 3840, height: 2160), .h264)
                Harness.expectEqual(RecordingGeometry.codec(width: 5120, height: 2880), .hevc)
            }
            Harness.test("a drag works in any direction, stays on the display, and squares with shift") {
                let start = CGPoint(x: 1100, y: 100)
                Harness.expectEqual(RecordingGeometry.selection(from: start, to: CGPoint(x: 900, y: 0), in: screen),
                                    CGRect(x: 1000, y: 0, width: 100, height: 100))
                Harness.expectEqual(
                    RecordingGeometry.selection(from: start, to: CGPoint(x: 1200, y: 60), in: screen, square: true),
                    CGRect(x: 1100, y: 0, width: 100, height: 100))
            }
            Harness.test("controls go below, then above, then inside") {
                let visible = CGRect(x: 0, y: 0, width: 1000, height: 800), size = CGSize(width: 200, height: 40)
                func y(_ target: CGRect) -> CGFloat {
                    RecordingGeometry.controlsOrigin(size: size, target: target, visible: visible).y
                }
                Harness.expectEqual(y(CGRect(x: 100, y: 300, width: 300, height: 300)), 248)
                Harness.expectEqual(y(CGRect(x: 100, y: 10, width: 300, height: 300)), 322)
                Harness.expectEqual(y(visible), 24)
            }
            Harness.test("lengths read as a clock") {
                Harness.expectEqual(RecordingGeometry.clockLabel(7.9), "0:07")
                Harness.expectEqual(RecordingGeometry.clockLabel(3723), "1:02:03")
            }
        }

        Harness.suite("Recording clock") {
            Harness.test("starts at zero and leaves pauses out") {
                var clock = RecordingClock(start: time(10))
                Harness.expect(clock.position(of: time(9)) == nil)
                Harness.expectEqual(clock.position(of: time(12))?.seconds, 2)
                clock.pause(at: time(13))
                Harness.expect(clock.position(of: time(14)) == nil)
                Harness.expectEqual(clock.elapsed(at: time(20)).seconds, 3)
                clock.resume(at: time(23))
                Harness.expectEqual(clock.position(of: time(24))?.seconds, 4)
                // Something from before the pause that only arrives now is still in its place.
                Harness.expectEqual(clock.position(of: time(12.5))?.seconds, 2.5)
                Harness.expect(clock.position(of: time(15)) == nil)
                clock.pause(at: time(25))
                clock.resume(at: time(26))
                Harness.expectEqual(clock.elapsed(at: time(27)).seconds, 6)
            }
        }

        Harness.suite("Recording files") {
            Harness.test("a still screen lasts as long as it was recorded") {
                try withFolder { folder in
                    let url = folder.appendingPathComponent("still.mp4")
                    let writer = try RecordingWriter(url: url, width: 320, height: 200, framesPerSecond: 30, audio: [])
                    try writer.append(video: frame(90, at: 50))
                    let length = try wait { try await writer.finish(at: time(54)) }
                    Harness.expectEqual(length, 4)
                    Harness.expect(abs(try seconds(url) - 4) < 0.05, "\((try? seconds(url)) as Any)")
                }
            }
            Harness.test("what changed while paused is not the last thing seen") {
                try withFolder { folder in
                    let url = folder.appendingPathComponent("paused.mp4")
                    let writer = try RecordingWriter(url: url, width: 320, height: 200, framesPerSecond: 30, audio: [])
                    try writer.append(video: frame(20, at: 50))
                    writer.pause(at: time(51))
                    try writer.append(video: frame(230, at: 52))
                    let length = try wait { try await writer.finish(at: time(60)) }
                    Harness.expectEqual(length, 1)
                    let last = try wait { () -> CGImage in
                        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                        generator.requestedTimeToleranceBefore = .zero
                        return try await generator.image(at: time(0.99)).image
                    }
                    Harness.expect(try brightness(last) < 60, "\((try? brightness(last)) as Any)")
                }
            }
            Harness.test("stopping before anything arrives is an error, and leaves no file") {
                try withFolder { folder in
                    let url = folder.appendingPathComponent("none.mp4")
                    let writer = try RecordingWriter(url: url, width: 320, height: 200, framesPerSecond: 30, audio: [.system])
                    Harness.expect((try? wait { try await writer.finish(at: time(1)) }) == nil)
                    Harness.expect(!FileManager.default.fileExists(atPath: url.path))
                }
            }
            Harness.test("a nine-channel microphone becomes one channel at full volume") {
                let mono = try Harness.require(RecordingWriter.mono(try sound(at: 1, rate: 44_100, channels: 9)), "mono")
                let description = try Harness.require(mono.formatDescription?.audioStreamBasicDescription, "a format")
                Harness.expectEqual(description.mChannelsPerFrame, 1)
                Harness.expectEqual(description.mSampleRate, 44_100)
                Harness.expectEqual(mono.numSamples, 4800)
                var peak: Float = 0
                try mono.dataBuffer?.withUnsafeMutableBytes { raw in
                    peak = raw.bindMemory(to: Float.self).max() ?? 0
                }
                Harness.expect(abs(peak - 16_000 / 32_768) < 0.01, "\(peak)")
            }
            Harness.test("the Mac's sound and the microphone end up in one track") {
                try withFolder { folder in
                    // AVAssetWriter keeps a working copy beside the file until it is let go of.
                    let url = try autoreleasepool { try movie(in: folder, audio: [.system, .microphone]) }
                    Harness.expectEqual(try tracks(url, .audio), 2)
                    try wait { try await RecordingFinisher.mixAudio(of: url) }
                    Harness.expectEqual(try tracks(url, .audio), 1)
                    Harness.expectEqual(try tracks(url, .video), 1)
                    Harness.expect(abs(try seconds(url) - 3) < 0.1, "\((try? seconds(url)) as Any)")
                    for _ in 0..<20 where try FileManager.default.contentsOfDirectory(atPath: folder.path).count > 1 {
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                    Harness.expectEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["movie.mp4"])
                }
            }
            Harness.test("trimming keeps the chosen part and can drop the sound") {
                try withFolder { folder in
                    let url = try movie(in: folder, audio: [.system])
                    let cut = folder.appendingPathComponent("cut.mp4")
                    try wait { try await RecordingFinisher.trim(url, from: 1.2, to: 1.8, removingSound: true, into: cut) }
                    Harness.expect(abs(try seconds(cut) - 0.6) < 0.1, "\((try? seconds(cut)) as Any)")
                    Harness.expectEqual(try tracks(cut, .audio), 0)
                    Harness.expect(try brightness(try wait { try await RecordingFinisher.poster(of: cut) }) > 180)
                    // In place, as a recording that was never saved is.
                    try wait { try await RecordingFinisher.trim(url, from: 0, to: 2, removingSound: false, into: url) }
                    Harness.expect(abs(try seconds(url) - 2) < 0.15, "\((try? seconds(url)) as Any)")
                    Harness.expectEqual(try tracks(url, .audio), 1)
                }
            }
            Harness.test("a GIF loops, keeps time, and has no repeated frames") {
                try withFolder { folder in
                    let gif = folder.appendingPathComponent("movie.gif")
                    let url = try movie(in: folder)
                    try wait { try await RecordingFinisher.makeGIF(from: url, to: gif, scale: 2) }
                    let source = try Harness.require(CGImageSourceCreateWithURL(gif as CFURL, nil), "the GIF")
                    let count = CGImageSourceGetCount(source)
                    Harness.expect((3...12).contains(count), "\(count) frames")
                    var total = 0.0
                    for i in 0..<count {
                        let all = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
                        let properties = all?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                        total += properties?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0
                    }
                    Harness.expect(abs(total - 3) < 0.05, "\(total) s")
                    Harness.expectEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width, 160)
                }
            }
        }

        Harness.suite("Recordings as captures") {
            Harness.test("the default name says recording") {
                Harness.expectEqual(FilenameTemplate.forRecording("Screenshot {date}"), "Recording {date}")
                Harness.expectEqual(FilenameTemplate.forRecording("{app} {w}"), "{app} {w}")
            }
            Harness.test("only what makes sense for a recording is offered") {
                try withFolder { folder in
                    var result = try capture(folder.appendingPathComponent("a.mp4"))
                    Harness.expect(!QuickAction.ocr.isAvailable(for: result))
                    Harness.expect(QuickAction.markup.isAvailable(for: result))
                    Harness.expectEqual(QuickAction.markup.title(for: result), "Trim…")
                    Harness.expect(!QuickAction.revealInFinder.isAvailable(for: result))
                    result.fileURL = folder.appendingPathComponent("a.gif")
                    Harness.expect(!QuickAction.markup.isAvailable(for: result))
                }
            }
            Harness.test("history keeps a recording's length and reopens it") {
                try withFolder { folder in
                    let file = folder.appendingPathComponent("a.mp4")
                    try Data([1]).write(to: file)
                    let result = try capture(file)
                    try MainActor.assumeIsolated {
                        CaptureStore(directory: folder).record(result, limit: 10)
                        let store = CaptureStore(directory: folder)
                        let entry = try Harness.require(store.entries.first, "the entry")
                        Harness.expectEqual(entry.detailLabel, "1:15")
                        let loaded = try Harness.require(store.load(entry), "the recording")
                        Harness.expectEqual(loaded.duration, 75)
                        Harness.expect(loaded.isMovie)
                        Harness.expect(abs(loaded.pointSize.width - result.pointSize.width) < 1)
                    }
                }
            }
            Harness.test("history from before recordings still loads") {
                let json = #"[{"id":"\#(UUID().uuidString)","fileURL":"file:///a.png","createdAt":0,"modeName":"Window","pixelWidth":4,"pixelHeight":2,"scale":2}]"#
                let entries = try JSONDecoder().decode([HistoryEntry].self, from: Data(json.utf8))
                Harness.expectEqual(entries.first?.detailLabel, "2 × 1")
            }
        }
    }

    private static func capture(_ url: URL) throws -> CaptureResult {
        let context = try Harness.require(CGContext(
            data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), "a context")
        return CaptureResult(fileURL: url, image: try Harness.require(context.makeImage(), "an image"), scale: 2,
                             mode: .recording, isTemporary: true, duration: 75)
    }

    private static func brightness(_ image: CGImage) throws -> Int {
        var pixel: UInt8 = 0
        let context = try Harness.require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue), "a pixel")
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Int(pixel)
    }
}
