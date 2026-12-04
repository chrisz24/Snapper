import AVFoundation
import CoreMedia

/// Writes screen frames and sound into a movie file as they arrive.
///
/// Not ScreenCaptureKit's own `SCRecordingOutput`, because that cannot pause. Not thread-safe:
/// everything is called on the recorder's queue.
public final class RecordingWriter {
    public enum Failure: LocalizedError {
        case nothingRecorded
        case notWritable(Error?)

        public var errorDescription: String? {
            switch self {
            case .nothingRecorded: "Nothing was recorded."
            case .notWritable(let error):
                "The recording could not be written" + (error.map { ": \($0.localizedDescription)" } ?? ".")
            }
        }
    }

    public enum AudioSource: Sendable { case system, microphone }

    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private var audio: [AudioSource: AVAssetWriterInput] = [:]
    private let frameDuration: CMTime

    private var clock: RecordingClock?
    /// The newest frame, and the newest one that is actually in the file. They differ when the
    /// screen changed during a pause.
    private var lastFrame: CMSampleBuffer?
    private var lastWritten: CMSampleBuffer?
    private var hasJustResumed = false
    private var lastPosition = CMTime.invalid
    private var lastAudioPosition: [AudioSource: CMTime] = [:]

    /// How far behind the present a repeated frame is stamped. A real frame that is still on its
    /// way must not land before it, or it would be dropped and the change it shows lost with it.
    private static let repeatDelay = CMTime(value: 1, timescale: 4)

