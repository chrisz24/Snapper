import AVFoundation
import CoreGraphics
import ImageIO
import VideoToolbox

/// What happens to a movie after it has been recorded: mixing its sound, trimming, making a GIF.
public enum RecordingFinisher {
    public enum Failure: LocalizedError {
        case unreadable, failed(Error?)

        public var errorDescription: String? {
            switch self {
            case .unreadable: "That recording could not be read."
            case .failed(let error): error?.localizedDescription ?? "The recording could not be processed."
            }
        }
    }

    // MARK: - Reading

    /// The first frame, for the thumbnail.
    public static func poster(of url: URL) async throws -> CGImage {
        if url.pathExtension.lowercased() == RecordingFormat.gif.fileExtension {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.unreadable }
            return image
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        return try await generator.image(at: .zero).image
    }

    // MARK: - Sound

    /// Mixes the Mac's sound and the microphone into one track. They are recorded apart, but most
    /// places a recording is shared to play only the first track they find.
    public static func mixAudio(of url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard audioTracks.count > 1, let videoTrack = try await asset.loadTracks(withMediaType: .video).first,
              let format = try await videoTrack.load(.formatDescriptions).first else { return }

        let reader = try AVAssetReader(asset: asset)
        // The picture goes across as it is, with no second round of compression.
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        let audioOut = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
        ])
        reader.add(videoOut)
        reader.add(audioOut)

        let mixed = sibling(of: url)
        let writer = try AVAssetWriter(outputURL: mixed, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
        ])
        writer.add(videoIn)
        writer.add(audioIn)

        do {
            guard reader.startReading() else { throw Failure.failed(reader.error) }
            guard writer.startWriting() else { throw Failure.failed(writer.error) }
            writer.startSession(atSourceTime: .zero)
            async let video: Void = pump(videoOut, into: videoIn, label: "video")
            async let audio: Void = pump(audioOut, into: audioIn, label: "audio")
            _ = await (video, audio)
            guard reader.status != .failed else { throw Failure.failed(reader.error) }
            writer.endSession(atSourceTime: try await asset.load(.duration))
            await writer.finishWriting()
            guard writer.status == .completed else { throw Failure.failed(writer.error) }
            try replace(url, with: mixed)
        } catch {
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: mixed)
            throw error
        }
    }

    private static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, label: String) async {
        let queue = DispatchQueue(label: "snapper.recording.mix.\(label)")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var isDone = false
            input.requestMediaDataWhenReady(on: queue) {
                while !isDone, input.isReadyForMoreMediaData {
                    if let sample = output.copyNextSampleBuffer(), input.append(sample) { continue }
                    isDone = true
                    input.markAsFinished()
                    continuation.resume()
                }
            }
        }
    }

    // MARK: - Trimming

    /// Writes the part of a recording between two moments, with or without its sound.
    public static func trim(_ url: URL, from start: TimeInterval, to end: TimeInterval,
                            removingSound: Bool, into destination: URL) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let range = CMTimeRange(start: CMTime(seconds: max(0, start), preferredTimescale: 600),
                                end: min(duration, CMTime(seconds: end, preferredTimescale: 600)))
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.unreadable }

        let composition = AVMutableComposition()
        let sound = removingSound ? [] : try await asset.loadTracks(withMediaType: .audio)
        for track in [sourceVideo] + sound {
            let copy = composition.addMutableTrack(withMediaType: track.mediaType,
                                                   preferredTrackID: kCMPersistentTrackID_Invalid)
            try copy?.insertTimeRange(range, of: track, at: .zero)
        }

        // A cut at the start has to be re-encoded: copying can only begin at a key frame, and the
        // frames before the cut would still be in the file — including whatever was cut off.
        let isHEVC = try await sourceVideo.load(.formatDescriptions).first?.mediaSubType == .hevc
        let preset = range.start == .zero ? AVAssetExportPresetPassthrough
            : isHEVC ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let export = AVAssetExportSession(asset: composition, presetName: preset) else {
            throw Failure.failed(nil)
        }
        export.shouldOptimizeForNetworkUse = true
        let partial = sibling(of: destination)
        do {
            try await export.export(to: partial, as: .mp4)
            try replace(destination, with: partial)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    // MARK: - GIF

    /// GIFs are large and their timing is coarse, so they are made smaller and slower than video.
    public static let gifFramesPerSecond = 15
    public static let gifMaximumSide: CGFloat = 1000

    public static func gifSize(width: Int, height: Int, scale: CGFloat) -> (width: Int, height: Int) {
        let points = CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        let factor = min(1, gifMaximumSide / max(points.width, points.height))
        return (max(1, Int((points.width * factor).rounded())), max(1, Int((points.height * factor).rounded())))
    }

    /// Turns a movie into a looping GIF. `scale` is the pixels per point it was recorded at.
    public static func makeGIF(from url: URL, to destination: URL, scale: CGFloat,
                               range: ClosedRange<TimeInterval>? = nil) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.unreadable }
        let duration = try await asset.load(.duration).seconds
        let start = max(0, range?.lowerBound ?? 0)
        let end = min(duration, range?.upperBound ?? duration)
        let natural = try await track.load(.naturalSize)
        let size = gifSize(width: Int(natural.width), height: Int(natural.height), scale: scale)

        let work = Task.detached(priority: .userInitiated) {
            try writeGIF(asset: asset, track: track, size: size, start: start, end: end, to: destination)
        }
        do { try await work.value } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func writeGIF(asset: AVAsset, track: AVAssetTrack, size: (width: Int, height: Int),
                                 start: TimeInterval, end: TimeInterval, to destination: URL) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(output)
        guard reader.startReading() else { throw Failure.failed(reader.error) }
        defer { reader.cancelReading() }

        func canvas() -> CGContext? {
            CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: size.width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        }
        guard let context = canvas(), let changes = canvas(),
              let pixels = context.data?.assumingMemoryBound(to: UInt32.self),
              let changed = changes.data?.assumingMemoryBound(to: UInt32.self) else { throw Failure.failed(nil) }
        context.interpolationQuality = .high
        /// What the GIF shows so far, which is not quite the last frame: see `GIFWriter.tolerance`.
        let shown = UnsafeMutablePointer<UInt32>.allocate(capacity: size.width * size.height)
        defer { shown.deallocate() }
        var isFirst = true

        let gif = try GIFWriter(url: destination, width: size.width, height: size.height)
        let slot = 1 / Double(gifFramesPerSecond)

        /// The newest frame not yet drawn, with the slot of the GIF's timeline it belongs to.
        var waiting: (image: CVPixelBuffer, slot: Int)?
        func flush() throws {
            guard let frame = waiting else { return }
            waiting = nil
            try autoreleasepool {
                var image: CGImage?
                VTCreateCGImageFromCVPixelBuffer(frame.image, options: nil, imageOut: &image)
                guard let image else { return }
                context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
                let area: CGRect?
                if isFirst {
                    isFirst = false
                    shown.update(from: pixels, count: size.width * size.height)
                    changed.update(from: pixels, count: size.width * size.height)
                    area = CGRect(x: 0, y: 0, width: size.width, height: size.height)
                } else {
                    area = GIFWriter.difference(frame: pixels, shown: shown, changes: changed,
                                                width: size.width, height: size.height, stride: size.width)
                }
                // A frame the same as the last only makes the last one longer.
                guard let area, let drawn = changes.makeImage() else { return }
                try gif.add(drawn, changed: area, at: Double(frame.slot) * slot)
            }
        }

        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = sample.imageBuffer else { continue }
            let time = sample.presentationTimeStamp.seconds
            guard time < end else { break }
            // The frame showing at `start` is usually stamped a little before it.
            let index = Int((max(0, time - start) / slot + 0.001).rounded(.down))
            if let held = waiting, held.slot != index { try flush() }
            waiting = (buffer, index)
        }
        if reader.status == .failed { throw Failure.failed(reader.error) }
        try flush()
        try gif.finish(at: end - start)
    }

    /// A plain rename, which swaps the file in one step whether or not there is one there already.
    private static func replace(_ url: URL, with new: URL) throws {
        guard rename(new.path, url.path) == 0 else {
            throw Failure.failed(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
        }
    }

    private static func sibling(of url: URL) -> URL {
        url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString)").appendingPathExtension(url.pathExtension)
    }
}