    public init(url: URL, width: Int, height: Int, framesPerSecond: Int, audio sources: [AudioSource]) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(framesPerSecond))

        let codec = RecordingGeometry.codec(width: width, height: height)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: RecordingGeometry.bitRate(width: width, height: height,
                                                               framesPerSecond: framesPerSecond),
            AVVideoExpectedSourceFrameRateKey: framesPerSecond,
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
        ]
        if codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: compression,
        ])
        video.expectsMediaDataInRealTime = true
        writer.add(video)

        for source in sources {
            let channels = source == .microphone ? 1 : 2
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels * 96_000,
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            audio[source] = input
        }
    }

    public var isPaused: Bool { clock?.isPaused ?? false }
    public func elapsed(at time: CMTime) -> TimeInterval { clock?.elapsed(at: time).seconds ?? 0 }
    /// Set once the file can no longer be written, which is mostly the disk filling up.
    public var failure: Error? { writer.status == .failed ? Failure.notWritable(writer.error) : nil }

    public func pause(at time: CMTime) { clock?.pause(at: time) }
    public func resume(at time: CMTime) {
        clock?.resume(at: time)
        hasJustResumed = true
    }

    /// The recording begins with its first frame; sound from before that is dropped.
    public func append(video sample: CMSampleBuffer) throws {
        let time = sample.presentationTimeStamp
        if clock == nil {
            guard writer.startWriting() else { throw Failure.notWritable(writer.error) }
            writer.startSession(atSourceTime: .zero)
            clock = RecordingClock(start: time)
        }
        guard let clock else { return }
        // Kept even while paused: if nothing changes after resuming, this is what is on screen.
        lastFrame = sample
        guard let position = clock.position(of: time) else { return }
        try write(sample, at: position)
    }

    /// The screen sends nothing while nothing changes. Repeating the last frame now and then keeps
    /// a still stretch seekable, and shows what changed during a pause.
    public func repeatLastFrameIfStill(at now: CMTime) throws {
        guard let lastFrame, let position = clock?.position(of: now - Self.repeatDelay) else { return }
        guard hasJustResumed || !lastPosition.isValid
                || position - lastPosition >= CMTime(value: 1, timescale: 1) else { return }
        try write(lastFrame, at: position)
    }

    public func append(audio sample: CMSampleBuffer, from source: AudioSource) throws {
        guard let input = audio[source], let position = clock?.position(of: sample.presentationTimeStamp),
              input.isReadyForMoreMediaData else { return }
        if let last = lastAudioPosition[source], position <= last { return }
        // Microphones come in any shape up to the nine channels of a studio interface, and the
        // encoder refuses the stranger ones. One channel suits a voice anyway.
        let voiceOrMix = source == .microphone ? Self.mono(sample) ?? sample : sample
        guard let retimed = Self.retime(voiceOrMix, to: position) else { return }
        lastAudioPosition[source] = position
        if !input.append(retimed) { throw Failure.notWritable(writer.error) }
    }

    private func write(_ sample: CMSampleBuffer, at position: CMTime) throws {
        guard !lastPosition.isValid || position > lastPosition, video.isReadyForMoreMediaData,
              let retimed = Self.retime(sample, to: position) else { return }
        guard video.append(retimed) else { throw Failure.notWritable(writer.error) }
        lastPosition = position
        lastWritten = sample
        hasJustResumed = false
    }

    /// Closes the file. The last frame is held until the moment recording stopped, so a still
    /// ending is as long as it really was.
    @discardableResult
    public func finish(at time: CMTime) async throws -> TimeInterval {
        guard let clock, let lastFrame else {
            cancel()
            throw Failure.nothingRecorded
        }
        if let failure { throw failure }
        let end = max(clock.elapsed(at: time), lastPosition.isValid ? lastPosition + frameDuration : frameDuration)
        // Stopped while paused, what is on screen now was never meant to be in the recording.
        try write(clock.isPaused ? lastWritten ?? lastFrame : lastFrame, at: end - frameDuration)
        video.markAsFinished()
        audio.values.forEach { $0.markAsFinished() }
        writer.endSession(atSourceTime: end)
        self.lastFrame = nil
        lastWritten = nil
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.notWritable(writer.error) }
        return end.seconds
    }

    /// Stops and deletes the unfinished file.
    public func cancel() {
        lastFrame = nil
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: writer.outputURL)
    }

    // MARK: - Samples

    static func retime(_ sample: CMSampleBuffer, to position: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(
            // Only sound has a duration worth keeping: it is per sample, and says the rate.
            duration: sample.formatDescription?.mediaType == .audio
                ? (try? sample.sampleTimingInfo(at: 0).duration) ?? .invalid : .invalid,
            presentationTimeStamp: position, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault, sampleBuffer: sample, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleBufferOut: &copy)
        return copy
    }

    /// The same sound in one channel of floating point, at the same rate.
    public static func mono(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard let description = sample.formatDescription,
              let frames = AVAudioFrameCount(exactly: sample.numSamples), frames > 0 else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList) == noErr,
            // Floating point and one buffer per channel, the one layout worth writing a loop for.
            let planar = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate,
                                       interleaved: false,
                                       channelLayout: format.channelLayout
                                           ?? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder
                                                                   | format.channelCount)!) as AVAudioFormat?,
            let output = AVAudioPCMBuffer(pcmFormat: planar, frameCapacity: frames),
            let converter = AVAudioConverter(from: format, to: planar),
            (try? converter.convert(to: output, from: input)) != nil,
            let channels = output.floatChannelData else { return nil }

        // Silent channels are left out of the average: an interface with one microphone plugged
        // into eight inputs would otherwise come out at an eighth of its volume.
        let count = Int(output.frameLength)
        var mixed = [Float](repeating: 0, count: count)
        var live = 0
        for channel in 0..<Int(planar.channelCount) {
            let data = UnsafeBufferPointer(start: channels[channel], count: count)
            guard data.contains(where: { abs($0) > 0.0001 }) else { continue }
            live += 1
            for i in 0..<count { mixed[i] += data[i] }
        }
        if live > 1 { for i in 0..<count { mixed[i] /= Float(live) } }

        guard let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate,
                                             channels: 1, interleaved: true) else { return nil }
        var block: CMBlockBuffer?
        let bytes = count * MemoryLayout<Float>.size
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block) == noErr, let block,
            CMBlockBufferReplaceDataBytes(with: mixed, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: bytes) == noErr else { return nil }
        var result: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: monoFormat.formatDescription,
            sampleCount: count, presentationTimeStamp: sample.presentationTimeStamp,
            packetDescriptions: nil, sampleBufferOut: &result)
        return result
    }
}
